//! Núcleo Rust do app YouTube do Anderson.
//!
//! Regra mora aqui (rota, bloqueio, script de layout); a casca Swift só
//! desenha, recebe toque e hospeda o WKWebView. Fronteira única tipada:
//! funções `extern "C"` com prefixo `jaci_`, declaradas em
//! `app/YouTubeDoAnderson/Nucleo.h`.

use std::ffi::{c_char, CStr};

pub mod bloqueio;
pub mod download;
pub mod ota;
pub mod vidro;

/// Script de layout que replica o app iOS (o mesmo do Userscripts v3.1).
pub const SCRIPT_LAYOUT: &str = include_str!("../script-layout.js");

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Rota {
    Inicio,
    Shorts,
    Assistir,
    Busca,
    Voce,
    Inscricoes,
    Notificacoes,
    Podcasts,
    Canal,
    Music,
    Outra,
}

impl Rota {
    pub fn codigo(self) -> i32 {
        match self {
            Rota::Inicio => 0,
            Rota::Shorts => 1,
            Rota::Assistir => 2,
            Rota::Busca => 3,
            Rota::Voce => 4,
            Rota::Inscricoes => 5,
            Rota::Notificacoes => 6,
            Rota::Podcasts => 7,
            Rota::Canal => 8,
            Rota::Music => 9,
            Rota::Outra => 10,
        }
    }
}

/// Classifica o caminho da URL na rota do app.
/// URL do YouTube Music, aberto dentro do app (pedido do Anderson).
pub const URL_MUSIC: &str = "https://music.youtube.com/";

/// Segmento exato: `/watch` ou `/watch/...`, nunca `/watchfoo` (B32).
fn segmento(caminho: &str, base: &str) -> bool {
    caminho == base || caminho.starts_with(&format!("{base}/"))
}

/// Canal exige nome depois do prefixo: `/@`, `/channel/` pelados e
/// `/channelfoo` não são canal (segmento exato — P0 rota).
fn canal_com_nome(caminho: &str) -> bool {
    let resto = caminho
        .strip_prefix("/@")
        .or_else(|| caminho.strip_prefix("/channel/"))
        .or_else(|| caminho.strip_prefix("/c/"))
        .or_else(|| caminho.strip_prefix("/user/"));
    resto.is_some_and(|r| !r.is_empty() && !r.starts_with('/'))
}

pub fn rota_de_caminho(caminho: &str) -> Rota {
    if caminho == "/" || caminho.is_empty() {
        Rota::Inicio
    } else if segmento(caminho, "/shorts") {
        Rota::Shorts
    } else if segmento(caminho, "/watch") {
        Rota::Assistir
    } else if segmento(caminho, "/results") {
        Rota::Busca
    } else if segmento(caminho, "/feed/you")
        || segmento(caminho, "/feed/library")
        || segmento(caminho, "/feed/history")
    {
        Rota::Voce
    } else if segmento(caminho, "/feed/subscriptions") {
        Rota::Inscricoes
    } else if segmento(caminho, "/feed/notifications") {
        Rota::Notificacoes
    } else if segmento(caminho, "/podcasts") {
        Rota::Podcasts
    } else if canal_com_nome(caminho) {
        Rota::Canal
    } else {
        Rota::Outra
    }
}

/// Rota com host: `/watch` no Music é Music, não vídeo (B32).
/// É esta a regra que a casca usa (B60) — Swift não reimplementa.
pub fn rota_de_url(host: &str, caminho: &str) -> Rota {
    let host = host.trim().trim_end_matches('.').to_ascii_lowercase();
    if host == "music.youtube.com" {
        Rota::Music
    } else if host == "youtube.com" || host.ends_with(".youtube.com") {
        rota_de_caminho(caminho)
    } else {
        Rota::Outra
    }
}

/// Domínios de anúncio/rastreio bloqueados antes de carregar.
/// Anúncio dentro do vídeo vem do mesmo servidor do vídeo: quem trata
/// é o script de player (layout), não esta lista.
const DOMINIOS_BLOQUEADOS: &[&str] = &[
    "doubleclick.net",
    "googlesyndication.com",
    "googleadservices.com",
    "googletagmanager.com",
    "google-analytics.com",
    "adservice.google.com",
    "pagead2.googlesyndication.com",
    "static.doubleclick.net",
];

