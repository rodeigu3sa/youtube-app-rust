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
    script: 20, login: null, spaNavegacoes: 0, anunciosPulados: 0,
    qualidadeAlvo: null, qualidadeReal: null, qualidadeApi: null,
    videoAltura: 0, videoLargura: 0, videoRect: '', readyState: 0,
    tempoAtual: 0, pausado: null, sponsorPulos: 0, qualidadeDesistiu: false,
    sponsorSegmentos: 0, ultimoErro: null
  };
  function erroDiag(e) { diag.ultimoErro = String((e && e.message) || e).slice(0, 120); }

  var CAMPOS_ANUNCIO = ['adPlacements', 'playerAds', 'adSlots', 'adBreakHeartbeatParams', 'muteOnStart', 'adInfo', 'adsControlFlowOpportunityType'];

  function limpar(obj, profundidade) {
    if (!obj || typeof obj !== 'object' || (profundidade || 0) > 12) return obj;
    for (var i = 0; i < CAMPOS_ANUNCIO.length; i++) if (CAMPOS_ANUNCIO[i] in obj) delete obj[CAMPOS_ANUNCIO[i]];
    for (var k in obj) { var v = obj[k]; if (v && typeof v === 'object') limpar(v, (profundidade || 0) + 1); }
    return obj;
  }

  function idVideoAtual() {
    var v = new URLSearchParams(location.search).get('v');
    if (v) return v;
    var m = location.pathname.match(/^\/shorts\/([^/?#]+)/);
    return m ? m[1] : null; // Shorts também tem qualidade (B36 declarado)
  }

  // Só resposta COM streamingData E do vídeo da URL alimenta o
  // download (P0: prefetch//next do próximo vídeo não sobrescreve o
  // atual; sem videoDetails.videoId não é confiável, descarta).
  function guardarResposta(json) {
    if (!json || !json.streamingData) return;
    var atual = idVideoAtual();
    var daResposta = json.videoDetails && json.videoDetails.videoId;
    if (!atual || !daResposta || daResposta !== atual) return;
    // Só o que o download usa: resposta inteira (com token/params)
    // não fica guardada na página.
    window.__jaciResposta = {
      streamingData: json.streamingData, videoDetails: json.videoDetails
    };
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

  // Âncora de host: só youtube.com (e subdomínio) nas rotas do
  // player — URL de outro host com o mesmo caminho não é limpa
  // nem alimenta o download.
  function ehRotaPlayer(url) {
    try {
      var u = new URL(url, location.origin);
      if (!/(^|\.)youtube\.com$/.test(u.hostname)) return false;
      return /^\/youtubei\/v1\/(player|next|get_watch)(\/|$)/.test(u.pathname) ||
        u.pathname === '/get_video_info';
    } catch (e) { return false; }
  }

  // Respostas JSON do player (fetch). Nota B52: Response construído
  // perde response.url/redirect — se o player quebrar por isso, a
  // rota é limpar só via JSON.parse; registrado no diagnóstico.
  var fetchOriginal = window.fetch;
  if (fetchOriginal) {
    window.fetch = function () {
      return fetchOriginal.apply(this, arguments).then(function (resp) {
        try {
          var url = (resp && resp.url) || '';
          if (!ehRotaPlayer(url)) return resp;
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
      if (!xhr.__jaciUrl || !ehRotaPlayer(xhr.__jaciUrl) || xhr.readyState !== 4 || !bruto) {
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
          if (!this.__jaciUrl || !ehRotaPlayer(this.__jaciUrl) || this.readyState !== 4) {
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

  // Vídeo principal: dentro do player e maior área visível (P0:
  // preview/mini tocando fora do player não rouba do vídeo pausado
  // do player; "tocando" só desempata área parecida).
  var SELETOR_PLAYER = '#movie_player, .html5-video-player, ytm-player, #player-container-id, .player-container';
  function videoPrincipal() {
    var videos = Array.prototype.slice.call(document.querySelectorAll('video'));
    if (!videos.length) return null;
    function area(v) {
      var r = v.getBoundingClientRect();
      return Math.max(0, Math.min(r.bottom, innerHeight) - Math.max(r.top, 0)) *
             Math.max(0, Math.min(r.right, innerWidth) - Math.max(r.left, 0));
    }
    function noPlayer(v) { return v.closest && v.closest(SELETOR_PLAYER) ? 1 : 0; }
    videos.sort(function (a, b) {
      return (noPlayer(b) - noPlayer(a)) ||
             (area(b) - area(a)) ||
             ((!b.paused) - (!a.paused));
    });
    // Sem área visível e fora do player (ex.: PiP já saiu da página):
    // ainda devolve o melhor candidato em vez de null.
    return videos[0];
  }
  window.__jaciVideoPrincipal = videoPrincipal;

  // PiP/segundo plano: página oculta mas vídeo tocando = timers
  // essenciais continuam (anúncio/SponsorBlock), cosmético pausa.
  function tocandoOculto() {
    if (!document.hidden) return false;
    var v = document.pictureInPictureElement || videoPrincipal();
    return !!(v && !v.paused && !v.ended);
  }

  var mudoAntes = null; // {video, muted, buscouDuracao} — restaura no MESMO elemento (B51)

  // Qualidade: estado único por vídeo, reset ao trocar (P0: mapa de
  // tentativas nunca resetava e "desistiu" virava sucesso eterno).
  // Desistir = pausa de 60 s (rede/usuário mandam), depois tenta de
  // novo; confirmado só quando a leitura bate com o alvo exato.
  var qualidade = null; // {vid, alvo, tentativas, ultima, confirmado, desistiuAte}
  function resetQualidade() { qualidade = null; diag.qualidadeDesistiu = false; }
  window.__jaciResetQualidade = resetQualidade;

  function cuidarQualidade() {
    try {
      var mp = document.querySelector('#movie_player');
      var vid = idVideoAtual();
      var v = videoPrincipal();
      if (v) {
        diag.videoAltura = v.videoHeight || 0;
        diag.videoLargura = v.videoWidth || 0;
        var r = v.getBoundingClientRect();
        diag.videoRect = Math.round(r.width) + 'x' + Math.round(r.height);
        diag.readyState = v.readyState;
        diag.tempoAtual = Math.round(v.currentTime || 0);
        diag.pausado = v.paused;
      }
      if (!vid) { resetQualidade(); return; }
      if (!qualidade || qualidade.vid !== vid) {
        qualidade = { vid: vid, alvo: null, tentativas: 0, ultima: 0,
                      confirmado: false, desistiuAte: 0 };
        diag.qualidadeDesistiu = false;
      }
      if (!mp || !mp.getAvailableQualityLevels) {
        // API do player desktop pode não existir no m.youtube (B35):
        // declarado no diagnóstico em vez de no-op silencioso.
        diag.qualidadeApi = false;
        return;
      }
      diag.qualidadeApi = true;
      if (mp.getPlaybackQuality) diag.qualidadeReal = mp.getPlaybackQuality();
      var niveis = mp.getAvailableQualityLevels() || [];
      // Adaptativo (B34): teto 1080/720, piso 480 (large); rede
      // fraca/economia de dados baixa o teto em vez de travar.
      var conexao = navigator.connection || {};
      var tetos = (conexao.saveData || /(^|-)2g$/.test(conexao.effectiveType || ''))
        ? ['large', 'medium']
        : (conexao.effectiveType === '3g' ? ['hd720', 'large'] : ['hd1080', 'hd720', 'large']);
      var alvo = tetos.find(function (q) { return niveis.indexOf(q) >= 0; });
      if (!alvo) return;
      diag.qualidadeAlvo = alvo;
      if (qualidade.alvo !== alvo) { // rede mudou: recomeça a contagem
        qualidade.alvo = alvo; qualidade.tentativas = 0;
        qualidade.confirmado = false; qualidade.desistiuAte = 0;
        diag.qualidadeDesistiu = false;
      }
      if (diag.qualidadeReal === alvo) { qualidade.confirmado = true; return; }
      if (qualidade.confirmado) return; // usuário/rede mudou depois: não briga
      var agora = Date.now();
      if (agora < qualidade.desistiuAte) return; // desistiu por ora
      if (agora - qualidade.ultima < 2000) return; // aguarda confirmação
      if (qualidade.tentativas >= 5) {
        qualidade.desistiuAte = agora + 60000;
        qualidade.tentativas = 0;
        diag.qualidadeDesistiu = true;
        return;
      }
      qualidade.tentativas++;
      qualidade.ultima = agora;
      if (mp.setPlaybackQualityRange) mp.setPlaybackQualityRange('large', alvo);
      if (mp.setPlaybackQuality) mp.setPlaybackQuality(alvo);
    } catch (e) { erroDiag(e); }
  }

  var tiqueCosmetico = 0;
  function limpezaCosmetica() {
    document.querySelectorAll('ytm-ad-slot-renderer, ytm-promoted-video-renderer, ytm-in-feed-ad-layout-renderer, ytm-companion-slot-renderer, .ytp-ad-overlay-container')
      .forEach(function (e) { e.remove(); });
    // Falso positivo (B47): só o SELO do card diz Patrocinado;
    // título legítimo com a palavra não some. Card já checado com
    // selo presente não é revarrido (otimização de observer/timer).
    document.querySelectorAll('ytm-rich-item-renderer, ytm-video-with-context-renderer')
      .forEach(function (e) {
        if (e.dataset && e.dataset.jaciChecado) return;
        var selos = e.querySelectorAll('.badge-shape-wiz__text, ytm-badge-supported-renderer, .ytm-badge, [class*="badge"]');
        for (var i = 0; i < selos.length; i++) {
          if (/^(Patrocinado|Sponsored)$/.test((selos[i].textContent || '').trim())) { e.remove(); return; }
        }
        if (selos.length && e.dataset) e.dataset.jaciChecado = '1';
      });
    document.querySelectorAll('ytm-rich-section-renderer, ytm-shelf-renderer, ytm-item-section-renderer')
      .forEach(function (e) {
        if (e.dataset && e.dataset.jaciChecado) return;
        var cab = e.querySelector('h2, ytm-shelf-header-renderer');
        var titulo = cab ? (cab.textContent || '').trim() : '';
        if (/^(Joguinhos|Playables)$/.test(titulo)) { e.remove(); return; }
        if (titulo && e.dataset) e.dataset.jaciChecado = '1';
      });
  }

  setInterval(function () {
    // Oculto e nada tocando: pausa (B53). Oculto tocando (PiP/áudio):
    // anúncio continua tratado; cosmético/qualidade esperam voltar.
    var ocultoTocando = tocandoOculto();
    if (document.hidden && !ocultoTocando) return;
    if (!document.hidden) {
      try {
        var login = window.ytcfg && (ytcfg.get ? ytcfg.get('LOGGED_IN')
          : (ytcfg.data_ && ytcfg.data_.LOGGED_IN));
        diag.login = typeof login === 'boolean' ? login : null;
      } catch (e) { diag.login = null; }
    }

    // Skip/mudo/seek SÓ no vídeo do player em anúncio (P0: nunca
    // mutar/buscar num preview ou no vídeo principal fora do ad).
    var adPlayer = document.querySelector('#movie_player.ad-showing, #movie_player.ad-interrupting, .html5-video-player.ad-showing, .html5-video-player.ad-interrupting, ytm-player.ad-showing, ytm-player.ad-interrupting');
    var player = adPlayer || document.querySelector(SELETOR_PLAYER);
    if (player) {
      var b = player.querySelector('.ytp-ad-skip-button, .ytp-skip-ad-button, .ytp-ad-skip-button-modern, .ytm-ad-skip-button, button[aria-label*="Pular anúncio"], button[aria-label*="Skip ad"]');
      if (b) { b.click(); diag.anunciosPulados++; }
    }
    var vAd = adPlayer ? adPlayer.querySelector('video') : null;
    if (vAd) {
      if (!mudoAntes || mudoAntes.video !== vAd) {
        // Mudo UMA vez por anúncio: se o usuário desmutar, respeita.
        mudoAntes = { video: vAd, muted: vAd.muted, buscouDuracao: 0 };
        vAd.muted = true;
      }
      if (isFinite(vAd.duration) && vAd.duration > 0 &&
          vAd.currentTime < vAd.duration - 0.5 &&
          Math.abs(mudoAntes.buscouDuracao - vAd.duration) > 1) {
        mudoAntes.buscouDuracao = vAd.duration; // seek uma vez por duração
        try { vAd.currentTime = vAd.duration - 0.1; } catch (e) { /* segue */ }
      }
    } else if (mudoAntes) {
      mudoAntes.video.muted = mudoAntes.muted; // mesmo elemento (B51)
      mudoAntes = null;
    }
    if (document.hidden) return; // resto é cosmético/qualidade
    cuidarQualidade();
    if (++tiqueCosmetico % 3 === 0) limpezaCosmetica(); // ~2,4 s, não 800 ms
  }, 800);

  // Diálogo anti-bloqueador: fecha e retoma. Observer filtrado
  // (P0 otimização): só agenda quando um nó de enforcement/dialog
  // entra — mutação comum do feed não varre o documento. Oculto,
  // rAF não roda: usa timeout pra flag não travar (PiP tocando).
  var dialogoAgendado = false;
  function fecharDialogos() {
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
  }
  function vigiarDialogo(mutacoes) {
    if (dialogoAgendado) return;
    var relevante = !mutacoes || mutacoes.some(function (m) {
      return Array.prototype.some.call(m.addedNodes || [], function (n) {
        if (n.nodeType !== 1) return false;
        var nome = (n.tagName || '').toLowerCase();
        return nome.indexOf('enforcement') >= 0 || nome.indexOf('dialog') >= 0 ||
          nome.indexOf('popup') >= 0 ||
          (n.querySelector && !!n.querySelector(
            'ytm-enforcement-message-view-model, ytd-enforcement-message-view-model'));
      });
    });
    if (!relevante) return;
    dialogoAgendado = true;
    if (document.hidden) setTimeout(fecharDialogos, 50);
    else requestAnimationFrame(fecharDialogos);
  }
  new MutationObserver(vigiarDialogo).observe(document.documentElement, {
    childList: true, subtree: true
  });

  // Não entregar download do vídeo anterior: limpa ao trocar de página.
  document.addEventListener('yt-navigate-start', function () {
    window.__jaciResposta = null;
    resetQualidade();
    if (mudoAntes) { mudoAntes.video.muted = mudoAntes.muted; mudoAntes = null; }
  });
  document.addEventListener('yt-navigate-finish', function () { diag.spaNavegacoes++; });
  // Voltar/avançar (popstate) também troca o vídeo: resposta do
  // anterior não pode alimentar download do novo.
  window.addEventListener('popstate', function () {
    window.__jaciResposta = null;
    resetQualidade();
    if (mudoAntes) { mudoAntes.video.muted = mudoAntes.muted; mudoAntes = null; }
  });

  // SponsorBlock (API pública, hash prefixo p/ privacidade): pula
  // patrocínio/auto-promo. P0: geração por vídeo (resposta velha de
  // A->B->A não sobrescreve), segmentos validados (forma, faixa,
  // teto, ordenados/sem sobrepor) e retry com backoff em falha
  // transitória (antes: erro = nunca mais tentava neste vídeo).
  (function () {
    var atual = null, segmentos = [], geracao = 0, tentativas = 0, proximaTentativa = 0;
    var ultimoPulo = ''; // evita loop se o seek não pegar
    function validarSegmentos(item) {
      if (!item || !Array.isArray(item.segments)) return [];
      var limpos = [];
      item.segments.slice(0, 100).forEach(function (s) {
        var seg = s && s.segment;
        if (!Array.isArray(seg) || seg.length !== 2) return;
        var ini = Number(seg[0]), fim = Number(seg[1]);
        if (!isFinite(ini) || !isFinite(fim)) return;
        if (ini < 0 || fim <= ini + 0.3 || fim - ini > 3600) return;
        limpos.push([ini, fim]);
      });
      limpos.sort(function (a, b) { return a[0] - b[0]; });
      var semSobrepor = [];
      limpos.forEach(function (seg) {
        var ultimo = semSobrepor[semSobrepor.length - 1];
        if (ultimo && seg[0] < ultimo[1]) ultimo[1] = Math.max(ultimo[1], seg[1]);
        else semSobrepor.push(seg);
      });
      return semSobrepor.slice(0, 50);
    }
    async function buscar(v, gen) {
      try {
        if (!crypto || !crypto.subtle) return; // sem hash, sem vazar id
        var buf = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(v));
        var hex = Array.prototype.map.call(new Uint8Array(buf),
          function (b) { return b.toString(16).padStart(2, '0'); }).join('');
        var controle = typeof AbortController !== 'undefined' ? new AbortController() : null;
        var relogio = controle ? setTimeout(function () { controle.abort(); }, 6000) : null;
        var categorias = encodeURIComponent('["sponsor","selfpromo","interaction"]');
        var r = await fetch('https://sponsor.ajay.app/api/skipSegments/' + hex.slice(0, 4) +
          '?categories=' + categorias,
          controle ? { signal: controle.signal } : undefined);
        if (relogio) clearTimeout(relogio);
        if (gen !== geracao || atual !== v) return; // geração velha
        if (r.status === 404) { segmentos = []; diag.sponsorSegmentos = 0; return; }
        if (!r.ok) throw new Error('sponsor ' + r.status);
        var lista = await r.json();
        if (gen !== geracao || atual !== v) return;
        if (!Array.isArray(lista)) throw new Error('sponsor forma');
        var item = lista.find(function (x) { return x && x.videoID === v; });
        segmentos = validarSegmentos(item);
        diag.sponsorSegmentos = segmentos.length;
        tentativas = 0;
      } catch (e) {
        if (gen !== geracao || atual !== v) return;
        segmentos = []; diag.sponsorSegmentos = 0;
        if (tentativas < 3) { // retry 5s/15s/45s, só neste vídeo/geração
          tentativas++;
          proximaTentativa = Date.now() + [5000, 15000, 45000][tentativas - 1];
        }
      }
    }
    setInterval(function () {
      if (document.hidden && !tocandoOculto()) return; // PiP continua
      var v = idVideoAtual();
      if (!v) {
        if (atual !== null) { atual = null; segmentos = []; geracao++; diag.sponsorSegmentos = 0; }
        return;
      }
      if (v !== atual) {
        atual = v; segmentos = []; tentativas = 0; proximaTentativa = 0;
        ultimoPulo = ''; diag.sponsorSegmentos = 0;
        buscar(v, ++geracao);
      } else if (proximaTentativa && Date.now() >= proximaTentativa) {
        proximaTentativa = 0;
        buscar(v, geracao);
      }
      if (!segmentos.length) return;
      if (document.querySelector('.ad-showing, .ad-interrupting')) return;
      var vid = videoPrincipal();
      if (!vid || vid.paused) return;
      for (var i = 0; i < segmentos.length; i++) {
        var seg = segmentos[i];
        if (vid.currentTime < seg[0] - 1) ultimoPulo = ''; // voltou antes: pode pular de novo
        var chave = v + ':' + seg[0] + '-' + seg[1];
        if (vid.currentTime >= seg[0] && vid.currentTime < seg[1] - 0.3 &&
            chave !== ultimoPulo &&
            (!isFinite(vid.duration) || seg[1] <= vid.duration + 1)) {
          ultimoPulo = chave;
          vid.currentTime = seg[1];
          diag.sponsorPulos++;
          break;
        }
      }
    }, 500);
  })();

  // SPA scroll com dono único (este script — B26/B28). P0 destino/
  // token: cada navegação gera token; timer de restore velho (A->B->A
  // rápido) não restaura por cima, toque do usuário cancela só o
  // restore vigente, e watch/shorts nunca restauram scroll de feed.
  (function () {
    var pos = {};
    var rota = location.pathname + location.search;
    var navegando = false;
    var token = 0;
    function rotaAgora() { return location.pathname + location.search; }
    function restauravel(r) { return !/^\/(watch|shorts)(\/|$|\?)/.test(r); }
    function gravar(r, y) {
      pos[r] = y;
      var chaves = Object.keys(pos);
      if (chaves.length > 50) delete pos[chaves[0]]; // teto do mapa
    }
    setInterval(function () {
      if (navegando || document.hidden) return;
      var agora = rotaAgora();
      if (agora !== rota) { rota = agora; return; } // pushState sem finish: não grava na rota velha
      gravar(rota, window.scrollY);
    }, 400);
    document.addEventListener('yt-navigate-start', function () {
      gravar(rotaAgora(), window.scrollY); // origem real, antes da troca
      navegando = true;
      token++; // invalida restore pendente da navegação anterior
    });
    ['touchstart', 'wheel'].forEach(function (e) {
      document.addEventListener(e, function () { token++; }, { passive: true });
    });
    function restaurar(destino) {
      if (!restauravel(destino)) return;
      var y = pos[destino];
      if (typeof y !== 'number') return;
      var meuToken = ++token;
      [300, 700, 1200, 2000].forEach(function (espera, indice, lista) {
        setTimeout(function () {
          if (meuToken !== token || rotaAgora() !== destino) return;
          var maximo = Math.max(0, document.documentElement.scrollHeight - innerHeight);
          if (maximo >= y) window.scrollTo(0, y);
          else if (indice === lista.length - 1) window.scrollTo(0, Math.min(y, maximo));
        }, espera);
      });
    }
    document.addEventListener('yt-navigate-finish', function () {
      rota = rotaAgora();
      navegando = false;
      restaurar(rota);
    });
    window.addEventListener('popstate', function () {
      rota = rotaAgora();
      navegando = false;
      restaurar(rota);
    });
  })();
})();
