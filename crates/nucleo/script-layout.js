// ==UserScript==
// @name         YouTube App iOS — Safari Web App (Anderson)
// @namespace    jaci.local
// @version      3.3.0
// @description  Replica o layout do app iOS do YouTube (medido das capturas de 01/01/2027) no m.youtube.com. IMPORTANTE: extensão do Safari NÃO roda em web app da Tela de Início — crie o ícone com "Abrir como App Web" DESLIGADO para abrir no Safari, onde Userscripts/Vinegar/wBlock funcionam. Mantém Shorts. Esconde banner "abrir no app", upsell Premium e anúncios cosméticos.
// @match        *://m.youtube.com/*
// @match        *://www.youtube.com/*
// @run-at       document-start
// @inject-into  content
// @grant        none
// ==/UserScript==

(() => {
  'use strict';
  if (!/(^|\.)youtube\.com$/.test(location.hostname)) return;
  // Guarda de dupla injeção: OTA + embutido (ou reinjeção) não
  // duplicam listeners/intervalos/chrome.
  if (window.__jaciLayout) return;
  window.__jaciLayout = true;
  // Config especificada pelo núcleo Rust (tokens injetados pela
  // casca antes deste script); no Safari avulso valem os padrões.
  const CFG = window.__jaciConfig || {};
  const cfgNum = (v, padrao) => (typeof v === 'number' && isFinite(v) ? v : padrao);
  if (location.hostname === 'music.youtube.com') {
    // Music tem chrome próprio: aqui só some upsell Premium e
    // banner "abrir no app" (vazavam no vídeo de 02/01 07:21).
    const cssMusic = `
      ytmusic-mealbar-promo-renderer, ytmusic-premium-upsell-renderer,
      ytmusic-app-promo-renderer, .ytmusic-open-app-banner,
      ytm-mealbar-promo-renderer, ytm-premium-upsell-renderer,
      ytm-app-promo-renderer, [class*="open-app"]{ display:none!important; }`;
    const aplicarMusic = () => {
      if (!document.getElementById('jaci-music-css')) {
        const st = document.createElement('style');
        st.id = 'jaci-music-css'; st.textContent = cssMusic;
        (document.head || document.documentElement).appendChild(st);
      }
      document.querySelectorAll(
        'tp-yt-paper-dialog, ytmusic-dialog-renderer, ytm-dialog-renderer, .dialog-container'
      ).forEach((d) => {
        if (/premium|abrir no app|open in app|obter o app|get the app/i.test(d.textContent || '')) {
          d.style.setProperty('display', 'none', 'important');
        }
      });
    };
    aplicarMusic();
    document.addEventListener('DOMContentLoaded', aplicarMusic, { once: true });
    setInterval(aplicarMusic, 4000);
    return;
  }

  /* ================= Opções ================= */
  const OPCOES = {
    temaClaro: true,            // app nas capturas está em tema claro; Shorts continua escuro
    esconderBannerApp: true,    // "abrir no app" / promo do app
    esconderUpsellPremium: true,
    esconderAnunciosCosmeticos: true, // cards patrocinados do feed (vídeo é Vinegar/wBlock)
    esconderComentarios: false,
    esconderRelacionados: false,
    barraFlutuante: !window.__jaciApp,       // pill de vidro: Início · Shorts · + · você
    cabecalhoApp: !window.__jaciApp,         // logo + mensagens + notificações + busca
    linhaDeFeeds: !window.__jaciApp,         // Início · Inscrições · Música · Ao vivo · Podcasts · Mais
    seloDeTeste: !window.__jaciApp,          // mostra "Jaci ✓" por 2,5 s ao carregar, pra confirmar que rodou
  };

  // Rodando numa aba do Safari (não em web app): a barra do Safari ocupa o rodapé,
  // então a pill flutuante sobe um pouco pra não colidir com ela.
  const ua = navigator.userAgent;
  const ehSafari = /Version\/[\d.]+.*Safari\//.test(ua) && !/CriOS|FxiOS|EdgiOS|OPiOS|Orion/.test(ua);
  const emAbaSafari = !window.__jaciApp && ehSafari && !window.navigator.standalone &&
    !window.matchMedia('(display-mode: standalone)').matches;
  const respiroRodape = emAbaSafari ? '64px' : '14px';

  const ROTAS = {
    inicio: '/',
    shorts: '/shorts',
    voce: '/feed/you',
    inscricoes: '/feed/subscriptions',
    musica: 'https://music.youtube.com/', // YouTube Music dentro do app
    aoVivo: '/results?search_query=ao+vivo&sp=EgJAAQ%253D%253D',
    podcasts: '/podcasts',
    mais: '/feed/trending',
    notificacoes: '/feed/notifications',
    entrar: 'https://accounts.google.com/ServiceLogin?service=youtube&continue=https%3A%2F%2Fm.youtube.com%2F',
    enviarVideo: 'https://studio.youtube.com/upload',
    aoVivoStudio: 'https://studio.youtube.com/live',
  };

  /* ================= Rota atual ================= */
  // Segmento exato, igual ao núcleo Rust (P0: /feed/youfoo,
  // /podcastsfoo, /channel/ pelado não casam).
  const segmento = (p, base) => p === base || p.startsWith(base + '/');
  const canalComNome = (p) => {
    const resto = p.startsWith('/@') ? p.slice(2)
      : p.startsWith('/channel/') ? p.slice(9)
      : p.startsWith('/c/') ? p.slice(3)
      : p.startsWith('/user/') ? p.slice(6) : null;
    return !!resto && !resto.startsWith('/');
  };
  const rotaDeCaminho = (p) => {
    if (p === '/' || p === '') return 'inicio';
    if (segmento(p, '/shorts')) return 'shorts';
    if (segmento(p, '/watch')) return 'assistir';
    if (segmento(p, '/results')) return 'busca';
    if (segmento(p, '/feed/you') || segmento(p, '/feed/library') || segmento(p, '/feed/history')) return 'voce';
    if (segmento(p, '/feed/subscriptions')) return 'inscricoes';
    if (segmento(p, '/feed/notifications')) return 'notificacoes';
    if (segmento(p, '/podcasts')) return 'podcasts';
    if (canalComNome(p)) return 'canal';
    return 'outra';
  };
  const rotaAtual = () => rotaDeCaminho(location.pathname);

  /* ================= CSS — medidas das capturas (430×932 pt) =================
     Cabeçalho ~52 pt · linha de feeds ~48 pt, chip 36 pt · thumbnail full-bleed
     título 17/22 semibold · metadados 13 pt #606060 · duração badge 12 pt
     barra flutuante: margem lateral 32 pt, altura 58 pt, raio 29 pt,
     fundo de vidro, item selecionado em pill interna.                        */
  const css = `
  :root{
    --jaci-bg:#ffffff; --jaci-texto:#0f0f0f; --jaci-sec:#606060;
    --jaci-chip:#f2f2f2; --jaci-selecionado:#f2f2f2; --jaci-linha:rgba(0,0,0,.08);
    /* Vidro JS: altura 62/raio 31 e alpha claro .72 são tokens Rust
       (vidro.rs) injetados pela casca; fallback do Safari avulso é o
       mesmo .72. Alpha CSS .72 não é o slider de transparência .5
       do glassEffect nativo — são parâmetros diferentes. */
    --jaci-vidro:rgba(255,255,255,${cfgNum(CFG.transparenciaJS, .72)}); --jaci-vidro-borda:rgba(0,0,0,.07);
    --jaci-vidro-altura:${cfgNum(CFG.vidroAltura, 62)}px; --jaci-vidro-raio:${cfgNum(CFG.vidroRaio, 31)}px;
    --jaci-topo:env(safe-area-inset-top,0px); --jaci-base:env(safe-area-inset-bottom,0px);
    --jaci-cabecalho:52px; --jaci-feeds:48px;
  }
  html{ -webkit-text-size-adjust:100%; }
  body{ -webkit-tap-highlight-color:transparent; touch-action:manipulation; overscroll-behavior-y:none; }
  ${OPCOES.temaClaro ? `
  html,body,ytm-app,ytm-browse,ytm-watch,ytm-search,ytm-section-list-renderer{ background:var(--jaci-bg)!important; color:var(--jaci-texto)!important; }
  html{ color-scheme:light; }
  ` : ''}
  input,textarea,select{ font-size:16px!important; } /* sem zoom ao tocar na busca */
  ::-webkit-scrollbar{ width:0!important; height:0!important; }

  /* some o chrome nativo da web; quem desenha é este script */
  ytm-mobile-topbar-renderer, ytm-pivot-bar-renderer, ytm-header, #header{ display:none!important; }
  [has-pivot-bar="true"] ytm-app{ padding-bottom:0!important; }
  ytm-app{ padding-top:0!important; padding-bottom:0!important; }
  html[data-jaci-rota="assistir"] ytm-app{ padding-top:0!important; padding-bottom:0!important; background:#000!important; }
  html[data-jaci-rota="shorts"] ytm-app{ padding-top:0!important; padding-bottom:0!important; background:#000!important; }
  html[data-jaci-rota="shorts"] body{ background:#000!important; }

  /* ---------- cabeçalho do app ---------- */
  #jaci-cabecalho{
    position:fixed; inset:0 0 auto 0; z-index:2147483000;
    padding-top:var(--jaci-topo); height:calc(var(--jaci-topo) + var(--jaci-cabecalho));
    display:flex; align-items:center; gap:4px; padding-left:16px; padding-right:10px;
    background:rgba(255,255,255,.94); -webkit-backdrop-filter:blur(20px) saturate(180%); backdrop-filter:blur(20px) saturate(180%);
    font-family:-apple-system,"SF Pro Text",Roboto,system-ui,sans-serif; color:var(--jaci-texto);
    box-sizing:border-box; user-select:none; -webkit-user-select:none;
  }
  ${window.__jaciApp ? "#jaci-cabecalho,#jaci-barra{display:none!important}" : ""} html[data-jaci-rota="assistir"] #jaci-cabecalho,
  html[data-jaci-rota="shorts"] #jaci-cabecalho{ display:none!important; }
  #jaci-logo{ display:flex; align-items:center; gap:5px; text-decoration:none; color:inherit; margin-right:auto; }
  #jaci-logo .jaci-play{ width:30px; height:21px; border-radius:5px; background:#ff0033; display:grid; place-items:center; flex:none; }
  #jaci-logo .jaci-play svg{ width:11px; height:11px; fill:#fff; margin-left:1px; }
  #jaci-logo .jaci-nome{ font-size:20px; font-weight:700; letter-spacing:-1.1px; line-height:1; }
  .jaci-icone-topo{ position:relative; width:42px; height:42px; display:grid; place-items:center; color:inherit; text-decoration:none; border:0; background:none; padding:0; cursor:pointer; }
  .jaci-icone-topo svg{ width:25px; height:25px; fill:none; stroke:currentColor; stroke-width:1.7; stroke-linecap:round; stroke-linejoin:round; }
  .jaci-badge{ position:absolute; top:3px; right:0; min-width:17px; height:17px; padding:0 4px; border-radius:9px;
    background:#e62117; color:#fff; font-size:10.5px; font-weight:600; line-height:17px; text-align:center; box-sizing:border-box; }

  /* ---------- linha de feeds ---------- */
  #jaci-feeds{
    position:fixed; left:0; right:0; z-index:2147482999;
    top:calc(var(--jaci-topo) + var(--jaci-cabecalho)); height:var(--jaci-feeds);
    display:flex; align-items:center; gap:20px; overflow-x:auto; scrollbar-width:none;
    padding:0 16px; box-sizing:border-box; background:rgba(255,255,255,.94);
    -webkit-backdrop-filter:blur(20px) saturate(180%); backdrop-filter:blur(20px) saturate(180%);
    font-family:-apple-system,"SF Pro Text",Roboto,system-ui,sans-serif; user-select:none; -webkit-user-select:none;
  }
  #jaci-feeds a{ flex:none; font-size:15.5px; font-weight:500; color:var(--jaci-texto); text-decoration:none;
    height:36px; line-height:36px; padding:0 2px; border-radius:18px; }
  #jaci-feeds a.jaci-ativo{ background:var(--jaci-selecionado); padding:0 14px; margin:0 -12px; box-shadow:inset 0 0 0 .5px rgba(0,0,0,.05); }
  html:not([data-jaci-rota="inicio"]):not([data-jaci-rota="inscricoes"]):not([data-jaci-rota="podcasts"]) #jaci-feeds{ display:none!important; }
  ${window.__jaciApp ? '' : `html[data-jaci-rota="inicio"] ytm-app, html[data-jaci-rota="inscricoes"] ytm-app, html[data-jaci-rota="podcasts"] ytm-app{
    padding-top:calc(var(--jaci-topo) + var(--jaci-cabecalho) + var(--jaci-feeds))!important; }
  html[data-jaci-rota="busca"] ytm-app, html[data-jaci-rota="voce"] ytm-app, html[data-jaci-rota="canal"] ytm-app, html[data-jaci-rota="outra"] ytm-app, html[data-jaci-rota="notificacoes"] ytm-app{
    padding-top:calc(var(--jaci-topo) + var(--jaci-cabecalho))!important; }
  /* conteúdo não some atrás da barra flutuante de vidro */
  html:not([data-jaci-rota="assistir"]):not([data-jaci-rota="shorts"]) ytm-app{
    padding-bottom:calc(96px + var(--jaci-base))!important; }`} ${window.__jaciApp ? '#jaci-feeds{display:none!important}' : ''}
  /* chips nativos de tópico somem onde a linha de feeds assume; no assistir, viram pill do app */
  html[data-jaci-rota="inicio"] ytm-feed-filter-chip-bar-renderer,
  html[data-jaci-rota="inscricoes"] ytm-feed-filter-chip-bar-renderer{ display:none!important; }
  .chip-container, ytm-chip-cloud-chip-renderer .chip-container{
    height:32px!important; border-radius:9px!important; background:var(--jaci-chip)!important; border:0!important;
    font-size:14px!important; font-weight:500!important; color:var(--jaci-texto)!important; padding:0 12px!important; }
  [chip-style].selected .chip-container, ytm-chip-cloud-chip-renderer[selected] .chip-container{
    background:#0f0f0f!important; color:#fff!important; }

  /* ---------- barra flutuante de vidro ---------- */
  #jaci-barra{
    position:fixed; z-index:2147483001; left:32px; right:32px;
    bottom:calc(${respiroRodape} + var(--jaci-base)); height:var(--jaci-vidro-altura); border-radius:var(--jaci-vidro-raio);
    display:flex; align-items:stretch; padding:5px; box-sizing:border-box;
    background:var(--jaci-vidro); border:.5px solid var(--jaci-vidro-borda);
    -webkit-backdrop-filter:blur(${cfgNum(CFG.vidroBlur, 26)}px) saturate(${cfgNum(CFG.vidroSaturate, 190)}%); backdrop-filter:blur(${cfgNum(CFG.vidroBlur, 26)}px) saturate(${cfgNum(CFG.vidroSaturate, 190)}%);
    box-shadow:0 10px 34px rgba(0,0,0,.14), inset 0 .5px 0 rgba(255,255,255,.65);
    font-family:-apple-system,"SF Pro Text",Roboto,system-ui,sans-serif; user-select:none; -webkit-user-select:none;
  }
  html[data-jaci-rota="assistir"] #jaci-barra{ display:none!important; }
  html[data-jaci-rota="shorts"] #jaci-barra{ background:rgba(28,28,30,.66); border-color:rgba(255,255,255,.14);
    box-shadow:0 10px 34px rgba(0,0,0,.4), inset 0 .5px 0 rgba(255,255,255,.18); }
  .jaci-aba{ flex:1; display:grid; place-items:center; border-radius:24px; color:var(--jaci-texto);
    text-decoration:none; border:0; background:none; padding:0; cursor:pointer; }
  html[data-jaci-rota="shorts"] .jaci-aba{ color:#fff; }
  .jaci-aba svg{ width:27px; height:27px; fill:none; stroke:currentColor; stroke-width:1.8; stroke-linecap:round; stroke-linejoin:round; }
  .jaci-aba.jaci-ativo{ background:rgba(0,0,0,.055); }
  html[data-jaci-rota="shorts"] .jaci-aba.jaci-ativo{ background:rgba(255,255,255,.20); }
  .jaci-aba.jaci-ativo svg.jaci-preenchido{ fill:currentColor; }
  .jaci-entrar{font-size:14px;font-weight:600;color:#065fd4;text-decoration:none;height:32px;line-height:30px;padding:0 12px;border:1px solid #d9d9d9;border-radius:999px;box-sizing:border-box} .jaci-rotulo{font-size:10px;line-height:12px;font-weight:500} .jaci-aba{flex-direction:column;gap:1px} .jaci-aba svg{width:24px;height:24px} :focus-visible{outline:2px solid #065fd4;outline-offset:2px} @media (prefers-color-scheme:dark){:root{--jaci-bg:#0f0f0f;--jaci-texto:#fff;--jaci-sec:#aaa;--jaci-chip:#272727;--jaci-selecionado:#272727;--jaci-vidro:rgba(28,28,30,.66);--jaci-vidro-borda:rgba(255,255,255,.14)} #jaci-cabecalho,#jaci-feeds{background:rgba(15,15,15,.94)} #jaci-folha{background:rgba(28,28,30,.96)}} @media (prefers-reduced-motion:reduce){*{transition:none!important}} .jaci-avatar{ width:27px; height:27px; border-radius:50%; object-fit:cover; display:block; background:#d9d9d9; }
  .jaci-aba.jaci-ativo .jaci-entrar{font-size:14px;font-weight:600;color:#065fd4;text-decoration:none;height:32px;line-height:30px;padding:0 12px;border:1px solid #d9d9d9;border-radius:999px;box-sizing:border-box} .jaci-rotulo{font-size:10px;line-height:12px;font-weight:500} .jaci-aba{flex-direction:column;gap:1px} .jaci-aba svg{width:24px;height:24px} :focus-visible{outline:2px solid #065fd4;outline-offset:2px} @media (prefers-color-scheme:dark){:root{--jaci-bg:#0f0f0f;--jaci-texto:#fff;--jaci-sec:#aaa;--jaci-chip:#272727;--jaci-selecionado:#272727;--jaci-vidro:rgba(28,28,30,.66);--jaci-vidro-borda:rgba(255,255,255,.14)} #jaci-cabecalho,#jaci-feeds{background:rgba(15,15,15,.94)} #jaci-folha{background:rgba(28,28,30,.96)}} @media (prefers-reduced-motion:reduce){*{transition:none!important}} .jaci-avatar{ box-shadow:0 0 0 1.6px currentColor; }

  /* folha do botão + (Criar) */
  #jaci-folha-fundo{ position:fixed; inset:0; z-index:2147483002; background:rgba(0,0,0,.32); display:none; }
  #jaci-folha{ position:fixed; z-index:2147483003; left:10px; right:10px; bottom:calc(10px + var(--jaci-base));
    background:rgba(250,250,250,.96); border-radius:22px; padding:10px 0 6px; display:none;
    -webkit-backdrop-filter:blur(${cfgNum(CFG.vidroBlur, 26)}px) saturate(${cfgNum(CFG.vidroSaturate, 190)}%); backdrop-filter:blur(${cfgNum(CFG.vidroBlur, 26)}px) saturate(${cfgNum(CFG.vidroSaturate, 190)}%);
    font-family:-apple-system,"SF Pro Text",Roboto,system-ui,sans-serif; color:var(--jaci-texto);
    box-shadow:0 18px 50px rgba(0,0,0,.25); }
  #jaci-folha.jaci-aberta, #jaci-folha-fundo.jaci-aberta{ display:block; }
  #jaci-folha h2{ font-size:17px; font-weight:600; margin:4px 20px 8px; }
  #jaci-folha a{ display:flex; align-items:center; gap:16px; padding:13px 20px; color:inherit; text-decoration:none; font-size:16px; }
  #jaci-folha a svg{ width:26px; height:26px; fill:none; stroke:currentColor; stroke-width:1.7; stroke-linecap:round; stroke-linejoin:round; flex:none; }
  #jaci-folha .jaci-nota{ font-size:12.5px; color:var(--jaci-sec); margin:2px 20px 10px; line-height:1.35; }

  /* ---------- feed: cards como no app ---------- */
  ytm-rich-item-renderer, ytm-video-with-context-renderer, ytm-video-card-renderer, ytm-media-item,
  ytm-rich-section-renderer, ytm-item-section-renderer{ margin:0!important; padding-left:0!important; padding-right:0!important; }
  .media-item-thumbnail-container, ytm-thumbnail-renderer, .video-thumbnail-container-compact,
  .media-item-thumbnail-container img, ytm-thumbnail-renderer img, .video-thumbnail-container-large,
  .video-thumbnail-container-large img, a.media-item-thumbnail-container, .ytm-media-item-thumbnail{
    border-radius:0!important; margin-left:0!important; margin-right:0!important; }
  /* régua oficial: Home 1 coluna full-bleed (430pt caía no
     breakpoint 2 colunas do rich grid); prateleira Shorts fica */
  html[data-jaci-rota="inicio"] ytm-rich-grid-renderer #contents,
  html[data-jaci-rota="inscricoes"] ytm-rich-grid-renderer #contents,
  html[data-jaci-rota="inicio"] ytm-rich-grid-renderer .rich-grid-contents,
  html[data-jaci-rota="inscricoes"] ytm-rich-grid-renderer .rich-grid-contents{
    display:block!important; grid-template-columns:minmax(0,1fr)!important; }
  html[data-jaci-rota="inicio"] ytm-rich-item-renderer, html[data-jaci-rota="inscricoes"] ytm-rich-item-renderer{
    width:100%!important; max-width:100%!important; flex:none!important; }
  ytm-rich-item-renderer .media-item-thumbnail-container,
  ytm-rich-item-renderer .video-thumbnail-container-large,
  ytm-video-with-context-renderer .media-item-thumbnail-container{
    width:100%!important; max-width:100%!important; }
  .media-item-info, .compact-media-item-info{ padding:10px 12px 18px!important; }
  ytm-reel-shelf-renderer .reel-shelf-thumbnail-container, ytm-shorts-lockup-view-model img,
  ytm-reel-item-renderer img{ border-radius:12px!important; }
  .media-item-headline, .compact-media-item-headline, h3.media-item-headline, .yt-core-attributed-string--link-inherit-color{
    font-size:17px!important; line-height:22px!important; font-weight:600!important; letter-spacing:-.2px!important; color:var(--jaci-texto)!important; }
  .media-item-metadata, .compact-media-item-metadata, .subhead, .media-item-byline{
    font-size:13px!important; line-height:17px!important; color:var(--jaci-sec)!important; font-weight:400!important; }
  .badge-shape-wiz__text, .thumbnail-overlay-badge-shape, ytm-thumbnail-overlay-time-status-renderer{
    font-size:12px!important; font-weight:500!important; border-radius:6px!important; background:rgba(0,0,0,.82)!important; color:#fff!important; }
  .channel-thumbnail-icon, ytm-profile-icon img{ border-radius:50%!important; }
  ytm-item-section-renderer{ border-bottom:0!important; }
  .section-header, h2.section-title, .shelf-title{ font-size:20px!important; font-weight:700!important; letter-spacing:-.3px!important; }

  /* ---------- assistir ---------- */
  html[data-jaci-rota="assistir"] #player-container-id, html[data-jaci-rota="assistir"] .player-container{
    position:sticky!important; top:0!important; z-index:60!important; background:#000!important; }
  .slim-video-information-title, ytm-slim-video-information-renderer .title{
    font-size:18px!important; line-height:23px!important; font-weight:700!important; letter-spacing:-.2px!important; }
  .slim-owner-bylines, .owner-bylines{ font-size:13px!important; color:var(--jaci-sec)!important; }
  button.yt-spec-button-shape-next--filled, .subscribe-button button, ytm-subscribe-button-renderer button{
    background:#0f0f0f!important; color:#fff!important; border-radius:18px!important; font-weight:600!important; }
  ytm-comments-entry-point-header-renderer, .comments-entry-point-teaser{
    background:var(--jaci-chip)!important; border-radius:12px!important; margin:12px!important; padding:12px!important; }
  .yt-spec-button-shape-next--tonal{ background:var(--jaci-chip)!important; border-radius:18px!important; font-weight:600!important; }

  /* vão branco do assistir (vídeo 07:21): player 16/9 colado no
     título, sem margem fantasma do contêiner web */
  html[data-jaci-rota="assistir"] #player-container-id,
  html[data-jaci-rota="assistir"] .player-container{
    aspect-ratio:16/9!important; height:auto!important; margin:0!important; padding:0!important; }
  html[data-jaci-rota="assistir"] #player-container-id video,
  html[data-jaci-rota="assistir"] .player-container video{
    width:100%!important; height:100%!important; object-fit:contain!important; }
  /* cadeia interna do player: sem isto o video height:100% de
     pai colapsado some e só legenda HTML aparece (preto) */
  html[data-jaci-rota="assistir"] .html5-video-player,
  html[data-jaci-rota="assistir"] .html5-video-container,
  html[data-jaci-mini="1"] .html5-video-player,
  html[data-jaci-mini="1"] .html5-video-container{
    position:absolute!important; inset:0!important;
    width:100%!important; height:100%!important; }
  html[data-jaci-rota="assistir"] #player-container-id video,
  html[data-jaci-mini="1"] #player-container-id video{
    position:absolute!important; inset:0!important; }
  /* thumbnail duplicada e chrome-top web sob barra nativa */
  html[data-jaci-rota="assistir"] .ytp-cued-thumbnail-overlay,
  html[data-jaci-rota="assistir"] .ytp-thumbnail-overlay,
  html[data-jaci-mini="1"] .ytp-cued-thumbnail-overlay,
  html[data-jaci-rota="assistir"] .ytp-chrome-top,
  html[data-jaci-mini="1"] .ytp-chrome-top,
  html[data-jaci-mini="1"] .ytp-chrome-bottom,
  html[data-jaci-mini="1"] .ytp-gradient-top,
  html[data-jaci-mini="1"] .ytp-gradient-bottom{ display:none!important; }
  html[data-jaci-rota="assistir"] ytm-watch{ margin-top:0!important; padding-top:0!important; }
  html[data-jaci-rota="assistir"] ytm-slim-video-information-renderer{ margin-top:0!important; }
  /* miniplayer: só o vídeo preenche o cartão, resto some */
  html[data-jaci-mini="1"]{ overflow:hidden!important; }
  html[data-jaci-mini="1"] ytm-app{ will-change:auto!important; transform:none!important; }
  html[data-jaci-mini="1"] #player-container-id,
  html[data-jaci-mini="1"] .player-container{
    position:fixed!important; inset:0!important; width:100vw!important; height:100dvh!important;
    aspect-ratio:auto!important; z-index:2147483000!important; background:#000!important; }
  html[data-jaci-mini="1"] #player-container-id video,
  html[data-jaci-mini="1"] .player-container video{
    width:100%!important; height:100%!important; object-fit:contain!important; }

  /* ---------- Shorts: tela cheia, chrome do app por cima ---------- */
  html[data-jaci-rota="shorts"] ytm-shorts-player, html[data-jaci-rota="shorts"] .reel-video-in-sequence{
    height:100dvh!important; background:#000!important; }
  html[data-jaci-rota="shorts"] .reel-player-overlay-actions{ bottom:calc(${window.__jaciApp ? '16px' : '104px'} + var(--jaci-base))!important; right:6px!important; }
  html[data-jaci-rota="shorts"] .reel-player-overlay-metadata{ bottom:calc(${window.__jaciApp ? '16px' : '104px'} + var(--jaci-base))!important; left:12px!important; right:76px!important; }
  html[data-jaci-rota="shorts"] .reel-player-header{ top:calc(var(--jaci-topo) + 6px)!important; }

  /* ---------- você / perfil / canal ---------- */
  .ytm-account-header, ytm-account-section-renderer .account-header{ padding:8px 16px!important; }
  .account-name, .channel-header-title{ font-size:24px!important; font-weight:800!important; letter-spacing:-.5px!important; }
  .account-handle, .channel-handle{ font-size:14px!important; color:#065fd4!important; }
  ytm-compact-link-renderer, .compact-link{ font-size:16px!important; padding:13px 16px!important; }

  /* ---------- troca de página com cara de app ---------- */
  ytm-app{ transition:opacity .2s ease, transform .3s cubic-bezier(.32,.72,0,1); will-change:opacity,transform; }
  html.jaci-trocando ytm-app{ opacity:0; transform:translateX(16px); }
  html.jaci-voltando ytm-app{ opacity:0; transform:translateX(-16px); }
  #jaci-progresso{ position:fixed; z-index:2147483005; top:0; left:0; height:2.5px; width:100%;
    background:#ff0033; transform-origin:0 50%; transform:scaleX(0); opacity:0; pointer-events:none; }
  #jaci-progresso.jaci-correndo{ opacity:1; transition:transform .9s cubic-bezier(.2,.7,.3,1); transform:scaleX(.82); }
  #jaci-progresso.jaci-pronto{ opacity:0; transition:transform .18s ease, opacity .3s ease .05s; transform:scaleX(1); }
  .jaci-aba, #jaci-feeds a, .jaci-icone-topo{ transition:transform .12s ease, background .2s ease; -webkit-tap-highlight-color:transparent; }
  .jaci-aba:active, #jaci-feeds a:active, .jaci-icone-topo:active{ transform:scale(.92); }
  *{ -webkit-tap-highlight-color:transparent; }

  #jaci-selo{ position:fixed; z-index:2147483004; left:50%; transform:translateX(-50%);
    top:calc(var(--jaci-topo) + 108px); background:#0f0f0f; color:#fff; font-size:13px; font-weight:600;
    padding:7px 14px; border-radius:16px; font-family:-apple-system,system-ui,sans-serif;
    opacity:0; transition:opacity .35s; pointer-events:none; }
  #jaci-selo.jaci-visivel{ opacity:.92; }

  /* ---------- limpezas (funções anteriores, sem tocar em Shorts) ---------- */
  ${OPCOES.esconderBannerApp ? `
  ytm-promoted-sparkles-web-renderer, ytm-app-promo-renderer, .ytm-open-app-banner,
  ytm-cta-renderer, [class*="open-app"], iron-overlay-backdrop{ display:none!important; }` : ''}
  ${OPCOES.esconderUpsellPremium ? `
  ytm-mealbar-promo-renderer, ytd-mealbar-promo-renderer, ytm-premium-upsell-renderer,
  ytm-promo-renderer, ytm-yt-upsell-renderer, [class*="premium-upsell"],
  ytm-button-renderer a[href*="/premium"], a[href*="youtube.com/premium"],
  a[href^="/premium"], a[href*="/paid_memberships"],
  ytm-compact-link-renderer:has(a[href*="/premium"]),
  ytm-compact-link-renderer:has(a[href*="/paid_memberships"]),
  ytm-settings-link-renderer:has(a[href*="/premium"]),
  ytm-account-section-renderer ytm-compact-link-renderer:has([class*="premium" i]){
    display:none!important; }` : ''}
  ${OPCOES.esconderAnunciosCosmeticos ? `
  ytm-ad-slot-renderer, ytm-promoted-video-renderer, ytm-display-ad-renderer,
  ytm-companion-slot-renderer, ytm-in-feed-ad-layout-renderer, .ad-container{ display:none!important; }` : ''}
  ${OPCOES.esconderComentarios ? `
  ytm-comments-entry-point-header-renderer{ display:none!important; }` : ''}
  ${OPCOES.esconderRelacionados ? `
  ytm-watch-next-secondary-results-renderer{ display:none!important; }` : ''}
  `;

  /* ================= Ícones (traço do app) ================= */
  const icone = {
    casa: '<svg class="jaci-preenchido" viewBox="0 0 24 24"><path d="M4 11.2 12 4l8 7.2V20a1.6 1.6 0 0 1-1.6 1.6h-4.2v-6.4H9.8v6.4H5.6A1.6 1.6 0 0 1 4 20Z"/></svg>',
    shorts: '<svg class="jaci-preenchido" viewBox="0 0 24 24"><path d="M10.2 3.1c.5-.9 1.8-1 2.5-.2l5.6 6.2c.7.8.5 2-.4 2.6l-3.4 2.1 3.6 2.2c.9.5 1.1 1.7.5 2.5l-2.2 3c-.6.8-1.8 1-2.6.4l-7.9-5.8c-.8-.6-1-1.7-.4-2.5l2.2-3.1-1.6-2.6c-.5-.8-.3-1.8.4-2.4l3.7-2.4Zm.6 6.2v5.4l4.7-2.7Z"/></svg>',
    mais: '<svg viewBox="0 0 24 24"><circle cx="12" cy="12" r="8.6"/><path d="M12 8.4v7.2M8.4 12h7.2"/></svg>',
    sino: '<svg viewBox="0 0 24 24"><path d="M18 16.5H6c1.2-1.6 1.8-3 1.8-5.7a4.2 4.2 0 1 1 8.4 0c0 2.7.6 4.1 1.8 5.7ZM10 19.4a2.2 2.2 0 0 0 4 0"/></svg>',
    busca: '<svg viewBox="0 0 24 24"><circle cx="10.8" cy="10.8" r="6.4"/><path d="m15.6 15.6 4.8 4.8"/></svg>',
    mensagens: '<svg viewBox="0 0 24 24"><path d="M20 5.5H4v10.6h4.2V20l4.6-3.9H20Z"/><path d="M7.6 9.4h8.8M7.6 12.6h5.4"/></svg>',
    enviar: '<svg viewBox="0 0 24 24"><path d="M12 16V4.8M7.8 8.8 12 4.6l4.2 4.2"/><path d="M4.5 15.5v3.2A1.8 1.8 0 0 0 6.3 20.5h11.4a1.8 1.8 0 0 0 1.8-1.8v-3.2"/></svg>',
    vivo: '<svg viewBox="0 0 24 24"><circle cx="12" cy="12" r="3.2"/><path d="M7.5 7.5a6.4 6.4 0 0 0 0 9M16.5 7.5a6.4 6.4 0 0 1 0 9M4.9 4.9a10 10 0 0 0 0 14.2M19.1 4.9a10 10 0 0 1 0 14.2"/></svg>',
    pessoa: '<svg viewBox="0 0 24 24"><circle cx="12" cy="8.2" r="3.8"/><path d="M4.8 20.2a7.4 7.4 0 0 1 14.4 0"/></svg>',
  };

  /* ================= Montagem do chrome ================= */
  const el = (tag, id, html) => {
    const n = document.createElement(tag);
    if (id) n.id = id;
    if (html) n.innerHTML = html;
    return n;
  };

  // Avatar: só URL https de host de avatar do Google, e nunca via
  // innerHTML com src interpolado (P0 escape: localStorage envenenado
  // quebrava o atributo). Logout limpa o salvo (P0: avatar de conta
  // antiga não fica depois de sair).
  const avatarValido = (src) => {
    try {
      const u = new URL(src);
      return u.protocol === 'https:' &&
        (/(^|\.)yt3\.ggpht\.com$/.test(u.hostname) ||
         /(^|\.)googleusercontent\.com$/.test(u.hostname) ||
         u.hostname === 'yt3.ggpht.com');
    } catch { return false; }
  };
  const avatarSalvo = () => {
    try {
      const src = localStorage.getItem('jaci-yt-avatar') || '';
      if (src && !avatarValido(src)) { localStorage.removeItem('jaci-yt-avatar'); return ''; }
      return src;
    } catch { return ''; }
  };
  const salvarAvatar = (src) => { try { if (avatarValido(src)) localStorage.setItem('jaci-yt-avatar', src); } catch {} };
  const limparAvatar = () => {
    try { localStorage.removeItem('jaci-yt-avatar'); } catch {}
    // Incondicional: logout recarrega a página e a flag some;
    // nativo é idempotente ao receber vazio de novo.
    if (window.__jaciApp && window.webkit &&
        window.webkit.messageHandlers.jaciAvatar) {
      window.__jaciAvatarEnviado = '';
      window.webkit.messageHandlers.jaciAvatar.postMessage('');
    }
    const atual = document.getElementById('jaci-avatar');
    if (atual && atual.tagName === 'IMG') {
      const span = el('span', 'jaci-avatar', icone.pessoa);
      atual.replaceWith(span);
    }
    const ent = document.querySelector('.jaci-entrar');
    if (ent) ent.style.display = '';
  };
  const logadoConhecido = () => {
    try {
      const v = window.ytcfg && (ytcfg.get ? ytcfg.get('LOGGED_IN')
        : (ytcfg.data_ && ytcfg.data_.LOGGED_IN));
      return typeof v === 'boolean' ? v : null;
    } catch { return null; }
  };

  let chromeMontado = false;
  function montarChrome() {
    if (!document.body || chromeMontado || document.getElementById('jaci-barra')) return;
    chromeMontado = true;

    if (OPCOES.seloDeTeste) {
      const selo = el('div', 'jaci-selo', 'Jaci OTA v20 ✓');
      document.body.appendChild(selo);
      requestAnimationFrame(() => selo.classList.add('jaci-visivel'));
      setTimeout(() => { selo.classList.remove('jaci-visivel'); setTimeout(() => selo.remove(), 400); }, 2500);
    }

    if (OPCOES.cabecalhoApp) {
      const cab = el('header', 'jaci-cabecalho', `
        <a id="jaci-logo" href="${ROTAS.inicio}" aria-label="YouTube">
          <span class="jaci-play"><svg viewBox="0 0 24 24"><path d="M7 4.8v14.4L19 12Z"/></svg></span>
          <span class="jaci-nome">YouTube</span>
        </a>
        <a class="jaci-icone-topo" href="${ROTAS.notificacoes}" aria-label="Notificações">${icone.sino}<span class="jaci-badge" id="jaci-badge-sino" hidden></span></a>
        <a class="jaci-entrar" href="${ROTAS.entrar}">Entrar</a>
        <button class="jaci-icone-topo" id="jaci-busca" type="button" aria-label="Pesquisar">${icone.busca}</button>`);
      document.body.appendChild(cab);
      cab.querySelector('#jaci-busca').addEventListener('click', () => {
        // reaproveita a busca nativa (sugestões/histórico da conta)
        const alvo = document.querySelector(
          'ytm-mobile-topbar-renderer button[aria-label*="esquis"], ytm-mobile-topbar-renderer button[aria-label*="earch"], .mobile-topbar-header .icon-button');
        if (alvo) { alvo.click(); return; }
        const q=prompt('Pesquisar no YouTube'); if(q) location.href='/results?search_query='+encodeURIComponent(q);
      });
    }

    if (OPCOES.linhaDeFeeds) {
      const feeds = [
        ['inicio', 'Início', ROTAS.inicio],
        ['inscricoes', 'Inscrições', ROTAS.inscricoes],
        ['musica', 'Música', ROTAS.musica],
        ['aovivo', 'Ao vivo', ROTAS.aoVivo],
        ['podcasts', 'Podcasts', ROTAS.podcasts],
        ['mais', 'Mais', ROTAS.mais],
      ];
      const nav = el('nav', 'jaci-feeds',
        feeds.map(([chave, rotulo, href]) => `<a data-jaci-feed="${chave}" href="${href}">${rotulo}</a>`).join(''));
      document.body.appendChild(nav);
    }

    if (OPCOES.barraFlutuante) {
      const barra = el('nav', 'jaci-barra', `
        <a class="jaci-aba" data-jaci-aba="inicio" href="${ROTAS.inicio}" aria-label="Início">${icone.casa}<span class="jaci-rotulo">Início</span></a>
        <a class="jaci-aba" data-jaci-aba="shorts" href="${ROTAS.shorts}" aria-label="Shorts">${icone.shorts}<span class="jaci-rotulo">Shorts</span></a>
        <button class="jaci-aba" id="jaci-criar" type="button" aria-label="Criar">${icone.mais}<span class="jaci-rotulo">Criar</span></button>
        <a class="jaci-aba" data-jaci-aba="voce" href="${ROTAS.voce}" aria-label="Você"><span id="jaci-avatar">${icone.pessoa}</span><span class="jaci-rotulo">Você</span></a>`);
      document.body.appendChild(barra);
      const srcSalvo = avatarSalvo();
      if (srcSalvo && logadoConhecido() === true) { // avatar só com login confirmado
        const img = el('img', 'jaci-avatar');
        img.className = 'jaci-avatar'; img.alt = '';
        img.addEventListener('error', limparAvatar, { once: true });
        img.src = srcSalvo; // propriedade, nunca interpolado em HTML
        barra.querySelector('#jaci-avatar').replaceWith(img);
      }

      const fundo = el('div', 'jaci-folha-fundo');
      const folha = el('div', 'jaci-folha', `
        <h2>Criar</h2>
        <a href="${ROTAS.enviarVideo}">${icone.enviar}<span>Enviar vídeo</span></a>
        <a href="${ROTAS.shorts}">${icone.shorts}<span>Assistir Shorts</span></a>
        <a href="${ROTAS.aoVivoStudio}">${icone.vivo}<span>Transmitir ao vivo</span></a>
        <p class="jaci-nota">Gravar Short/postagem pela câmera é função do app nativo; na web o envio vai pelo YouTube Studio.</p>`);
      folha.setAttribute('role','dialog'); folha.setAttribute('aria-modal','true'); folha.setAttribute('aria-label','Criar'); document.body.append(fundo, folha);
      const fechar = () => { folha.classList.remove('jaci-aberta'); fundo.classList.remove('jaci-aberta'); };
      document.addEventListener('keydown', (e) => { if (e.key === 'Escape') fechar(); });
      barra.querySelector('#jaci-criar').addEventListener('click', () => {
        folha.classList.add('jaci-aberta'); fundo.classList.add('jaci-aberta');
      });
      fundo.addEventListener('click', fechar);
      folha.addEventListener('click', (e) => { if (e.target.closest('a')) fechar(); });
    }
  }

  /* ================= Navegação com cara de app (sem recarregar) =================
     Os links do nosso chrome ficam fora do ytm-app, então o Safari recarregava
     a página inteira a cada toque. Aqui a troca usa o roteador do próprio
     YouTube: clica no link nativo escondido ou dispara o evento yt-navigate
     que os links dele disparam, com transição e barra de progresso por cima.
     Se o roteador não responder, cai pra navegação normal (nunca fica morto). */
  let trocando = false; // scroll: dono único é o script-player (B28)
  let navegacaoToken = 0; // P0: timer de toque velho não sequestra o novo

  function mostrarProgresso() {
    let barra = document.getElementById('jaci-progresso');
    if (!barra) { barra = el('div', 'jaci-progresso'); document.body.appendChild(barra); }
    barra.className = '';
    requestAnimationFrame(() => barra.classList.add('jaci-correndo'));
  }
  function concluirTroca(token) {
    if (token !== undefined && token !== navegacaoToken) return;
    document.documentElement.classList.remove('jaci-trocando', 'jaci-voltando');
    const barra = document.getElementById('jaci-progresso');
    if (barra) { barra.classList.remove('jaci-correndo'); barra.classList.add('jaci-pronto'); }
    trocando = false;
  }

  function navegarNativo(href) {
    const destino = new URL(href, location.origin);
    if (destino.origin !== location.origin) { location.href = href; return; }
    if (destino.pathname === location.pathname && destino.search === location.search) {
      window.scrollTo({ top: 0, behavior: 'smooth' }); return;
    }
    const meuToken = ++navegacaoToken;
    trocando = true;
    mostrarProgresso();
    document.documentElement.classList.add('jaci-trocando');
    sincronizarOtimista(destino.pathname);

    const caminho = destino.pathname + destino.search;
    let tentou = false;
    // 1) link nativo equivalente já na página (barra inferior/topo escondidos)
    const nativo = [...document.querySelectorAll('ytm-app a[href]')].find((a) => {
      try { const u = new URL(a.href); return u.pathname + u.search === caminho; } catch { return false; }
    });
    if (nativo) { nativo.click(); tentou = true; }
    // 2) evento do roteador do YouTube
    if (!tentou) {
      const app = document.querySelector('ytm-app, ytd-app') || document;
      const browse = { '/': 'FEwhat_to_watch', '/feed/subscriptions': 'FEsubscriptions',
        '/feed/trending': 'FEtrending', '/feed/you': 'FEyou' }[destino.pathname];
      const endpoint = { commandMetadata: { webCommandMetadata: { url: caminho, webPageType: 'WEB_PAGE_TYPE_BROWSE' } } };
      if (browse) endpoint.browseEndpoint = { browseId: browse };
      else if (destino.pathname.startsWith('/shorts')) endpoint.reelWatchEndpoint = { videoId: destino.pathname.split('/')[2] || '' };
      else if (destino.pathname === '/watch') endpoint.watchEndpoint = { videoId: destino.searchParams.get('v') || '' };
      app.dispatchEvent(new CustomEvent('yt-navigate', { bubbles: true, composed: true, detail: { endpoint } }));
      tentou = true;
    }
    // 3) se o roteador não andou, navegação normal — toque nunca
    // morre, mas só o toque VIGENTE pode cair pro fallback: toque
    // rápido A->B não pode ser sequestrado pelo timer do A.
    setTimeout(() => {
      if (meuToken === navegacaoToken &&
          location.pathname + location.search !== caminho) location.href = href;
    }, 1100);
    setTimeout(() => { if (trocando) concluirTroca(meuToken); }, 2600);
  }

  // aba/feed acendem na hora do toque, antes da página chegar (igual ao app)
  function sincronizarOtimista(pathname) {
    const rota = rotaDeCaminho(pathname);
    document.querySelectorAll('[data-jaci-aba]').forEach((a) =>
      a.classList.toggle('jaci-ativo', a.dataset.jaciAba === rota));
    document.querySelectorAll('[data-jaci-feed]').forEach((a) =>
      a.classList.toggle('jaci-ativo', a.dataset.jaciFeed === rota));
  }

  const prefetchados = new Set();
  let linksChrome = null;
  function ligarChrome() {
    if (linksChrome && linksChrome.length &&
        linksChrome.every((a) => a.isConnected && a.dataset.jaciLigado)) return;
    linksChrome = [...document.querySelectorAll('#jaci-barra a, #jaci-feeds a, #jaci-cabecalho a, #jaci-folha a')];
    linksChrome.forEach((a) => {
      if (a.dataset.jaciLigado) return;
      a.dataset.jaciLigado = '1';
      a.addEventListener('click', (e) => {
        const href = a.getAttribute('href');
        if (!href || href.startsWith('http')) return; // Studio abre normal
        e.preventDefault();
        navegarNativo(href);
      });
      // pré-carrega ao encostar o dedo, pra troca parecer instantânea
      a.addEventListener('pointerdown', () => {
        const href = a.getAttribute('href');
        if (!href || href.startsWith('http') || prefetchados.has(href)) return;
        prefetchados.add(href); // um prefetch por destino, sem pilha
        const pre = document.createElement('link');
        pre.rel = 'prefetch'; pre.href = href;
        document.head.appendChild(pre);
        setTimeout(() => { pre.remove(); prefetchados.delete(href); }, 4000);
      }, { passive: true });
    });
  }

  /* ================= Sincroniza com a conta/página ================= */
  let ultimaRotaSync = null;
  let ultimoSyncCompleto = 0;
  function sincronizar(forcar) {
    const rota = rotaAtual();
    document.documentElement.dataset.jaciRota = rota;
    const agora = Date.now();
    // Otimização: mutação do feed não revarre conta/badge/diálogo a
    // cada 120 ms; completo só em troca de rota, forçado ou a cada 4 s.
    const completo = forcar || rota !== ultimaRotaSync || agora - ultimoSyncCompleto > 4000;
    ultimaRotaSync = rota;
    if (!completo) return;
    ultimoSyncCompleto = agora;

    document.querySelectorAll('[data-jaci-aba]').forEach((a) => {
      a.classList.toggle('jaci-ativo', a.dataset.jaciAba === rota ||
        (a.dataset.jaciAba === 'inicio' && rota === 'inscricoes'));
    });
    document.querySelectorAll('[data-jaci-feed]').forEach((a) => {
      a.classList.toggle('jaci-ativo', a.dataset.jaciFeed === rota);
    });

    // Logout conhecido: avatar salvo some e Entrar volta (P0).
    const logado = logadoConhecido();
    if (logado === false) limparAvatar();

    // avatar real da conta, colhido do topo nativo (escondido) ou da página "Você"
    const imgConta = logado !== true ? null : document.querySelector(
      'ytm-pivot-bar-renderer img, ytm-mobile-topbar-renderer img, .topbar-menu-button-avatar-button img, ytm-account-header img, .account-header img');
    const src = imgConta && (imgConta.currentSrc || imgConta.src);
    if (src && avatarValido(src)) {
      salvarAvatar(src);
      if (window.__jaciApp && window.webkit &&
          window.webkit.messageHandlers.jaciAvatar &&
          window.__jaciAvatarEnviado !== src) {
        window.__jaciAvatarEnviado = src;
        window.webkit.messageHandlers.jaciAvatar.postMessage(src);
      }
      const atual = document.getElementById('jaci-avatar');
      if (atual && atual.tagName !== 'IMG') {
        const img = el('img', 'jaci-avatar'); img.className = 'jaci-avatar'; img.alt = '';
        img.addEventListener('error', limparAvatar, { once: true });
        img.src = src;
        atual.replaceWith(img);
      } else if (atual && atual.src !== src) atual.src = src;
    }
    const ent = document.querySelector('.jaci-entrar');
    if (ent) ent.style.display = logado === true ? 'none' : '';

    // badge de notificações real, quando a web expõe a contagem;
    // sem contagem, badge velho some em vez de mentir.
    const contagem = document.querySelector('.notification-count, ytm-notification-topbar-button-renderer .badge, [aria-label*="notifica"] .badge');
    const texto = contagem && contagem.textContent.trim();
    const badge = document.getElementById('jaci-badge-sino');
    if (badge) { badge.textContent = texto || ''; badge.hidden = !texto; }

    // diálogos de upsell que o CSS não alcança (dependem do texto)
    if (OPCOES.esconderUpsellPremium || OPCOES.esconderBannerApp) {
      document.querySelectorAll(
        'tp-yt-paper-dialog, ytm-dialog-renderer, .dialog-container, ' +
        'ytm-mealbar-promo-renderer, ytm-promo-renderer, ytm-rich-section-renderer'
      ).forEach((d) => {
        const t = d.textContent || '';
        const ehPrateleira = d.tagName === 'YTM-RICH-SECTION-RENDERER';
        if (/premium|abrir no app|open in app|obter o app|get the app/i.test(t) &&
            (!ehPrateleira || /ter acesso premium|experimente o premium|try premium|obtenha agora/i.test(t))) {
          d.style.setProperty('display', 'none', 'important');
        }
      });
    }
  }

  /* ================= Partida + SPA ================= */
  const aplicarCss = () => {
    if (document.getElementById('jaci-yt-css')) return;
    const style = el('style', 'jaci-yt-css'); style.textContent = css;
    (document.head || document.documentElement).appendChild(style);
  };

  let agendado = 0;
  const agendar = (forcar) => {
    if (agendado || document.hidden) return;
    agendado = setTimeout(() => {
      agendado = 0; aplicarCss(); montarChrome(); ligarChrome(); sincronizar(forcar);
    }, 120);
  };
  // Voltou pra página: sincroniza o que o hidden pausou.
  document.addEventListener('visibilitychange', () => { if (!document.hidden) agendar(true); });

  // Banner "Abrir no app" do Safari nasce da meta apple-itunes-app.
  // Observer leve (P0): só o <head>, só nós adicionados, e desliga
  // depois do load + 10 s — não varre o documento a cada mutação.
  const matarBanner = () => document.querySelectorAll('meta[name="apple-itunes-app"]').forEach((m) => m.remove());
  matarBanner();
  const obsBanner = new MutationObserver((mutacoes) => {
    for (const m of mutacoes) {
      for (const n of m.addedNodes) {
        if (n.nodeType === 1 && n.tagName === 'META' && n.name === 'apple-itunes-app') n.remove();
      }
    }
  });
  const vigiarHead = () => {
    if (document.head) obsBanner.observe(document.head, { childList: true });
  };
  vigiarHead();
  document.addEventListener('DOMContentLoaded', () => {
    vigiarHead(); matarBanner();
    setTimeout(() => obsBanner.disconnect(), 10000);
  }, { once: true });

  aplicarCss();
  document.documentElement.dataset.jaciRota = rotaAtual();
  if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', agendar, { once: true });
  else agendar();

  /* ===== App: vídeo abre em overlay nativo (Home fica atrás) =====
     Toque em /watch não navega a aba: manda pra casca, que abre o
     player por cima e minimiza deslizando, sem sair do vídeo nem
     perder a Home (pedido 02/01 07:25). Só no app e só com a
     ponte presente; no Safari o comportamento é o de sempre. */
  const ponte = (nome) => window.__jaciApp && window.webkit &&
    window.webkit.messageHandlers && window.webkit.messageHandlers[nome];
  if (window.__jaciApp) {
    document.addEventListener('click', (e) => {
      const a = e.target && e.target.closest ? e.target.closest('a[href]') : null;
      if (!a) return;
      // Clique sintético da própria casca (SPA mesmo site/relacionado):
      // ignorar, senão a ponte reabre o vídeo em loop.
      if (a.dataset && a.dataset.jaciSintetico) return;
      let u; try { u = new URL(a.href); } catch { return; }
      if (u.protocol !== 'https:') return;
      if (!/(^|\.)youtube\.com$/.test(u.hostname)) return;
      // Music/Você vão pra aba própria, nunca navegam a aba atual.
      if ((u.hostname === 'music.youtube.com' ||
           /^\/feed\/(you|library|history)(\/|$)/.test(u.pathname)) && ponte('jaciAba')) {
        e.preventDefault(); e.stopPropagation();
        ponte('jaciAba').postMessage(u.href);
      } else if (u.hostname === 'music.youtube.com') {
        return;
      } else if (/^\/watch(\/|$)/.test(u.pathname) && ponte('jaciVideo')) {
        e.preventDefault(); e.stopPropagation();
        ponte('jaciVideo').postMessage(u.href);
      } else if (/^\/shorts\/.+/.test(u.pathname) && ponte('jaciShorts')) {
        e.preventDefault(); e.stopPropagation();
        ponte('jaciShorts').postMessage(u.href);
      }
    }, true);
    // Deslizar o vídeo pra baixo (topo da página) segue o dedo:
    // a casca recebe dy contínuo (offset nativo), limiar minimiza,
    // soltar antes/cancelar volta animado. Horizontal (scrub) e
    // rolagem normal não disparam.
    let toqueId = null, toqueY = null, toqueX = null, arrastando = false, ultimoDy = 0;
    const dyClamp = (dy) => Math.max(0, Math.min(dy, window.innerHeight || dy));
    document.addEventListener('touchstart', (e) => {
      // Segundo dedo durante o arrasto cancela o gesto (fim
      // cancelado pra casca voltar animado), nunca sequestra o dy.
      if (toqueId !== null) {
        if (arrastando && ponte('jaciArrastar')) {
          ponte('jaciArrastar').postMessage(
            { dy: ultimoDy, fim: true, cancelado: true });
        }
        toqueId = null; toqueY = null; arrastando = false; ultimoDy = 0;
        return;
      }
      const t = e.changedTouches && e.changedTouches[0];
      if (!t) return;
      toqueId = t.identifier; toqueY = t.clientY; toqueX = t.clientX;
      arrastando = false; ultimoDy = 0;
    }, { passive: true });
    document.addEventListener('touchmove', (e) => {
      if (toqueId === null || rotaAtual() !== 'assistir' ||
          window.scrollY > cfgNum(CFG.gestoScrollTopo, 5)) return;
      const t = [...(e.changedTouches || [])]
        .find((x) => x.identifier === toqueId);
      if (!t) return;
      const dy = dyClamp(t.clientY - toqueY), dx = t.clientX - toqueX;
      // dy sempre atualizado/clampado: voltar o dedo antes de
      // soltar desfaz o limiar (fim usa o dy atual, não o pico).
      ultimoDy = dy;
      if ((arrastando || (dy > cfgNum(CFG.gestoDyMinimo, 8) &&
          dy > Math.abs(dx) * cfgNum(CFG.gestoRazaoVertical, 1.5))) &&
          ponte('jaciArrastar')) {
        arrastando = true;
        ponte('jaciArrastar').postMessage({ dy: dy, fim: false });
      }
    }, { passive: true });
    const fimArrasto = (e, cancelado) => {
      const t = [...(e.changedTouches || [])]
        .find((x) => x.identifier === toqueId);
      if (!t && toqueId !== null && !cancelado) return;
      // Fim com o dy atual do dedo que soltou (clampado).
      if (t && toqueY !== null) ultimoDy = dyClamp(t.clientY - toqueY);
      if (arrastando && ponte('jaciArrastar')) {
        ponte('jaciArrastar').postMessage(
          { dy: ultimoDy, fim: true, cancelado: !!cancelado });
      }
      toqueId = null; toqueY = null; arrastando = false; ultimoDy = 0;
    };
    document.addEventListener('touchend', (e) => fimArrasto(e, false), { passive: true });
    document.addEventListener('touchcancel', (e) => fimArrasto(e, true), { passive: true });
    // Casca liga/desliga o modo mini (CSS acima preenche o cartão).
    // Expandir restaura o scroll de onde estava, não o topo.
    let scrollAntesMini = 0, videoAntesMini = '';
    window.__jaciMini = (ligar) => {
      const videoAtual = location.pathname + location.search;
      if (ligar) {
        if (document.documentElement.dataset.jaciMini !== '1' ||
            videoAntesMini !== videoAtual) {
          // Scroll amarrado ao vídeo: relacionado trocado no mini
          // não herda o scroll do vídeo anterior ao expandir.
          scrollAntesMini = window.scrollY;
          videoAntesMini = videoAtual;
        }
        document.documentElement.dataset.jaciMini = '1';
        window.scrollTo(0, 0);
      } else {
        delete document.documentElement.dataset.jaciMini;
        if (scrollAntesMini > 0 && videoAntesMini === videoAtual) {
          window.scrollTo(0, scrollAntesMini);
        }
        scrollAntesMini = 0; videoAntesMini = '';
      }
    };
  }

  // navegação interna do YouTube (SPA) sem recarregar a página
  document.addEventListener('yt-navigate-finish', () => { concluirTroca(); agendar(true); });
  window.addEventListener('popstate', () => {
    document.documentElement.classList.add('jaci-voltando');
    const tokenVolta = ++navegacaoToken;
    setTimeout(() => concluirTroca(tokenVolta), 350);
    agendar(true);
  });
  const empurrar = history.pushState, substituir = history.replaceState;
  history.pushState = function (...args) { const r = empurrar.apply(this, args); agendar(); return r; };
  history.replaceState = function (...args) { const r = substituir.apply(this, args); agendar(); return r; };

  // Observer só nos filhos diretos do ytm-app (troca de tela SPA);
  // subtree inteiro era varredura a cada mutação do feed.
  const alvoObs = document.querySelector('ytm-app') || document.body || document.documentElement;
  new MutationObserver(() => agendar()).observe(alvoObs, { childList: true, subtree: false });
  if (!window.__jaciApp) setInterval(() => agendar(true), 4000); // no app, sem chrome JS pra vigiar (B53)
})();