/// Aba viva do app (cache de estado): cada aba tem seu WKWebView
/// mantido vivo; vídeo abre em overlay separado (player), então a
/// Home nunca perde scroll/estado ao assistir (pedido 02/01 07:25).
/// 0 início, 1 shorts, 2 music, 3 você, 4 overlay/outra.
pub fn aba_de_url(host: &str, caminho: &str) -> i32 {
    match rota_de_url(host, caminho) {
        Rota::Shorts => 1,
        Rota::Music => 2,
        Rota::Voce => 3,
        Rota::Assistir => 4,
        _ => 0,
    }
}

/// Linha de chips só na Home (Anderson 07:25 + Hyper): aba início
/// E rota início — nunca em Shorts/Music/Você, inscrições, busca,
/// canal ou vídeo.
pub fn mostrar_chips(aba: i32, rota: i32) -> bool {
    aba == 0 && rota == 0
}

/// Ilha recolhe ao rolar pra baixo e volta ao rolar pra cima, como
/// o app oficial. Regra pura/testável: `delta` é o deslocamento
/// acumulado desde a última troca; perto do topo sempre expandida.
pub fn ilha_recolhe(deslocamento: f64, delta_acumulado: f64, recolhida_atual: bool) -> bool {
    if !deslocamento.is_finite() || !delta_acumulado.is_finite() || deslocamento < 40.0 {
        return false;
    }
    if delta_acumulado > 60.0 {
        true
    } else if delta_acumulado < -30.0 {
        false
    } else {
        recolhida_atual
    }
}

pub fn deve_bloquear(host: &str) -> bool {
    let host = host.trim().trim_end_matches('.').to_ascii_lowercase();
    DOMINIOS_BLOQUEADOS
        .iter()
        .any(|d| host == *d || host.ends_with(&format!(".{d}")))
}

/// URL inicial do app (fonte única; a string C deriva dela — B61).
pub static URL_INICIAL_C: &[u8] = b"https://m.youtube.com/\0";
pub const URL_INICIAL: &str = "https://m.youtube.com/";

/// User-agent de Safari mobile: o YouTube serve a versão móvel completa
/// e o UA de Safari reduz a chance de `disallowed_useragent` no login,
/// mas não garante — a política do Google é por capacidade da webview,
/// não pelo UA; bloqueio continua possível (B7, fontes 02/01/2027).
pub static USER_AGENT_C: &[u8] = b"Mozilla/5.0 (iPhone; CPU iPhone OS 26_1 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.1 Mobile/15E148 Safari/604.1\0";
pub const USER_AGENT: &str = "Mozilla/5.0 (iPhone; CPU iPhone OS 26_1 like Mac OS X) \
AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.1 Mobile/15E148 Safari/604.1";

/* ================= Fronteira C (casca Swift) ================= */

static SCRIPT_C: &[u8] = include_bytes!("../script-layout.js");

/// Texto C de entrada como String (nulo vira vazio).
///
/// # Safety
/// SAFETY: `ponteiro` nulo ou string C válida terminada em NUL.
unsafe fn texto_c(ponteiro: *const c_char) -> String {
    if ponteiro.is_null() {
        return String::new();
    }
    // SAFETY: contrato acima; leitura só, cópia imediata.
    let bytes = unsafe { CStr::from_ptr(ponteiro) }.to_bytes();
    // Teto de entrada da fronteira: resposta/filtro/manifesto acima
    // de 16 MiB é recusado (vazio), nunca copiado sem limite.
    const MAX_TEXTO_C: usize = 16 * 1024 * 1024;
    if bytes.len() > MAX_TEXTO_C {
        return String::new();
    }
    String::from_utf8_lossy(bytes).into_owned()
}

