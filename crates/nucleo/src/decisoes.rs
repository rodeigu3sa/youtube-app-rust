//! Decisões puras movidas da casca Swift (rodada 2, mapa Rust):
//! gesto que minimiza, clamp do miniplayer, teto/proteção do LRU
//! de abas, chip ativo por rota e host que fica dentro do app.
//! Swift só executa o efeito de plataforma (WKWebView/SwiftUI).

use crate::vidro::token;

fn tok(codigo: i32, padrao: f64) -> f64 {
    token(codigo).unwrap_or(padrao)
}

/// Gesto de arrastar o player minimiza? Limiar de dy OU projeção
/// (predictedEnd), nunca cancelado, nunca NaN/infinito.
pub fn gesto_minimiza(dy: f64, projecao: f64, cancelado: bool) -> bool {
    if cancelado {
        return false;
    }
    (dy.is_finite() && dy > tok(12, 90.0)) || (projecao.is_finite() && projecao > tok(13, 180.0))
}

/// Clamp de um eixo saneado: valor NaN/infinito vira o limite
/// mais próximo de zero dentro da faixa; faixa invertida é
/// normalizada; limite NaN é ilimitado naquele lado (nunca
/// panic do `f64::clamp`, que exige limites não-NaN) e o
/// resultado é sempre finito pra casca desenhar.
pub fn clamp_eixo(valor: f64, minimo: f64, maximo: f64) -> f64 {
    let minimo = if minimo.is_nan() {
        f64::NEG_INFINITY
    } else {
        minimo
    };
    let maximo = if maximo.is_nan() {
        f64::INFINITY
    } else {
        maximo
    };
    let (minimo, maximo) = if minimo <= maximo {
        (minimo, maximo)
    } else {
        (maximo, minimo)
    };
    let resultado = if valor.is_finite() {
        valor.clamp(minimo, maximo)
    } else {
        0.0_f64.clamp(minimo, maximo)
    };
    // Faixa só de infinito (ex.: [inf, inf]) não vira offset inf.
    if resultado.is_finite() {
        resultado
    } else {
        0.0
    }
}

/// Clamp do miniplayer arrastável: x ∈ [-(W-folgaL), 0],
/// y ∈ [-(H-folgaA), yMax]. Tela menor que a folga não inverte a
/// faixa (limite inferior nunca passa do superior).
pub fn mini_clamp(x: f64, y: f64, largura: f64, altura: f64) -> (f64, f64) {
    let min_x = (-(largura - tok(24, 240.0))).min(0.0);
    let min_y = (-(altura - tok(25, 320.0))).min(tok(26, 40.0));
    (
        clamp_eixo(x, min_x, 0.0),
        clamp_eixo(y, min_y, tok(26, 40.0)),
    )
}

/// Precisa despejar aba inativa antes de criar `nova`?
/// Tetos: abas vivas, webviews vivas (player conta) e, ao abrir o
/// player, no máximo N inativas além das protegidas.
pub fn cache_precisa_despejar(
    abas_vivas: i32,
    webs_vivas: i32,
    nova_eh_aba: bool,
    nova_eh_player: bool,
    inativas_alem_protegidas: i32,
) -> bool {
    let teto_abas = tok(27, 3.0) as i32;
    let teto_webs = tok(28, 4.0) as i32;
    let max_inativas = tok(29, 1.0) as i32;
    (nova_eh_aba && abas_vivas >= teto_abas)
        || webs_vivas >= teto_webs
        || (nova_eh_player && inativas_alem_protegidas > max_inativas)
}

/// Vítima do LRU: aba mais antiga na ordem de uso que não é
/// protegida. Protegidas: início (0), ativa, a que está nascendo
/// e o player (4, nem é aba). Códigos: 0 início, 1 shorts,
/// 2 music, 3 você, 4 player. `-1` = ninguém despejável.
pub fn cache_vitima(ordem_uso: &[i32], ativa: i32, nascendo: i32) -> i32 {
    ordem_uso
        .iter()
        .copied()
        .find(|codigo| {
            (0..=3).contains(codigo) && *codigo != 0 && *codigo != ativa && *codigo != nascendo
        })
        .unwrap_or(-1)
}

/// Chip ativo por rota, normalizado: barra final, caixa e query
/// `ao vivo` em qualquer codificação (`ao+vivo`, `ao%20vivo`,
/// `ao vivo`) contam igual. Códigos: -1 nenhum, 0 Início,
/// 1 Inscrições, 2 Música, 3 Ao vivo, 4 Podcasts, 5 Mais.
pub fn chip_ativo(host: &str, caminho: &str, query: &str) -> i32 {
    let host = host.trim().trim_end_matches('.').to_ascii_lowercase();
    if host == "music.youtube.com" {
        return 2;
    }
    if host != "youtube.com" && !host.ends_with(".youtube.com") {
        return -1;
    }
    let caminho = caminho.trim().to_ascii_lowercase();
    let caminho = if caminho.len() > 1 {
        caminho.trim_end_matches('/')
    } else {
        caminho.as_str()
    };
    match caminho {
        "/" | "" => 0,
        "/feed/subscriptions" => 1,
        "/podcasts" => 4,
        "/feed/trending" => 5,
        "/results" if query_ao_vivo(query) => 3,
        _ => -1,
    }
}

