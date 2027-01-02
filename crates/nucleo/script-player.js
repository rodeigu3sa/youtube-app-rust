// Script de player próprio (arquitetura reaproveitada do estudo do
// AdBlockTube: anúncio em vídeo vem do mesmo servidor do vídeo, então
// quem trata é script no player — código nosso, nada copiado dele).
// Remove campos de anúncio das respostas do player antes de o YouTube
// agendar o anúncio, e fecha diálogo anti-bloqueador retomando o vídeo.
//
// Auditoria 02/01/2027: XHR limpa de verdade via getter (B46),
// __jaciResposta só com streamingData (B20), skip só no player (B50),
// falso positivo só pelo selo (B47), qualidade adaptativa confirmada
// (B34/B35), SponsorBlock sem corrida (B49), scroll com dono único
// (B26/B28), timers pausam com a página oculta (B53) e diagnóstico
// mínimo visível pra casca (conselho: instrumentação das pontas).
(function () {
  'use strict';
  if (!/(^|\.)youtube\.com$/.test(location.hostname)) return;
  if (window.__jaciPlayer) return;
  window.__jaciPlayer = true;

  // Diagnóstico sanitizado (sem token/cookie): a casca lê e mostra.
  var diag = window.__jaciDiag = {
    script: 13, login: null, spaNavegacoes: 0, anunciosPulados: 0,
    qualidadeAlvo: null, qualidadeReal: null, qualidadeApi: null,
    videoAltura: 0, sponsorPulos: 0, ultimoErro: null
  };
  function erroDiag(e) { diag.ultimoErro = String((e && e.message) || e).slice(0, 120); }

  var CAMPOS_ANUNCIO = ['adPlacements', 'playerAds', 'adSlots', 'adBreakHeartbeatParams', 'muteOnStart', 'adInfo', 'adsControlFlowOpportunityType'];

  function limpar(obj, profundidade) {
    if (!obj || typeof obj !== 'object' || (profundidade || 0) > 12) return obj;
    for (var i = 0; i < CAMPOS_ANUNCIO.length; i++) if (CAMPOS_ANUNCIO[i] in obj) delete obj[CAMPOS_ANUNCIO[i]];
    for (var k in obj) { var v = obj[k]; if (v && typeof v === 'object') limpar(v, (profundidade || 0) + 1); }
    return obj;
  }

  // Só resposta COM streamingData alimenta o download (B20: /next e
  // /get_watch sem streamingData não sobrescrevem a do player).
  function guardarResposta(json) {
    if (json && json.streamingData) window.__jaciResposta = json;
  }

  // ytInitialPlayerResponse inicial
  try {
    var inicial = window.ytInitialPlayerResponse;
    if (inicial) { limpar(inicial); guardarResposta(inicial); }
    Object.defineProperty(window, 'ytInitialPlayerResponse', {
      configurable: true,
      get: function () { return inicial; },
      set: function (v) { inicial = limpar(v); guardarResposta(inicial); }
    });
  } catch (e) { erroDiag(e); }

  var RE_PLAYER = /\/youtubei\/v1\/(player|next|get_watch)/;

  // Respostas JSON do player (fetch). Nota B52: Response construído
  // perde response.url/redirect — se o player quebrar por isso, a
  // rota é limpar só via JSON.parse; registrado no diagnóstico.
  var fetchOriginal = window.fetch;
  if (fetchOriginal) {
    window.fetch = function () {
      return fetchOriginal.apply(this, arguments).then(function (resp) {
        try {
          var url = (resp && resp.url) || '';
          if (!RE_PLAYER.test(url) && url.indexOf('/get_video_info') === -1) return resp;
          return resp.clone().json().then(function (json) {
            limpar(json); guardarResposta(json);
            var cab = new Headers(resp.headers);
            cab.delete('content-length'); cab.delete('content-encoding');
            return new Response(JSON.stringify(json), { status: resp.status, statusText: resp.statusText, headers: cab });
          }).catch(function () { return resp; });
        } catch (e) { erroDiag(e); return resp; }
      });
    };
  }

  // JSON.parse das respostas embutidas
  var parseOriginal = JSON.parse;
  JSON.parse = function (texto) {
    var obj = parseOriginal.apply(this, arguments);
    if (typeof texto === 'string' && /adPlacements|playerAds|adSlots/.test(texto)) limpar(obj);
    return obj;
  };

  // XHR limpa DE VERDADE (B46): getter de responseText/response no
  // protótipo devolve o JSON já sem anúncio pro player, com cache
  // por requisição. Fora das rotas do player, passa intacto.
  try {
    var proto = XMLHttpRequest.prototype;
    var abrirOriginal = proto.open;
    proto.open = function (metodo, url) {
      this.__jaciUrl = String(url || '');
      this.__jaciLimpo = null; this.__jaciLimpoObj = false;
      return abrirOriginal.apply(this, arguments);
    };
    var descTexto = Object.getOwnPropertyDescriptor(proto, 'responseText');
    var descResp = Object.getOwnPropertyDescriptor(proto, 'response');
    function textoLimpo(xhr) {
      if (xhr.__jaciLimpo !== null && xhr.__jaciLimpo !== undefined) return xhr.__jaciLimpo;
      var bruto = descTexto.get.call(xhr);
      if (!xhr.__jaciUrl || !RE_PLAYER.test(xhr.__jaciUrl) || xhr.readyState !== 4 || !bruto) {
        return bruto;
      }
      try {
        var json = parseOriginal(bruto);
        limpar(json); guardarResposta(json);
        xhr.__jaciLimpo = JSON.stringify(json);
      } catch (e) { xhr.__jaciLimpo = bruto; }
      return xhr.__jaciLimpo;
    }
    if (descTexto && descTexto.get) {
      Object.defineProperty(proto, 'responseText', {
        configurable: true, enumerable: true,
        get: function () {
          if (this.responseType && this.responseType !== 'text') return descTexto.get.call(this);
          return textoLimpo(this);
        }
      });
    }
    if (descResp && descResp.get) {
      Object.defineProperty(proto, 'response', {
        configurable: true, enumerable: true,
        get: function () {
          if (!this.__jaciUrl || !RE_PLAYER.test(this.__jaciUrl) || this.readyState !== 4) {
            return descResp.get.call(this);
          }
          if (this.responseType === 'json') {
            var obj = descResp.get.call(this);
            if (obj && !this.__jaciLimpoObj) { limpar(obj); guardarResposta(obj); this.__jaciLimpoObj = true; }
            return obj;
          }
          if (!this.responseType || this.responseType === 'text') return textoLimpo(this);
          return descResp.get.call(this);
        }
      });
    }
  } catch (e) { erroDiag(e); }

  // Vídeo principal: tocando e maior área visível (B24), não o
  // primeiro <video> da página.
  function videoPrincipal() {
    var videos = Array.prototype.slice.call(document.querySelectorAll('video'));
    if (!videos.length) return null;
    function area(v) {
      var r = v.getBoundingClientRect();
      return Math.max(0, Math.min(r.bottom, innerHeight) - Math.max(r.top, 0)) *
             Math.max(0, Math.min(r.right, innerWidth) - Math.max(r.left, 0));
    }
    videos.sort(function (a, b) {
      return ((!b.paused) - (!a.paused)) || (area(b) - area(a));
    });
    return videos[0];
  }
  window.__jaciVideoPrincipal = videoPrincipal;

  function idVideoAtual() {
    var v = new URLSearchParams(location.search).get('v');
    if (v) return v;
    var m = location.pathname.match(/^\/shorts\/([^/?#]+)/);
    return m ? m[1] : null; // Shorts também tem qualidade (B36 declarado)
  }

  var mudoAntes = null; // {video, muted} — restaura no MESMO elemento (B51)
  var qualidadePendente = null; // {vid, alvo} aguardando confirmação (B35)
  var qualidadeTentativas = {}; // teto por vídeo: não briga com rede/usuário

  function cuidarQualidade() {
    try {
      var mp = document.querySelector('#movie_player');
      var vid = idVideoAtual();
      var v = videoPrincipal();
      if (v) diag.videoAltura = v.videoHeight || 0;
      if (!mp || !vid || !mp.getAvailableQualityLevels) {
        // API do player desktop pode não existir no m.youtube (B35):
        // declarado no diagnóstico em vez de no-op silencioso.
        if (vid) diag.qualidadeApi = false;
        return;
      }
      diag.qualidadeApi = true;
      if (mp.getPlaybackQuality) diag.qualidadeReal = mp.getPlaybackQuality();
      // Confirmação: só marca feito quando a leitura seguinte bate.
      if (qualidadePendente && qualidadePendente.vid === vid &&
          diag.qualidadeReal === qualidadePendente.alvo) {
        window.__jaciQualidade = vid + qualidadePendente.alvo;
        qualidadePendente = null;
      }
      if (window.__jaciQualidade && window.__jaciQualidade.indexOf(vid) === 0) return;
      var niveis = mp.getAvailableQualityLevels() || [];
      // Adaptativo (B34): teto 1080/720, piso 480 (large); rede
      // fraca/economia de dados baixa o teto em vez de travar.
      var conexao = navigator.connection || {};
      var tetos = (conexao.saveData || /(^|-)2g$/.test(conexao.effectiveType || ''))
        ? ['large', 'medium']
        : (conexao.effectiveType === '3g' ? ['hd720', 'large'] : ['hd1080', 'hd720', 'large']);
      var alvo = tetos.find(function (q) { return niveis.indexOf(q) >= 0; });
      if (!alvo) return;
      qualidadeTentativas[vid] = (qualidadeTentativas[vid] || 0) + 1;
      if (qualidadeTentativas[vid] > 5) { window.__jaciQualidade = vid + alvo; return; }
      diag.qualidadeAlvo = alvo;
      if (mp.setPlaybackQualityRange) mp.setPlaybackQualityRange('large', alvo);
      if (mp.setPlaybackQuality) mp.setPlaybackQuality(alvo);
      qualidadePendente = { vid: vid, alvo: alvo };
    } catch (e) { erroDiag(e); }
  }

  setInterval(function () {
    if (document.hidden) return; // B53: sem trabalho em background
    try {
      var login = window.ytcfg && (ytcfg.get ? ytcfg.get('LOGGED_IN')
        : (ytcfg.data_ && ytcfg.data_.LOGGED_IN));
      diag.login = typeof login === 'boolean' ? login : null;
    } catch (e) { diag.login = null; }

    // Skip só dentro do player e só rótulo de anúncio (B50).
    var player = document.querySelector('#movie_player, .html5-video-player, ytm-player, #player-container-id');
    if (player) {
      var b = player.querySelector('.ytp-ad-skip-button, .ytp-skip-ad-button, .ytp-ad-skip-button-modern, .ytm-ad-skip-button, button[aria-label*="Pular anúncio"], button[aria-label*="Skip ad"]');
      if (b) { b.click(); diag.anunciosPulados++; }
    }
    var ad = document.querySelector('#movie_player.ad-showing, #movie_player.ad-interrupting, .html5-video-player.ad-showing, .html5-video-player.ad-interrupting');
    var v = videoPrincipal();
    if (ad && v) {
      if (!mudoAntes || mudoAntes.video !== v) mudoAntes = { video: v, muted: v.muted };
      v.muted = true;
      if (isFinite(v.duration) && v.duration > 0 && v.currentTime < v.duration - 0.5) {
        try { v.currentTime = v.duration - 0.1; } catch (e) { /* segue */ }
      }
    } else if (mudoAntes) {
      mudoAntes.video.muted = mudoAntes.muted; // mesmo elemento (B51)
      mudoAntes = null;
    }
    document.querySelectorAll('ytm-ad-slot-renderer, ytm-promoted-video-renderer, ytm-in-feed-ad-layout-renderer, ytm-companion-slot-renderer, .ytp-ad-overlay-container')
      .forEach(function (e) { e.remove(); });
    // Falso positivo (B47): só o SELO do card diz Patrocinado;
    // título legítimo com a palavra não some.
    document.querySelectorAll('ytm-rich-item-renderer, ytm-video-with-context-renderer')
      .forEach(function (e) {
        var selos = e.querySelectorAll('.badge-shape-wiz__text, ytm-badge-supported-renderer, .ytm-badge, [class*="badge"]');
        for (var i = 0; i < selos.length; i++) {
          if (/^(Patrocinado|Sponsored)$/.test((selos[i].textContent || '').trim())) { e.remove(); break; }
        }
      });
    cuidarQualidade();
    document.querySelectorAll('ytm-rich-section-renderer, ytm-shelf-renderer, ytm-item-section-renderer')
      .forEach(function (e) {
        var cab = e.querySelector('h2, ytm-shelf-header-renderer');
        var titulo = cab ? (cab.textContent || '').trim() : '';
        if (/^(Joguinhos|Playables)$/.test(titulo)) e.remove();
      });
  }, 800);

  // Diálogo anti-bloqueador: fecha e retoma (observer com freio B53).
  var dialogoAgendado = false;
  function vigiarDialogo() {
    if (dialogoAgendado || document.hidden) return;
    dialogoAgendado = true;
    requestAnimationFrame(function () {
      dialogoAgendado = false;
      var dialogos = document.querySelectorAll(
        'ytm-enforcement-message-view-model, ytd-enforcement-message-view-model');
      dialogos.forEach(function (d) {
        var caixa = d.closest('tp-yt-paper-dialog, ytm-popup-container, [role="dialog"]') || d;
        caixa.style.display = 'none';
      });
      if (dialogos.length) {
        var video = videoPrincipal();
        if (video && video.paused) video.play().catch(function () {});
      }
    });
  }
  new MutationObserver(vigiarDialogo).observe(document.documentElement, {
    childList: true, subtree: true
  });

  // Não entregar download do vídeo anterior: limpa ao trocar de página.
  document.addEventListener('yt-navigate-start', function () {
    window.__jaciResposta = null;
    window.__jaciQualidade = null;
    qualidadePendente = null;
  });
  document.addEventListener('yt-navigate-finish', function () { diag.spaNavegacoes++; });

  // SponsorBlock (API pública, hash prefixo p/ privacidade): pula
  // patrocínio/auto-promo. Corrida entre vídeos conferida (B49) e
  // nunca pula durante anúncio.
  (function () {
    var atual = null, segmentos = [];
    async function buscar(v) {
      try {
        var buf = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(v));
        var hex = Array.prototype.map.call(new Uint8Array(buf),
          function (b) { return b.toString(16).padStart(2, '0'); }).join('');
        var r = await fetch('https://sponsor.ajay.app/api/skipSegments/' + hex.slice(0, 4) +
          '?categories=["sponsor","selfpromo","interaction"]');
        if (!r.ok) return;
        var lista = await r.json();
        if (atual !== v) return; // trocou de vídeo no meio (B49)
        var item = (lista || []).find(function (x) { return x.videoID === v; });
        segmentos = item ? item.segments.map(function (s) { return s.segment; }) : [];
      } catch (e) { if (atual === v) segmentos = []; }
    }
    setInterval(function () {
      if (document.hidden) return;
      var v = idVideoAtual();
      if (!v) { atual = null; segmentos = []; return; }
      if (v !== atual) { atual = v; segmentos = []; buscar(v); }
      if (!segmentos.length) return;
      if (document.querySelector('.ad-showing, .ad-interrupting')) return;
      var vid = videoPrincipal();
      if (!vid || vid.paused) return;
      for (var i = 0; i < segmentos.length; i++) {
        var s = segmentos[i];
        if (vid.currentTime >= s[0] && vid.currentTime < s[1] - 0.3) {
          vid.currentTime = s[1];
          diag.sponsorPulos++;
          break;
        }
      }
    }, 500);
  })();

  // SPA scroll com dono único (este script — B26/B28): grava a rota
  // que SAI no navigate-start, para de gravar até o finish, restaura
  // com retry até a página crescer; y=0 também restaura.
  (function () {
    var pos = {};
    var rota = location.pathname + location.search;
    var navegando = false;
    setInterval(function () {
      if (!navegando && !document.hidden) pos[rota] = window.scrollY;
    }, 400);
    document.addEventListener('yt-navigate-start', function () {
      pos[rota] = window.scrollY; // posição da origem, antes da troca
      navegando = true;
    });
    var restoreCancelado = false;
    ['touchstart','wheel'].forEach(function(e){document.addEventListener(e,function(){restoreCancelado=true;},{passive:true});});
    function restaurar() {
      restoreCancelado = false;
      var y = pos[rota];
      if (typeof y !== 'number') return;
      [300, 700, 1200].forEach(function (espera) {
        setTimeout(function () {
          if (!restoreCancelado && location.pathname + location.search === rota &&
              document.documentElement.scrollHeight >= y) {
            window.scrollTo(0, y);
          }
        }, espera);
      });
    }
    document.addEventListener('yt-navigate-finish', function () {
      rota = location.pathname + location.search;
      navegando = false;
      restaurar();
    });
    window.addEventListener('popstate', function () {
      rota = location.pathname + location.search;
      navegando = false;
      restaurar();
    });
  })();
})();