/// Entrega String pra casca (copia e libera com `jaci_liberar_texto`).
/// Panic na geração vira texto vazio, nunca atravessa a FFI (B62).
fn entregar_texto(gerar: impl FnOnce() -> String, tamanho: *mut usize) -> *mut u8 {
    let texto = std::panic::catch_unwind(std::panic::AssertUnwindSafe(gerar)).unwrap_or_default();
    let mut bytes = texto.into_bytes().into_boxed_slice();
    if !tamanho.is_null() {
        // SAFETY: chamador garante ponteiro gravável ou nulo.
        unsafe { *tamanho = bytes.len() };
    }
    let ponteiro = bytes.as_mut_ptr();
    std::mem::forget(bytes);
    ponteiro
}

/// Código da rota para um caminho (0=início … 9=music, 10=outra).
///
/// # Safety
/// SAFETY: `caminho` deve ser nulo ou apontar para string C válida terminada em NUL.
#[no_mangle]
pub unsafe extern "C" fn jaci_rota(caminho: *const c_char) -> i32 {
    // SAFETY: contrato acima.
    let texto = unsafe { texto_c(caminho) };
    std::panic::catch_unwind(|| rota_de_caminho(&texto).codigo())
        .unwrap_or_else(|_| Rota::Outra.codigo())
}

/// Código da rota para host+caminho — a casca usa esta (B60).
///
/// # Safety
/// SAFETY: ponteiros nulos ou strings C válidas terminadas em NUL.
#[no_mangle]
pub unsafe extern "C" fn jaci_rota_url(host: *const c_char, caminho: *const c_char) -> i32 {
    // SAFETY: contrato acima.
    let (host, caminho) = unsafe { (texto_c(host), texto_c(caminho)) };
    std::panic::catch_unwind(|| rota_de_url(&host, &caminho).codigo())
        .unwrap_or_else(|_| Rota::Outra.codigo())
}

/// 1 se o host deve ser bloqueado, 0 caso contrário.
///
/// # Safety
/// SAFETY: `host` deve ser nulo ou apontar para string C válida terminada em NUL.
#[no_mangle]
pub unsafe extern "C" fn jaci_deve_bloquear(host: *const c_char) -> i32 {
    // SAFETY: contrato acima.
    let texto = unsafe { texto_c(host) };
    std::panic::catch_unwind(|| i32::from(deve_bloquear(&texto))).unwrap_or(0)
}

/// Script de layout (bytes UTF-8, sem NUL final) e seu tamanho.
/// A casca copia os bytes; o ponteiro é estático e nunca é liberado.
///
/// # Safety
/// SAFETY: `tamanho` deve ser nulo ou apontar para `usize` gravável.
#[no_mangle]
pub unsafe extern "C" fn jaci_script_layout(tamanho: *mut usize) -> *const u8 {
    if !tamanho.is_null() {
        // SAFETY: chamador garante ponteiro gravável ou nulo (checada acima).
        unsafe { *tamanho = SCRIPT_C.len() };
    }
    SCRIPT_C.as_ptr()
}

static PLAYER_C: &[u8] = include_bytes!("../script-player.js");

/// Script de player (bytes UTF-8). Ponteiro estático, não liberar.
///
/// # Safety
/// SAFETY: `tamanho` deve ser nulo ou apontar para `usize` gravável.
#[no_mangle]
pub unsafe extern "C" fn jaci_script_player(tamanho: *mut usize) -> *const u8 {
    if !tamanho.is_null() {
        // SAFETY: chamador garante ponteiro gravável ou nulo (checada acima).
        unsafe { *tamanho = PLAYER_C.len() };
    }
    PLAYER_C.as_ptr()
}

/// Regras content blocker WebKit em JSON. A casca copia e chama
/// `jaci_liberar_texto` depois.
///
/// # Safety
/// SAFETY: `tamanho` deve ser nulo ou apontar para `usize` gravável.
#[no_mangle]
pub unsafe extern "C" fn jaci_regras_webkit(tamanho: *mut usize) -> *mut u8 {
    entregar_texto(bloqueio::regras_webkit_json, tamanho)
}

/// Libera texto devolvido por `jaci_regras_webkit`.
///
/// # Safety
/// SAFETY: `ponteiro`/`tamanho` devem vir de `jaci_regras_webkit`, uma única vez.
#[no_mangle]
pub unsafe extern "C" fn jaci_liberar_texto(ponteiro: *mut u8, tamanho: usize) {
    if ponteiro.is_null() {
        return;
    }
    // SAFETY: contrato acima — vetor criado em jaci_regras_webkit, dono único.
    drop(unsafe { Box::from_raw(std::ptr::slice_from_raw_parts_mut(ponteiro, tamanho)) });
}

