//! Bloqueio em 2 camadas (arquitetura do estudo do AdBlockTube):
//! 1. motor **adblock-rust da Brave** (open-source, MPL-2.0) casando a
//!    nossa lista `filtros.txt` + regras WebKit geradas pro iOS;
//! 2. script de player próprio (`script-player.js`) pro anúncio dentro
//!    do vídeo, que vem do mesmo servidor do vídeo.
//!    Listas e scripts são nossos; nada de código/asset do AdBlockTube.
//!
//! A lista do OTA alimenta AS DUAS camadas: regras WebKit (sub-recurso)
//! e o motor adblock (navegação) — `definir_filtros` troca o motor
//! (auditoria B41). Regras com caminho (`||youtube.com/pagead/^`)
//! geram url-filter com caminho, não são descartadas (B45).

use adblock::request::Request;
use adblock::Engine;
use std::sync::{OnceLock, RwLock};

pub const FILTROS: &str = include_str!("../filtros.txt");
pub const SCRIPT_PLAYER: &str = include_str!("../script-player.js");

fn motor() -> &'static RwLock<Engine> {
    static MOTOR: OnceLock<RwLock<Engine>> = OnceLock::new();
    MOTOR.get_or_init(|| RwLock::new(Engine::new_with_list_text(FILTROS)))
}

/// Troca os filtros do motor (lista OTA). Lista vazia/ilegível mantém
/// a atual — OTA ruim nunca desliga o bloqueio.
pub fn definir_filtros(filtros: &str) {
    // Exige regras de rede parseáveis, não só linhas: lista assinada
    // mas inválida não troca o motor por um vazio em silêncio.
    let regras_rede = filtros
        .lines()
        .map(str::trim)
        .filter(|l| l.starts_with("||") && l.ends_with('^') && l.contains('.'))
        .count();
    if regras_rede < 3 {
        return;
    }
    if let Ok(mut m) = motor().write() {
        *m = Engine::new_with_list_text(filtros);
    }
}

/// A URL deve ser bloqueada antes de carregar?
pub fn deve_bloquear_url(url: &str, origem: &str) -> bool {
    match Request::new(url, origem, "other", "GET") {
        Ok(requisicao) => motor()
            .read()
            .map(|m| m.check_network_request(&requisicao).should_block())
            .unwrap_or(false),
        Err(_) => false,
    }
}

/// Regras no formato content blocker do WebKit (JSON), geradas da
/// mesma lista — a casca compila com `WKContentRuleListStore`.
pub fn regras_webkit_json() -> String {
    regras_webkit_de(FILTROS)
}

/// Escapa metacaracteres de regex; `*` do filtro vira `.*`.
fn escapar_regex(texto: &str) -> String {
    let mut saida = String::with_capacity(texto.len() * 2);
    for c in texto.chars() {
        match c {
            '*' => saida.push_str(".*"),
            '.' | '+' | '?' | '(' | ')' | '[' | ']' | '{' | '}' | '^' | '$' | '|' | '\\' => {
                saida.push('\\');
                saida.push(c);
            }
            _ => saida.push(c),
        }
    }
    saida
}

/// Regras WebKit a partir de uma lista (embutida ou baixada via OTA).
/// `||dominio^` e `||dominio/caminho^` viram url-filter com fronteira
/// de domínio (`doubleclick.net.evil.com` não casa — B48) e caminho
/// escapado (B45). Caminho em youtube.com é first-party: load-type
/// inclui os dois, senão o WebKit não bloqueia o próprio site.
pub fn regras_webkit_de(filtros: &str) -> String {
    let mut regras: Vec<serde_json::Value> = Vec::new();
    for linha in filtros.lines() {
        let linha = linha.trim();
        if linha.is_empty() || linha.starts_with('!') {
            continue;
        }
        if let Some(alvo) = linha.strip_prefix("||").and_then(|r| r.strip_suffix('^')) {
            let (dominio, caminho) = match alvo.split_once('/') {
                Some((d, c)) => (d, Some(c)),
                None => (alvo, None),
            };
            if dominio.is_empty() || !dominio.contains('.') {
                continue;
            }
            let filtro = match caminho {
                Some(c) if !c.is_empty() => format!(
                    r"^https?://([^/]+\.)?{}/{}",
                    escapar_regex(dominio),
                    escapar_regex(c)
                ),
                _ => format!(r"^https?://([^/]+\.)?{}([/?#:]|$)", escapar_regex(dominio)),
            };
            let tipos: &[&str] = if caminho.is_some() {
                &["first-party", "third-party"]
            } else {
                &["third-party"]
            };
            regras.push(serde_json::json!({
                "trigger": {"url-filter": filtro, "load-type": tipos},
                "action": {"type": "block"}
            }));
        } else if let Some((site, seletor)) = linha.split_once("##") {
            if site.is_empty()
                || seletor.is_empty()
                || seletor.contains(['{', '}', '<', '>'])
                || !site.contains('.')
            {
                continue;
            }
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
    fn regras_webkit_com_caminho_e_fronteira() {
        let json = regras_webkit_json();
        assert!(json.starts_with('[') && json.ends_with(']'));
        assert!(json.contains("\"type\":\"block\""));
        assert!(json.contains("css-display-none"));
        assert!(!json.to_lowercase().contains("shorts"));
        // B45: regra com caminho entra, com load-type first-party.
        assert!(json.contains(r"youtube\\.com/pagead/"), "{json}");
        assert!(json.contains(r"youtube\\.com/api/stats/ads"), "{json}");
        assert!(json.contains("\"first-party\""));
        // B48: fronteira depois do domínio.
        assert!(json.contains(r"doubleclick\\.net([/?#:]|$)"), "{json}");
        // Wildcard do filtro qoe vira .* e o ? fica literal.
        assert!(json.contains(r"qoe\\?.*&adformat"), "{json}");
    }

    #[test]
    fn filtros_ota_chegam_ao_motor() {
        // Motor embutido: bloqueia anúncio, libera vídeo/Shorts.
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
        definir_filtros(
            "||anuncio-exemplo.invalid^\n||outro-exemplo.invalid^\n||terceiro.invalid^\n",
        );
        assert!(deve_bloquear_url(
            "https://anuncio-exemplo.invalid/x",
            "https://m.youtube.com/"
        ));
        definir_filtros(FILTROS); // restaura p/ os outros testes
        assert!(deve_bloquear_url(
            "https://googleads.g.doubleclick.net/pagead/id",
            "https://m.youtube.com/"
        ));
        definir_filtros(""); // vazia não desliga
        assert!(deve_bloquear_url(
            "https://googleads.g.doubleclick.net/pagead/id",
            "https://m.youtube.com/"
        ));
    }
}