fn query_ao_vivo(query: &str) -> bool {
    // Decodifica o suficiente sem dependência: + e %20 viram
    // espaço, caixa some; "ao vivo" como termo inteiro da busca.
    let normalizada = query
        .to_ascii_lowercase()
        .replace('+', " ")
        .replace("%20", " ");
    normalizada
        .split(['&', '='])
        .any(|parte| parte.trim() == "ao vivo")
}

/// Host que fica dentro do app: YouTube, googlevideo, conta/login
/// do Google (accounts/consent/myaccount), reCAPTCHA
/// (recaptcha.net e www.google.com/recaptcha) e youtu.be.
/// google.com genérico continua fora (sai pro Safari).
pub fn dentro_do_app(host: &str, caminho: &str) -> bool {
    let host = host.trim().trim_end_matches('.').to_ascii_lowercase();
    if host.is_empty() {
        return false;
    }
    if matches!(
        host.as_str(),
        "accounts.google.com" | "consent.google.com" | "myaccount.google.com" | "youtu.be"
    ) {
        return true;
    }
    if host == "recaptcha.net" || host.ends_with(".recaptcha.net") {
        return true;
    }
    if (host == "www.google.com" || host == "google.com")
        && (caminho == "/recaptcha" || caminho.starts_with("/recaptcha/"))
    {
        return true;
    }
    ["youtube.com", "googlevideo.com"]
        .iter()
        .any(|d| host == *d || host.ends_with(&format!(".{d}")))
}

/// Host YouTube de verdade (fronteira de domínio com ponto:
/// `fakeyoutube.com` não casa), com Music fora quando pedido.
pub fn host_youtube(host: &str, permitir_music: bool) -> bool {
    let host = host.trim().trim_end_matches('.').to_ascii_lowercase();
    if !permitir_music && host == "music.youtube.com" {
        return false;
    }
    host == "youtube.com" || host.ends_with(".youtube.com")
}

/// Sugestões da busca (suggestqueries JSONP `window.google.ac.h(
/// ["termo",[["sug",0],...]])` ou JSON puro): devolve uma por
/// linha, sem duplicar, teto 8, sem controle/invisível.
pub fn sugestoes_busca(bruto: &str) -> String {
    let inicio = bruto.find('[').unwrap_or(bruto.len());
    let fim = bruto.rfind(']').map_or(bruto.len(), |i| i + 1);
    if inicio >= fim {
        return String::new();
    }
    let Ok(valor) = serde_json::from_str::<serde_json::Value>(&bruto[inicio..fim]) else {
        return String::new();
    };
    let mut saida: Vec<String> = Vec::new();
    if let Some(lista) = valor.get(1).and_then(|v| v.as_array()) {
        for item in lista {
            let texto = item
                .as_array()
                .and_then(|a| a.first())
                .and_then(|v| v.as_str())
                .or_else(|| item.as_str())
                .unwrap_or("");
            let limpo: String = texto
                .chars()
                .filter(|c| !c.is_control())
                .take(80)
                .collect::<String>()
                .trim()
                .to_string();
            if !limpo.is_empty() && !saida.contains(&limpo) {
                saida.push(limpo);
            }
            if saida.len() >= 8 {
                break;
            }
        }
    }
    saida.join("\n")
}

/// URL de resultados da busca com termo escapado no Rust
/// (espaço vira +, & = + ? # % escapados — "rock & roll" inteiro).
pub fn url_busca(termo: &str) -> String {
    let mut q = String::new();
    for b in termo.trim().bytes() {
        match b {
            b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'-' | b'_' | b'.' | b'~' => {
                q.push(b as char)
            }
            b' ' => q.push('+'),
            _ => q.push_str(&format!("%{b:02X}")),
        }
    }
    format!("https://m.youtube.com/results?search_query={q}")
}

#[cfg(test)]
mod testes {
    use super::*;

    #[test]
    fn gesto_minimiza_tabela() {
        assert!(!gesto_minimiza(90.0, 0.0, false)); // fronteira: > limiar
        assert!(gesto_minimiza(90.1, 0.0, false));
        assert!(gesto_minimiza(10.0, 180.1, false)); // projeção (flick)
        assert!(!gesto_minimiza(10.0, 180.0, false));
        assert!(!gesto_minimiza(500.0, 500.0, true)); // cancelado volta
        assert!(!gesto_minimiza(f64::NAN, f64::NAN, false));
        assert!(!gesto_minimiza(f64::INFINITY, 0.0, false));
        assert!(!gesto_minimiza(-50.0, -50.0, false));
    }