/// Opções de download (JSON) da resposta do player. Liberar com
/// `jaci_liberar_texto`.
///
/// # Safety
/// SAFETY: `resposta` deve ser string C válida; `tamanho` nulo ou gravável.
#[no_mangle]
pub unsafe extern "C" fn jaci_download_opcoes(
    resposta: *const c_char,
    tamanho: *mut usize,
) -> *mut u8 {
    // SAFETY: contrato acima.
    let texto = unsafe { texto_c(resposta) };
    entregar_texto(move || download::opcoes_json(&texto), tamanho)
}

/// Nome de arquivo seguro do título (regra Rust nos dois caminhos — B17).
/// Liberar com `jaci_liberar_texto`.
///
/// # Safety
/// SAFETY: `titulo` string C válida ou nulo; `tamanho` nulo ou gravável.
#[no_mangle]
pub unsafe extern "C" fn jaci_nome_arquivo(
    titulo: *const c_char,
    so_audio: i32,
    tamanho: *mut usize,
) -> *mut u8 {
    // SAFETY: contrato acima.
    let titulo = unsafe { texto_c(titulo) };
    entregar_texto(
        move || download::nome_arquivo(&titulo, so_audio != 0),
        tamanho,
    )
}

/// Motivo honesto de não haver download (B18). Liberar com
/// `jaci_liberar_texto`.
///
/// # Safety
/// SAFETY: `resposta` string C válida ou nulo; `tamanho` nulo ou gravável.
#[no_mangle]
pub unsafe extern "C" fn jaci_motivo_sem_opcoes(
    resposta: *const c_char,
    tamanho: *mut usize,
) -> *mut u8 {
    // SAFETY: contrato acima.
    let texto = unsafe { texto_c(resposta) };
    entregar_texto(
        move || download::motivo_sem_opcoes(&texto).to_string(),
        tamanho,
    )
}

/// Filtros OTA alimentam também o motor adblock (B41).
/// Devolve 1 se o motor trocou (parse real validou a lista), 0 se
/// manteve o anterior — a casca só usa as regras WebKit da lista nova
/// quando isto é 1. (Assinatura i32; header/Swift o pai ajusta.)
///
/// # Safety
/// SAFETY: `filtros` string C válida ou nulo.
#[no_mangle]
pub unsafe extern "C" fn jaci_definir_filtros(filtros: *const c_char) -> i32 {
    // SAFETY: contrato acima.
    let texto = unsafe { texto_c(filtros) };
    std::panic::catch_unwind(move || i32::from(bloqueio::definir_filtros(&texto))).unwrap_or(0)
}

/// 1 se o manifesto OTA baixado tem assinatura válida.
///
/// # Safety
/// SAFETY: ponteiros devem ser strings C válidas ou nulos.
#[no_mangle]
pub unsafe extern "C" fn jaci_ota_valido(
    manifesto: *const c_char,
    assinatura_hex: *const c_char,
) -> i32 {
    if manifesto.is_null() || assinatura_hex.is_null() {
        return 0;
    }
    // SAFETY: chamador garante strings C válidas (contrato acima).
    let manifesto = unsafe { CStr::from_ptr(manifesto) }.to_bytes();
    // SAFETY: idem.
    let assinatura = unsafe { CStr::from_ptr(assinatura_hex) }.to_string_lossy();
    std::panic::catch_unwind(|| ota::manifesto_baixado_valido(manifesto, &assinatura))
        .map_or(0, i32::from)
}

/// URL base do pacote OTA, string C estática.
#[no_mangle]
pub extern "C" fn jaci_url_ota() -> *const c_char {
    ota::URL_OTA_C.as_ptr().cast()
}

