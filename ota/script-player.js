// Script de player próprio (arquitetura reaproveitada do estudo do
// AdBlockTube: anúncio em vídeo vem do mesmo servidor do vídeo, então
// quem trata é script no player — código nosso, nada copiado dele).
// Remove campos de anúncio das respostas do player antes de o YouTube
// agendar o anúncio, e fecha diálogo anti-bloqueador retomando o vídeo.
(function () {
  'use strict';
  if (!/(^|\.)youtube\.com$/.test(location.hostname)) return;
  if (window.__jaciPlayer) return;
  window.__jaciPlayer = true;

  var CAMPOS_ANUNCIO = ['adPlacements', 'playerAds', 'adSlots', 'adBreakHeartbeatParams','muteOnStart','adInfo','adsControlFlowOpportunityType'];

  function limpar(obj, profundidade) {
    if (!obj || typeof obj !== 'object' || (profundidade||0)>12) return obj;
    for (var i = 0; i < CAMPOS_ANUNCIO.length; i++) if (CAMPOS_ANUNCIO[i] in obj) delete obj[CAMPOS_ANUNCIO[i]];
    for (var k in obj) { var v=obj[k]; if (v && typeof v==='object') limpar(v,(profundidade||0)+1); }
    return obj;
  }

  // ytInitialPlayerResponse inicial
  try {
    var inicial = window.ytInitialPlayerResponse;
    if (inicial) limpar(inicial);
    Object.defineProperty(window, 'ytInitialPlayerResponse', {
      configurable: true,
      get: function () { return inicial; },
      set: function (v) { inicial = limpar(v); window.__jaciResposta = inicial; }
    });
  } catch (e) { /* página sem player: segue */ }

  // Respostas JSON do player (fetch)
  var fetchOriginal = window.fetch;
  if (fetchOriginal) {
    window.fetch = function () {
      return fetchOriginal.apply(this, arguments).then(function (resp) {
        try {
          var url = (resp && resp.url) || '';
          if (!/\/youtubei\/v1\/(player|next|get_watch)/.test(url) && url.indexOf('/get_video_info') === -1) {
            return resp;
          }
          return resp.clone().json().then(function (json) {
            window.__jaciResposta = json; limpar(json);
            var cab=new Headers(resp.headers); cab.delete('content-length'); cab.delete('content-encoding');
            return new Response(JSON.stringify(json), { status: resp.status, statusText: resp.statusText, headers: cab });
          }).catch(function () { return resp; });
        } catch (e) { return resp; }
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


  // Reforço: XHR + get_watch/next + skip/mute vazamento
  var xhrOpen=XMLHttpRequest.prototype.open, xhrSend=XMLHttpRequest.prototype.send;
  XMLHttpRequest.prototype.open=function(m,u){this.__jaciUrl=u;return xhrOpen.apply(this,arguments);};
  XMLHttpRequest.prototype.send=function(){var x=this; if(x.__jaciUrl&&/youtubei\/v1\/(player|next|get_watch)/.test(x.__jaciUrl)){x.addEventListener('readystatechange',function(){if(x.readyState===4){try{var j=JSON.parse(x.responseText);limpar(j);window.__jaciResposta=j;}catch(e){}}});} return xhrSend.apply(this,arguments);};
  setInterval(function(){var b=document.querySelector('.ytp-ad-skip-button,.ytp-skip-ad-button,.ytp-ad-skip-button-modern,button[aria-label*="Pular"],button[aria-label*="Skip"],.ytm-ad-skip-button'); if(b)b.click(); var ad=document.querySelector('#movie_player.ad-showing,#movie_player.ad-interrupting,.html5-video-player.ad-showing,.html5-video-player.ad-interrupting'); var v=document.querySelector('video'); if(ad&&v){if(window.__jaciMudoAntes===undefined)window.__jaciMudoAntes=v.muted; v.muted=true; if(isFinite(v.duration)&&v.duration>0&&v.currentTime<v.duration-0.5){try{v.currentTime=v.duration-0.1;}catch(e){}}} else if(v&&window.__jaciMudoAntes!==undefined){v.muted=window.__jaciMudoAntes; delete window.__jaciMudoAntes;}document.querySelectorAll('ytm-ad-slot-renderer,ytm-promoted-video-renderer,ytm-in-feed-ad-layout-renderer,ytm-companion-slot-renderer,.ytp-ad-overlay-container').forEach(function(e){e.remove();});
  document.querySelectorAll('ytm-rich-item-renderer,ytm-video-with-context-renderer').forEach(function(e){if(/Patrocinado|Sponsored/.test(e.textContent||''))e.remove();});
  try{var mp=document.querySelector('#movie_player'); var vid=new URLSearchParams(location.search).get('v'); if(mp&&vid&&window.__jaciQualidade!==vid&&mp.setPlaybackQualityRange){window.__jaciQualidade=vid; mp.setPlaybackQualityRange('hd720','hd720');}}catch(e){}
  document.querySelectorAll('ytm-rich-section-renderer,ytm-shelf-renderer,ytm-item-section-renderer').forEach(function(e){if(/Joguinhos|Playables/.test((e.querySelector('h2,ytm-shelf-header-renderer')||{}).textContent||''))e.remove();});
  },800);

  // Diálogo anti-bloqueador: fecha e retoma
  function vigiarDialogo() {
    var dialogos = document.querySelectorAll(
      'ytm-enforcement-message-view-model, ytd-enforcement-message-view-model');
    dialogos.forEach(function (d) {
      var caixa = d.closest('tp-yt-paper-dialog, ytm-popup-container, [role="dialog"]') || d;
      caixa.style.display = 'none';
    });
    if (dialogos.length) {
      var video = document.querySelector('video');
      if (video && video.paused) video.play().catch(function () {});
    }
  }
  new MutationObserver(vigiarDialogo).observe(document.documentElement, {
    childList: true, subtree: true
  });
})();

// Não entregar download do vídeo anterior: limpa ao trocar de página.
document.addEventListener('yt-navigate-start', () => { window.__jaciResposta = null; });