    #[test]
    fn clamp_mini_tabela() {
        assert_eq!(mini_clamp(0.0, 0.0, 402.0, 874.0), (0.0, 0.0));
        assert_eq!(mini_clamp(50.0, 90.0, 402.0, 874.0), (0.0, 40.0));
        assert_eq!(mini_clamp(-999.0, -999.0, 402.0, 874.0), (-162.0, -554.0));
        // Tela menor que a folga: mesma semântica da casca antiga
        // (x trava em 0, y empurrado pra folga), faixa não inverte.
        assert_eq!(mini_clamp(-10.0, -10.0, 200.0, 300.0), (0.0, 20.0));
        assert_eq!(mini_clamp(f64::NAN, f64::NAN, 402.0, 874.0), (0.0, 0.0));
        // Faixa invertida normaliza.
        assert_eq!(clamp_eixo(5.0, 10.0, 0.0), 5.0);
        // Limite NaN é ilimitado naquele lado, sem panic e com
        // resultado finito (f64::clamp panica com limite NaN).
        assert_eq!(clamp_eixo(5.0, f64::NAN, 10.0), 5.0);
        assert_eq!(clamp_eixo(15.0, f64::NAN, 10.0), 10.0);
        assert_eq!(clamp_eixo(-5.0, 0.0, f64::NAN), 0.0);
        assert_eq!(clamp_eixo(5.0, f64::NAN, f64::NAN), 5.0);
        assert_eq!(clamp_eixo(f64::NAN, f64::NAN, f64::NAN), 0.0);
        assert!(clamp_eixo(5.0, f64::INFINITY, f64::INFINITY).is_finite());
        let (x, y) = mini_clamp(f64::NAN, f64::NAN, f64::NAN, f64::NAN);
        assert!(x.is_finite() && y.is_finite());
    }

    #[test]
    fn cache_lru_tabela() {
        // Tetos 3 abas / 4 webs / 1 inativa além das protegidas.
        assert!(!cache_precisa_despejar(2, 2, true, false, 0));
        assert!(cache_precisa_despejar(3, 3, true, false, 0));
        assert!(cache_precisa_despejar(2, 4, false, true, 0));
        assert!(cache_precisa_despejar(3, 3, false, true, 2));
        assert!(!cache_precisa_despejar(3, 3, false, true, 1));
        // Vítima: mais antiga não protegida; início/ativa/nascendo/
        // player nunca saem.
        assert_eq!(cache_vitima(&[0, 3, 2, 1], 0, 4), 3);
        assert_eq!(cache_vitima(&[0, 1, 2], 1, 3), 2);
        assert_eq!(cache_vitima(&[0, 1], 1, 2), -1);
        assert_eq!(cache_vitima(&[4, 0], 0, 1), -1);
        assert_eq!(cache_vitima(&[], 0, 1), -1);
    }

    #[test]
    fn chip_ativo_normalizado() {
        assert_eq!(chip_ativo("m.youtube.com", "/", ""), 0);
        assert_eq!(chip_ativo("m.youtube.com", "/feed/subscriptions/", ""), 1);
        assert_eq!(chip_ativo("music.youtube.com", "/watch", ""), 2);
        assert_eq!(
            chip_ativo("m.youtube.com", "/results", "search_query=ao+vivo&sp=x"),
            3
        );
        assert_eq!(
            chip_ativo("m.youtube.com", "/results/", "search_query=ao%20vivo"),
            3
        );
        assert_eq!(
            chip_ativo("m.youtube.com", "/results", "search_query=ao vivo agora"),
            -1
        );
        assert_eq!(chip_ativo("m.youtube.com", "/podcasts/", ""), 4);
        assert_eq!(chip_ativo("m.youtube.com", "/feed/trending", ""), 5);
        assert_eq!(chip_ativo("fakeyoutube.com", "/", ""), -1);
        assert_eq!(chip_ativo("m.youtube.com", "/watch", ""), -1);
    }

    #[test]
    fn dentro_do_app_e_host_youtube() {
        for host in [
            "m.youtube.com",
            "music.youtube.com",
            "rr1.googlevideo.com",
            "accounts.google.com",
            "consent.google.com",
            "myaccount.google.com",
            "www.recaptcha.net",
            "youtu.be",
        ] {
            assert!(dentro_do_app(host, "/"), "{host}");
        }
        assert!(dentro_do_app("www.google.com", "/recaptcha/api2/anchor"));
        assert!(!dentro_do_app("www.google.com", "/search"));
        assert!(!dentro_do_app("fakeyoutube.com", "/"));
        assert!(!dentro_do_app("youtube.com.evil.com", "/"));
        assert!(!dentro_do_app("", "/"));
        assert!(host_youtube("m.youtube.com", false));
        assert!(!host_youtube("music.youtube.com", false));
        assert!(host_youtube("music.youtube.com", true));
        assert!(!host_youtube("fakeyoutube.com", true));
    }

    #[test]
    fn busca_sugestoes_e_url() {
        let bruto = r#"window.google.ac.h(["rock",[["rock in rio",0],["rock & roll",0],["rock in rio",0]],{}])"#;
        assert_eq!(sugestoes_busca(bruto), "rock in rio\nrock & roll");
        assert_eq!(sugestoes_busca("lixo"), "");
        assert_eq!(
            url_busca("rock & roll?"),
            "https://m.youtube.com/results?search_query=rock+%26+roll%3F"
        );
    }
}
