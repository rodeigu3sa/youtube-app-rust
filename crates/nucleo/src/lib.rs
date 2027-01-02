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

pub fn rota_de_caminho(caminho: &str) -> Rota {
    if caminho == "/" || caminho.is_empty() {
        Rota::Inicio
    } else if caminho.starts_with("/shorts") {
        Rota::Shorts
    } else if caminho.starts_with("/watch") {
        Rota::Assistir
    } else if caminho.starts_with("/results") {
        Rota::Busca
    } else if caminho == "/feed/you"
        || caminho.starts_with("/feed/library")
        || caminho.starts_with("/feed/history")
    {
        Rota::Voce
    } else if caminho.starts_with("/feed/subscriptions") {
        Rota::Inscricoes
    } else if caminho.starts_with("/feed/notifications") {
        Rota::Notificacoes
    } else if caminho.starts_with("/podcasts") {
        Rota::Podcasts
    } else if caminho.starts_with("/@")
        || caminho.starts_with("/channel/")
        || caminho.starts_with("/c/")
        || caminho.starts_with("/user/")
    {
        Rota::Canal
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

pub fn deve_bloquear(host: &str) -> bool {
    let host = host.trim().trim_end_matches('.').to_ascii_lowercase();
    DOMINIOS_BLOQUEADOS
        .iter()
        .any(|d| host == *d || host.ends_with(&format!(".{d}")))
}

/// URL inicial do app.
pub const URL_INICIAL: &str = "https://m.youtube.com/";

/// User-agent de Safari mobile: o YouTube serve a versão móvel completa
/// e o login Google aceita (webview genérica é recusada no login).
pub const USER_AGENT: &str = "Mozilla/5.0 (iPhone; CPU iPhone OS 26_1 like Mac OS X) \
AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.1 Mobile/15E148 Safari/604.1";

/* ================= Fronteira C (casca Swift) ================= */

static SCRIPT_C: &[u8] = include_bytes!("../script-layout.js");
static URL_C: &[u8] = b"https://m.youtube.com/\0";
static UA_C: &[u8] = b"Mozilla/5.0 (iPhone; CPU iPhone OS 26_1 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.1 Mobile/15E148 Safari/604.1\0";

/// Código da rota para um caminho (0=início … 9=outra).
///
/// # Safety
/// SAFETY: `caminho` deve ser nulo ou apontar para string C válida terminada em NUL.
#[no_mangle]
pub unsafe extern "C" fn jaci_rota(caminho: *const c_char) -> i32 {
    if caminho.is_null() {
        return Rota::Outra.codigo();
    }
    // SAFETY: chamador garante string C válida (contrato acima); leitura só.
    let texto = unsafe { CStr::from_ptr(caminho) };
    let texto = texto.to_string_lossy();
    rota_de_caminho(&texto).codigo()
}

/// 1 se o host deve ser bloqueado, 0 caso contrário.
///
/// # Safety
/// SAFETY: `host` deve ser nulo ou apontar para string C válida terminada em NUL.
#[no_mangle]
pub unsafe extern "C" fn jaci_deve_bloquear(host: *const c_char) -> i32 {
    if host.is_null() {
        return 0;
    }
    // SAFETY: chamador garante string C válida (contrato acima); leitura só.
    let texto = unsafe { CStr::from_ptr(host) };
    let texto = texto.to_string_lossy();
    i32::from(deve_bloquear(&texto))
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
    let mut bytes = bloqueio::regras_webkit_json()
        .into_bytes()
        .into_boxed_slice();
    if !tamanho.is_null() {
        // SAFETY: chamador garante ponteiro gravável ou nulo (checada acima).
        unsafe { *tamanho = bytes.len() };
    }
    let ponteiro = bytes.as_mut_ptr();
    std::mem::forget(bytes);
    ponteiro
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
    let texto = if resposta.is_null() {
        String::new()
    } else {
        // SAFETY: chamador garante string C válida (contrato acima).
        unsafe { CStr::from_ptr(resposta) }
            .to_string_lossy()
            .into_owned()
    };
    let mut bytes = download::opcoes_json(&texto)
        .into_bytes()
        .into_boxed_slice();
    if !tamanho.is_null() {
        // SAFETY: chamador garante ponteiro gravável ou nulo (checada acima).
        unsafe { *tamanho = bytes.len() };
    }
    let ponteiro = bytes.as_mut_ptr();
    std::mem::forget(bytes);
    ponteiro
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
    c"https://raw.githubusercontent.com/rodeigu3sa/youtube-app-rust/main/ota/".as_ptr()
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
    // SAFETY: chamador garante strings C válidas (contrato acima).
    let url = unsafe { CStr::from_ptr(url) }.to_string_lossy();
    let origem = if origem.is_null() {
        std::borrow::Cow::Borrowed("https://m.youtube.com/")
    } else {
        // SAFETY: idem.
        unsafe { CStr::from_ptr(origem) }.to_string_lossy()
    };
    i32::from(bloqueio::deve_bloquear_url(&url, &origem))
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
    let texto = if filtros.is_null() {
        String::new()
    } else {
        // SAFETY: chamador garante string C válida (contrato acima).
        unsafe { CStr::from_ptr(filtros) }
            .to_string_lossy()
            .into_owned()
    };
    let mut bytes = bloqueio::regras_webkit_de(&texto)
        .into_bytes()
        .into_boxed_slice();
    if !tamanho.is_null() {
        // SAFETY: chamador garante ponteiro gravável ou nulo (checada acima).
        unsafe { *tamanho = bytes.len() };
    }
    let ponteiro = bytes.as_mut_ptr();
    std::mem::forget(bytes);
    ponteiro
}

/// URL inicial, string C estática.
#[no_mangle]
pub extern "C" fn jaci_url_inicial() -> *const c_char {
    URL_C.as_ptr().cast()
}

/// User-agent, string C estática.
#[no_mangle]
pub extern "C" fn jaci_user_agent() -> *const c_char {
    UA_C.as_ptr().cast()
}

/// Token de vidro por código: 0 raio ilha, 1 altura, 2 transparência,
/// 3 opacidade borda, 4 raio sombra, 5 sombra Y.
#[no_mangle]
pub extern "C" fn jaci_vidro(codigo: i32) -> f64 {
    match codigo {
        0 => vidro::RAIO_ILHA,
        1 => vidro::ALTURA_ILHA,
        2 => vidro::TRANSPARENCIA,
        3 => vidro::BORDA_OPACIDADE,
        4 => vidro::SOMBRA_RAIO,
        5 => vidro::SOMBRA_Y,
        _ => 0.0,
    }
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
    }
}
