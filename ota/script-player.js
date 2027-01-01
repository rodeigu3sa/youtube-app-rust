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

  var CAMPOS_ANUNCIO = ['adPlacements', 'playerAds', 'adSlots', 'adBreakHeartbeatParams'];

  function limpar(obj) {
    if (!obj || typeof obj !== 'object') return obj;
    for (var i = 0; i < CAMPOS_ANUNCIO.length; i++) {
      if (CAMPOS_ANUNCIO[i] in obj) delete obj[CAMPOS_ANUNCIO[i]];
    }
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
          if (url.indexOf('/youtubei/v1/player') === -1 && url.indexOf('/get_video_info') === -1) {
            return resp;
          }
          return resp.clone().json().then(function (json) {
            window.__jaciResposta = json; limpar(json);
            return new Response(JSON.stringify(json), {
              status: resp.status, statusText: resp.statusText, headers: resp.headers
            });
          }).catch(function () { return resp; });
        } catch (e) { return resp; }
      });
    };
  }

  // JSON.parse das respostas embutidas
  var parseOriginal = JSON.parse;
  JSON.parse = function (texto) {
    var obj = parseOriginal.apply(this, arguments);
    if (typeof texto === 'string' && texto.indexOf('adPlacements') !== -1) limpar(obj);
    return obj;
  };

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
