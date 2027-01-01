//! Bloqueio em 2 camadas (arquitetura do estudo do AdBlockTube):
//! 1. motor **adblock-rust da Brave** (open-source, MPL-2.0) casando a
//!    nossa lista `filtros.txt` + regras WebKit geradas pro iOS;
//! 2. script de player próprio (`script-player.js`) pro anúncio dentro
//!    do vídeo, que vem do mesmo servidor do vídeo.
//!    Listas e scripts são nossos; nada de código/asset do AdBlockTube.

use adblock::request::Request;
use adblock::Engine;
use std::sync::OnceLock;

pub const FILTROS: &str = include_str!("../filtros.txt");
pub const SCRIPT_PLAYER: &str = include_str!("../script-player.js");

fn motor() -> &'static Engine {
    static MOTOR: OnceLock<Engine> = OnceLock::new();
    MOTOR.get_or_init(|| Engine::new_with_list_text(FILTROS))
}

/// A URL deve ser bloqueada antes de carregar?
pub fn deve_bloquear_url(url: &str, origem: &str) -> bool {
    match Request::new(url, origem, "other", "GET") {
        Ok(requisicao) => motor().check_network_request(&requisicao).should_block(),
        Err(_) => false,
    }
}

/// Regras no formato content blocker do WebKit (JSON), geradas da
/// mesma lista — a casca compila com `WKContentRuleListStore`.
pub fn regras_webkit_json() -> String {
    regras_webkit_de(FILTROS)
}

/// Regras WebKit a partir de uma lista (embutida ou baixada via OTA).
pub fn regras_webkit_de(filtros: &str) -> String {
    let mut regras: Vec<serde_json::Value> = Vec::new();
    for linha in filtros.lines() {
        let linha = linha.trim();
        if let Some(dominio) = linha.strip_prefix("||").and_then(|r| r.strip_suffix('^')) {
            if !dominio.contains('/') {
                regras.push(serde_json::json!({
                    "trigger": {
                        "url-filter": format!(r"^https?://([^/]+\.)?{}", dominio.replace('.', r"\.")),
                        "load-type": ["third-party"]
                    },
                    "action": {"type": "block"}
                }));
            }
        } else if let Some((site, seletor)) = linha.split_once("##") {
            regras.push(serde_json::json!({
                "trigger": {"url-filter": ".*", "if-domain": [format!("*{site}")]},
                "action": {"type": "css-display-none", "selector": seletor}
            }));
        }
    }
    serde_json::to_string(&regras).unwrap_or_else(|_| "[]".to_string())
}

#[cfg(test)]
mod testes {
    use super::*;

    #[test]
    fn motor_bloqueia_anuncio_e_libera_video() {
        assert!(deve_bloquear_url(
            "https://googleads.g.doubleclick.net/pagead/id",
            "https://m.youtube.com/"
        ));
        assert!(deve_bloquear_url(
            "https://www.youtube.com/api/stats/ads?x=1",
            "https://m.youtube.com/"
        ));
        assert!(!deve_bloquear_url(
            "https://rr1---sn.googlevideo.com/videoplayback?id=abc",
            "https://m.youtube.com/"
        ));
        assert!(!deve_bloquear_url(
            "https://m.youtube.com/shorts/abc",
            "https://m.youtube.com/"
        ));
    }

    #[test]
    fn regras_webkit_sao_json_com_bloqueio_e_cosmetico() {
        let json = regras_webkit_json();
        assert!(json.starts_with('[') && json.ends_with(']'));
        assert!(json.contains("\"type\":\"block\""));
        assert!(json.contains("css-display-none"));
        assert!(!json.to_lowercase().contains("shorts"));
    }
}
