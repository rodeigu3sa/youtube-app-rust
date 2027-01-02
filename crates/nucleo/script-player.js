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
  try{var mp=document.querySelector('#movie_player'); var vid=new URLSearchParams(location.search).get('v'); if(mp&&vid&&mp.getAvailableQualityLevels){var niveis=mp.getAvailableQualityLevels()||[]; var alvo=['hd1080','hd720','large'].find(function(q){return niveis.indexOf(q)>=0;}); if(alvo&&window.__jaciQualidade!==vid+alvo){window.__jaciQualidade=vid+alvo; if(mp.setPlaybackQualityRange)mp.setPlaybackQualityRange(alvo,alvo); if(mp.setPlaybackQuality)mp.setPlaybackQuality(alvo);}}}catch(e){}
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

// SponsorBlock (API pública, hash prefixo p/ privacidade — arquitetura
// open source conhecida, código nosso): pula patrocínio/auto-promo.
(function(){
  var atual=null, segmentos=[];
  function id(){return new URLSearchParams(location.search).get('v');}
  async function buscar(v){
    try{
      var buf=await crypto.subtle.digest('SHA-256',new TextEncoder().encode(v));
      var hex=[...new Uint8Array(buf)].map(b=>b.toString(16).padStart(2,'0')).join('');
      var r=await fetch('https://sponsor.ajay.app/api/skipSegments/'+hex.slice(0,4)+'?categories=["sponsor","selfpromo","interaction"]');
      if(!r.ok)return; var lista=await r.json();
      var item=(lista||[]).find(function(x){return x.videoID===v;});
      segmentos=item?item.segments.map(function(s){return s.segment;}):[];
    }catch(e){segmentos=[];}
  }
  setInterval(function(){
    var v=id(); if(v&&v!==atual){atual=v;segmentos=[];buscar(v);}
    var vid=document.querySelector('video'); if(!vid||!segmentos.length)return;
    for(var i=0;i<segmentos.length;i++){var s=segmentos[i];
      if(vid.currentTime>=s[0]&&vid.currentTime<s[1]-0.3){vid.currentTime=s[1];break;}}
  },500);
})();

// SPA: guarda/restaura rolagem por rota (estado sem recarregar).
(function(){var pos={};var rota=location.pathname+location.search;
setInterval(function(){pos[rota]=window.scrollY;},400);
document.addEventListener('yt-navigate-finish',function(){rota=location.pathname+location.search;var y=pos[rota];if(y)setTimeout(function(){window.scrollTo(0,y);},300);});
})();