/// 1 se a URL deve ser bloqueada pelo motor adblock-rust.
///
/// # Safety
/// SAFETY: ponteiros devem ser strings C válidas ou nulos.
#[no_mangle]
pub unsafe extern "C" fn jaci_deve_bloquear_url(url: *const c_char, origem: *const c_char) -> i32 {
    if url.is_null() {
        return 0;
    }
    // SAFETY: contrato acima.
    let url = unsafe { texto_c(url) };
    // SAFETY: idem.
    let origem = unsafe { texto_c(origem) };
    let origem = if origem.is_empty() {
        "https://m.youtube.com/".to_string()
    } else {
        origem
    };
    std::panic::catch_unwind(|| i32::from(bloqueio::deve_bloquear_url(&url, &origem))).unwrap_or(0)
}

/// Regras WebKit a partir de lista de filtros (OTA). Liberar com
/// `jaci_liberar_texto`.
///
/// # Safety
/// SAFETY: `filtros` string C válida; `tamanho` nulo ou gravável.
#[no_mangle]
pub unsafe extern "C" fn jaci_regras_webkit_de(
    filtros: *const c_char,
    tamanho: *mut usize,
) -> *mut u8 {
    // SAFETY: contrato acima.
    let texto = unsafe { texto_c(filtros) };
    entregar_texto(move || bloqueio::regras_webkit_de(&texto), tamanho)
}

/// URL inicial, string C estática.
#[no_mangle]
pub extern "C" fn jaci_url_inicial() -> *const c_char {
    URL_INICIAL_C.as_ptr().cast()
}

/// User-agent, string C estática.
#[no_mangle]
pub extern "C" fn jaci_user_agent() -> *const c_char {
    USER_AGENT_C.as_ptr().cast()
}

/// Token de vidro por código: 0 raio ilha, 1 altura, 2 transparência,
/// 3 opacidade borda, 4 raio sombra, 5 sombra Y, 6 escala recolhida.
#[no_mangle]
pub extern "C" fn jaci_vidro(codigo: i32) -> f64 {
    // Saneado no núcleo: nunca NaN/infinito pra casca (P0 vidro).
    vidro::token(codigo).unwrap_or(0.0)
}

/// Aba viva de uma URL (0 início, 1 shorts, 2 music, 3 você, 4 player).
///
/// # Safety
/// SAFETY: ponteiros nulos ou strings C válidas terminadas em NUL.
#[no_mangle]
pub unsafe extern "C" fn jaci_aba_url(host: *const c_char, caminho: *const c_char) -> i32 {
    // SAFETY: contrato acima.
    let (host, caminho) = unsafe { (texto_c(host), texto_c(caminho)) };
    std::panic::catch_unwind(|| aba_de_url(&host, &caminho)).unwrap_or(0)
}

/// 1 se a linha de chips aparece (só Home), 0 caso contrário.
#[no_mangle]
pub extern "C" fn jaci_mostrar_chips(aba: i32, rota: i32) -> i32 {
    i32::from(mostrar_chips(aba, rota))
}

/// 1 se a ilha deve estar recolhida dada a rolagem (regra Rust).
#[no_mangle]
pub extern "C" fn jaci_ilha_recolhe(
    deslocamento: f64,
    delta_acumulado: f64,
    recolhida_atual: i32,
) -> i32 {
    i32::from(ilha_recolhe(
        deslocamento,
        delta_acumulado,
        recolhida_atual != 0,
    ))
}

#[cfg(test)]
mod testes {
    use super::*;

    #[test]
    fn rotas_principais() {
        assert_eq!(rota_de_caminho("/"), Rota::Inicio);
        assert_eq!(rota_de_caminho("/shorts/abc"), Rota::Shorts);
        assert_eq!(rota_de_caminho("/watch"), Rota::Assistir);
        assert_eq!(rota_de_caminho("/feed/you"), Rota::Voce);
        assert_eq!(rota_de_caminho("/feed/subscriptions"), Rota::Inscricoes);
        assert_eq!(rota_de_caminho("/@rodrigu3sa"), Rota::Canal);
        assert_eq!(rota_de_caminho("/qualquer"), Rota::Outra);
        assert_eq!(Rota::Music.codigo(), 9);
        assert!(URL_MUSIC.contains("music.youtube.com"));
    }

    #[test]
    fn rota_segmento_exato_e_host() {
        assert_eq!(rota_de_caminho("/watchfoo"), Rota::Outra);
        assert_eq!(rota_de_caminho("/shorts"), Rota::Shorts);
        assert_eq!(rota_de_url("music.youtube.com", "/watch"), Rota::Music);
        assert_eq!(rota_de_url("m.youtube.com", "/watch"), Rota::Assistir);
        assert_eq!(rota_de_url("exemplo.com", "/watch"), Rota::Outra);
        assert_eq!(rota_de_url("", "/watch"), Rota::Outra); // host vazio não é YouTube
        assert_eq!(rota_de_caminho("/feed/you/"), Rota::Voce);
        assert_eq!(rota_de_caminho("/feed/youfoo"), Rota::Outra);
        assert_eq!(rota_de_caminho("/feed/subscriptionsfoo"), Rota::Outra);
        assert_eq!(rota_de_caminho("/podcastsfoo"), Rota::Outra);
        assert_eq!(rota_de_caminho("/channel/"), Rota::Outra);
        assert_eq!(rota_de_caminho("/channel/UC123"), Rota::Canal);
        assert_eq!(rota_de_caminho("/@"), Rota::Outra);
        assert!(jaci_vidro(0).is_finite() && jaci_vidro(99) == 0.0);
        // Constantes C e &str são a mesma fonte (B61).
        assert_eq!(
            &URL_INICIAL_C[..URL_INICIAL_C.len() - 1],
            URL_INICIAL.as_bytes()
        );
        assert_eq!(
            &USER_AGENT_C[..USER_AGENT_C.len() - 1],
            USER_AGENT.as_bytes()
        );
        assert_eq!(
            &ota::URL_OTA_C[..ota::URL_OTA_C.len() - 1],
            ota::URL_OTA.as_bytes()
        );
    }

    #[test]
    fn abas_vivas_chips_e_ilha() {
        assert_eq!(aba_de_url("m.youtube.com", "/"), 0);
        assert_eq!(aba_de_url("m.youtube.com", "/shorts/abc"), 1);
        assert_eq!(aba_de_url("music.youtube.com", "/watch"), 2);
        assert_eq!(aba_de_url("m.youtube.com", "/feed/you"), 3);
        assert_eq!(aba_de_url("m.youtube.com", "/watch"), 4);
        assert_eq!(aba_de_url("m.youtube.com", "/results"), 0);
        // Chips só Home: feed da aba início sim, outras abas nunca.
        assert!(mostrar_chips(0, 0));
        assert!(!mostrar_chips(0, 5) && !mostrar_chips(0, 7));
        assert!(!mostrar_chips(1, 0) && !mostrar_chips(2, 0) && !mostrar_chips(3, 0));
        assert!(!mostrar_chips(0, 3) && !mostrar_chips(0, 2) && !mostrar_chips(0, 8));
        // Ilha: topo expande, descer recolhe, subir expande, meio mantém.
        assert!(!ilha_recolhe(10.0, 500.0, true));
        assert!(ilha_recolhe(300.0, 61.0, false));
        assert!(!ilha_recolhe(300.0, -31.0, true));
        assert!(ilha_recolhe(300.0, 10.0, true));
        assert!(!ilha_recolhe(f64::NAN, 100.0, true));
    }

    #[test]
    fn bloqueio_por_dominio_e_subdominio() {
        assert!(deve_bloquear("doubleclick.net"));
        assert!(deve_bloquear("googleads.g.doubleclick.net"));
        assert!(deve_bloquear("PAGEAD2.GOOGLESYNDICATION.COM"));
        assert!(!deve_bloquear("m.youtube.com"));
        assert!(!deve_bloquear("falso-doubleclick.net.evil.com"));
    }

    #[test]
    fn script_embutido_eh_o_layout() {
        assert!(SCRIPT_LAYOUT.contains("YouTube App iOS"));
        assert!(SCRIPT_LAYOUT.len() > 10_000);
        // Coerência de versão: selo/diag dos scripts embutidos são
        // a mesma versão do OTA v17 (versaoEmbutida na casca).
        assert!(SCRIPT_LAYOUT.contains("Jaci OTA v17"));
        assert!(bloqueio::SCRIPT_PLAYER.contains("script: 17"));
    }
}
