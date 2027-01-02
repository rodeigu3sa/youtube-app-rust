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
//!
//! P0 (02/01/2027): toda regra é validada de verdade — parse real do
//! adblock-rust (`parse_filter`) + validação nossa de domínio/caminho/
//! seletor —, regra ruim é descartada individualmente (nunca derruba
//! a lista nem entra no motor/WebKit) e há teto de regras/bytes/linha
//! pra lista OTA gigante não travar a compilação do WebKit.

use adblock::lists::{parse_filter, ParseOptions, ParsedLine};
use adblock::request::Request;
use adblock::Engine;
use std::collections::HashSet;
use std::sync::{OnceLock, RwLock};

pub const FILTROS: &str = include_str!("../filtros.txt");
pub const SCRIPT_PLAYER: &str = include_str!("../script-player.js");

/// Tetos da lista (a nossa tem ~30 regras; WebKit compila mal listas
/// enormes e OTA assinado mas corrompido não pode virar DoS).
pub const MAX_REGRAS: usize = 5_000;
pub const MAX_BYTES_FILTROS: usize = 1_048_576;
const MAX_LINHA: usize = 1_024;
const MIN_REGRAS_REDE: usize = 3;

fn motor() -> &'static RwLock<Engine> {
    static MOTOR: OnceLock<RwLock<Engine>> = OnceLock::new();
    MOTOR.get_or_init(|| RwLock::new(Engine::new_with_list_text(FILTROS)))
}

/// Domínio de verdade: rótulos alfanuméricos/hífen, TLD alfabético.
/// Rejeita curinga, espaço, porta, underscore e domínio pelado.
fn dominio_valido(dominio: &str) -> bool {
    if dominio.len() < 4 || dominio.len() > 253 || !dominio.contains('.') {
        return false;
    }
    let mut rotulos = dominio.split('.').peekable();
    while let Some(rotulo) = rotulos.next() {
        let ultimo = rotulos.peek().is_none();
        if rotulo.is_empty()
            || rotulo.len() > 63
            || rotulo.starts_with('-')
            || rotulo.ends_with('-')
            || !rotulo
                .bytes()
                .all(|b| b.is_ascii_alphanumeric() || b == b'-')
            || (ultimo && (rotulo.len() < 2 || !rotulo.bytes().all(|b| b.is_ascii_alphabetic())))
        {
            return false;
        }
    }
    true
}

/// Caminho da regra de rede: ASCII imprimível sem aspas/controle/`$`
/// (opções ABP não são suportadas nas duas camadas — descartar é
/// honesto, fingir suporte não). `*` é o curinga do filtro.
fn caminho_valido(caminho: &str) -> bool {
    // Teto de curingas: caminho com `*` demais vira regex cara no
    // WebKit e casa quase tudo; o nosso uso legítimo tem 1.
    !caminho.is_empty()
        && caminho.len() <= 512
        && caminho.matches('*').count() <= 3
        && !caminho.contains("**")
        && caminho.bytes().all(|b| {
            b.is_ascii_graphic()
                && !matches!(
                    b,
                    b'"' | b'\''
                        | b'<'
                        | b'>'
                        | b'\\'
                        | b'^'
                        | b'`'
                        | b'{'
                        | b'}'
                        | b'|'
                        | b'$'
                        | b'#'
                )
        })
}

/// Seletor cosmético: sem bloco CSS, sem `url(`, colchetes/aspas
/// balanceados. Quem aplica é o WebKit (`css-display-none`).
fn seletor_valido(seletor: &str) -> bool {
    if seletor.is_empty() || seletor.len() > 512 {
        return false;
    }
    // P2: `|` (namespace/coluna: `*|*`, `div|*`) e `\` (escape
    // CSS: `\62 ody` é body disfarçado) fora, em qualquer lugar —
    // nosso uso legítimo não precisa de nenhum dos dois e ambos
    // furariam a denylist abaixo.
    if seletor.contains('|') || seletor.contains('\\') {
        return false;
    }
    // Denylist: seletor que apaga a página inteira nunca entra,
    // venha de onde vier — html/body em qualquer composto (alvo ou
    // ancestral: `div body`, `:where(html body)`,
    // `:is(.ad, html *)`), * pelado como qualquer composto
    // (`div *` apaga todos os descendentes), :root em
    // qualquer composto e as formas funcionais que escondem a
    // raiz (:is(body), :where(html), :has(body), :is(*),
    // :not(...) com raiz dentro também fora: simples e seguro,
    // nosso uso legítimo é classe/elemento de anúncio).
    // Espaço é combinador descendente e NÃO some na compactação
    // (remover fundia `html body` em `htmlbody` e furava a lista):
    // só colapsa pra um espaço separando compostos.
    let mut compacto = String::with_capacity(seletor.len());
    for c in seletor.chars() {
        if c.is_whitespace() {
            if !compacto.ends_with(' ') {
                compacto.push(' ');
            }
        } else {
            compacto.push(c);
        }
    }
    let compacto = compacto.to_ascii_lowercase();
    if compacto.contains(":root") {
        return false;
    }
    for funcao in [":is(", ":where(", ":has(", ":not(", ":matches("] {
        let mut resto = compacto.as_str();
        while let Some(posicao) = resto.find(funcao) {
            let dentro = &resto[posicao + funcao.len()..];
            // Argumento inteiro até fechar o parêntese (aninhado
            // conta): cada composto separado por ,/>/+/~ é
            // conferido, não só o primeiro.
            let mut profundidade = 1i32;
            let mut fim = dentro.len();
            for (i, c) in dentro.char_indices() {
                match c {
                    '(' => profundidade += 1,
                    ')' => {
                        profundidade -= 1;
                        if profundidade == 0 {
                            fim = i;
                            break;
                        }
                    }
                    _ => {}
                }
            }
            for composto in dentro[..fim].split([',', '>', '+', '~', ' ']) {
                let base = composto
                    .trim_start_matches(['>', '+', '~', ' '])
                    .split(['.', '#', '[', ':', '(', ')'])
                    .next()
                    .unwrap_or("");
                if matches!(base, "html" | "body" | "*") || composto.starts_with(":root") {
                    return false;
                }
            }
            resto = dentro;
        }
    }
    // Fora das funcionais também: html/body em qualquer composto
    // (`div body` casa o body; `.ad html` idem) e * pelado em
    // QUALQUER posição (`div *`, `.ad + *`, `div * span` apagam
    // descendentes/irmãos em massa; só pseudo depois do * —
    // `*:hover`, `*:not(.ad)` — não restringe nada). `div *.ad`
    // segue válido: * restrito por classe/id/atributo não apaga
    // a página.
    for parte in compacto.split(',') {
        for composto in parte.split([' ', '>', '+', '~']).filter(|c| !c.is_empty()) {
            let base = composto
                .split(['.', '#', '[', ':', '(', ')'])
                .next()
                .unwrap_or("");
            let universal_sem_restricao = composto.starts_with('*')
                && !matches!(composto.as_bytes().get(1), Some(b'.' | b'#' | b'['));
            if matches!(base, "html" | "body") || universal_sem_restricao {
                return false;
            }
        }
    }
    let minusculo = seletor.to_ascii_lowercase();
    if minusculo.contains("url(") || minusculo.contains("expression(") {
        return false;
    }
    let (mut colchetes, mut aspas_simples, mut aspas_duplas) = (0i32, false, false);
    for c in seletor.chars() {
        if c.is_control() || matches!(c, '{' | '}' | '<' | '>' | ';') {
            return false;
        }
        match c {
            '[' if !aspas_simples && !aspas_duplas => colchetes += 1,
            ']' if !aspas_simples && !aspas_duplas => {
                colchetes -= 1;
                if colchetes < 0 {
                    return false;
                }
            }
            '\'' if !aspas_duplas => aspas_simples = !aspas_simples,
            '"' if !aspas_simples => aspas_duplas = !aspas_duplas,
            _ => {}
        }
    }
    colchetes == 0 && !aspas_simples && !aspas_duplas
}

enum Regra {
    Rede {
        linha: String,
        dominio: String,
        caminho: Option<String>,
    },
    Cosmetica {
        linha: String,
        sites: Vec<String>,
        seletor: String,
    },
}

impl Regra {
    fn linha(&self) -> &str {
        match self {
            Regra::Rede { linha, .. } | Regra::Cosmetica { linha, .. } => linha,
        }
    }
    fn eh_rede(&self) -> bool {
        matches!(self, Regra::Rede { .. })
    }
}

/// Valida UMA linha: forma suportada nas duas camadas + parse real do
/// adblock-rust. `None` = descartar (comentário/vazia/ruim/exceção).
fn validar_linha(bruta: &str) -> Option<Regra> {
    let linha = bruta.trim();
    if linha.is_empty() || linha.starts_with('!') || linha.len() > MAX_LINHA {
        return None;
    }
    // Exceção `@@` desfaria bloqueio: fora do nosso formato, descarta.
    if linha.starts_with("@@") {
        return None;
    }
    if let Some(alvo) = linha.strip_prefix("||").and_then(|r| r.strip_suffix('^')) {
        let (dominio, caminho) = match alvo.split_once('/') {
            Some((d, c)) => (d, Some(c.to_string())),
            None => (alvo, None),
        };
        if !dominio_valido(dominio) || caminho.as_deref().is_some_and(|c| !caminho_valido(c)) {
            return None;
        }
        // Denylist de domínios protegidos: bloquear o domínio inteiro
        // de youtube/googlevideo (vídeo) ou accounts.google.com
        // (login) quebra o app; regra com caminho específico de
        // anúncio continua valendo. google.com pelado também não
        // (subdomínio de anúncio, ex. adservice, segue permitido).
        let dominio_minusculo = dominio.to_ascii_lowercase();
        let protegido_inteiro = ["youtube.com", "googlevideo.com"]
            .iter()
            .any(|d| dominio_minusculo == *d || dominio_minusculo.ends_with(&format!(".{d}")));
        // Caminho genérico em domínio protegido é o domínio
        // inteiro disfarçado: /* (caminho "*"), /*..., *?query e
        // qualquer caminho que começa com curinga bloqueia tudo
        // ou quase tudo (vídeo/login) — fora. Caminho específico
        // de anúncio (pagead/, api/stats/ads) continua valendo.
        let caminho_generico = caminho.as_deref().is_some_and(|c| c.starts_with('*'));
        if protegido_inteiro && (caminho.is_none() || caminho_generico) {
            return None;
        }
        if dominio_minusculo == "accounts.google.com"
            || dominio_minusculo.ends_with(".accounts.google.com")
            || (dominio_minusculo == "google.com" && (caminho.is_none() || caminho_generico))
        {
            return None;
        }
        // Parse real: o motor precisa aceitar a regra como rede.
        match parse_filter(linha, false, ParseOptions::default()) {
            Ok(ParsedLine::Network(_)) => Some(Regra::Rede {
                linha: linha.to_string(),
                dominio: dominio.to_string(),
                caminho,
            }),
            _ => None,
        }
    } else if let Some((sites, seletor)) = linha.split_once("##") {
        let seletor = seletor.trim();
        let sites: Vec<String> = sites
            .split(',')
            .map(|s| s.trim().trim_start_matches("*.").to_string())
            .collect();
        if sites.is_empty() || !sites.iter().all(|s| dominio_valido(s)) || !seletor_valido(seletor)
        {
            return None;
        }
        match parse_filter(linha, false, ParseOptions::default()) {
            Ok(ParsedLine::Cosmetic(_)) => Some(Regra::Cosmetica {
                linha: linha.to_string(),
                sites,
                seletor: seletor.to_string(),
            }),
            _ => None,
        }
    } else {
        None
    }
}

/// Regras válidas da lista, sem duplicar, até o teto. Linha ruim cai
/// sozinha; o resto da lista continua valendo.
fn regras_validadas(filtros: &str) -> Vec<Regra> {
    let mut vistas: HashSet<String> = HashSet::new();
    let mut regras = Vec::new();
    for linha in filtros.lines() {
        if regras.len() >= MAX_REGRAS {
            break;
        }
        if let Some(regra) = validar_linha(linha) {
            if vistas.insert(regra.linha().to_string()) {
                regras.push(regra);
            }
        }
    }
    regras
}

/// Troca os filtros do motor (lista OTA). Devolve `true` só se trocou:
/// lista vazia/ilegível/gigante ou com menos de 3 regras de rede
/// VÁLIDAS (parse real) mantém o motor atual — OTA ruim nunca desliga
/// o bloqueio, e a casca sabe pelo retorno em vez de fingir sucesso.
pub fn definir_filtros(filtros: &str) -> bool {
    if filtros.len() > MAX_BYTES_FILTROS {
        return false;
    }
    let regras = regras_validadas(filtros);
    if regras.iter().filter(|r| r.eh_rede()).count() < MIN_REGRAS_REDE {
        return false;
    }
    // Só as linhas validadas entram no motor (ruim já descartada).
    let texto_limpo = regras
        .iter()
        .map(Regra::linha)
        .collect::<Vec<_>>()
        .join("\n");
    let novo = Engine::new_with_list_text(texto_limpo);
    // Lock envenenado (panic de outra thread) não desliga o bloqueio:
    // into_inner recupera o motor e a troca acontece igual.
    let mut m = motor().write().unwrap_or_else(|e| e.into_inner());
    *m = novo;
    true
}

/// A URL deve ser bloqueada antes de carregar?
pub fn deve_bloquear_url(url: &str, origem: &str) -> bool {
    match Request::new(url, origem, "other", "GET") {
        Ok(requisicao) => motor()
            .read()
            .unwrap_or_else(|e| e.into_inner())
            .check_network_request(&requisicao)
            .should_block(),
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
/// Só regra validada entra (ruim descartada, teto aplicado): `||dominio^`
/// e `||dominio/caminho^` viram url-filter com fronteira de domínio
/// (`doubleclick.net.evil.com` não casa — B48) e caminho escapado
/// (B45). Caminho em youtube.com é first-party: load-type inclui os
/// dois, senão o WebKit não bloqueia o próprio site.
pub fn regras_webkit_de(filtros: &str) -> String {
    // Geração nunca devolve lista vazia por tamanho: processa até o
    // teto de bytes (fronteira de char) e o teto de regras.
    let mut corte = filtros.len().min(MAX_BYTES_FILTROS);
    while corte > 0 && !filtros.is_char_boundary(corte) {
        corte -= 1;
    }
    let mut regras: Vec<serde_json::Value> = Vec::new();
    for regra in regras_validadas(&filtros[..corte]) {
        match regra {
            Regra::Rede {
                dominio, caminho, ..
            } => {
                let filtro = match &caminho {
                    // Âncora de fim: caminho sem `/`/`*` final casa
                    // fronteira ([/?#]|$), senão /api/stats/ads
                    // casaria /api/stats/adsfoo; com `/` ou `*` o
                    // resto é livre mas ancorado em .*$ no fim.
                    Some(c) => {
                        let fim = if c.ends_with('/') || c.ends_with('*') {
                            ".*$"
                        } else {
                            "([/?#]|$)"
                        };
                        format!(
                            r"^https?://([^/]+\.)?{}/{}{}",
                            escapar_regex(&dominio),
                            escapar_regex(c),
                            fim
                        )
                    }
                    None => format!(r"^https?://([^/]+\.)?{}([/?#:]|$)", escapar_regex(&dominio)),
                };
                let proprio = dominio == "youtube.com" || dominio.ends_with(".youtube.com");
                let tipos: &[&str] = if caminho.is_some() || proprio {
                    &["first-party", "third-party"]
                } else {
                    &["third-party"]
                };
                regras.push(serde_json::json!({
                    "trigger": {"url-filter": filtro, "load-type": tipos},
                    "action": {"type": "block"}
                }));
            }
            Regra::Cosmetica { sites, seletor, .. } => {
                let dominios: Vec<String> = sites.iter().map(|s| format!("*{s}")).collect();
                regras.push(serde_json::json!({
                    "trigger": {"url-filter": ".*", "if-domain": dominios},
                    "action": {"type": "css-display-none", "selector": seletor}
                }));
            }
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
        assert!(definir_filtros(
            "||anuncio-exemplo.invalid^\n||outro-exemplo.invalid^\n||terceiro.invalid^\n",
        ));
        assert!(deve_bloquear_url(
            "https://anuncio-exemplo.invalid/x",
            "https://m.youtube.com/"
        ));
        assert!(definir_filtros(FILTROS)); // restaura p/ os outros testes
        assert!(deve_bloquear_url(
            "https://googleads.g.doubleclick.net/pagead/id",
            "https://m.youtube.com/"
        ));
        assert!(!definir_filtros("")); // vazia não desliga nem finge troca
        assert!(!definir_filtros("lixo\n||. ^\n@@||doubleclick.net^\n"));
        assert!(!definir_filtros(&"x".repeat(MAX_BYTES_FILTROS + 1)));
        assert!(deve_bloquear_url(
            "https://googleads.g.doubleclick.net/pagead/id",
            "https://m.youtube.com/"
        ));
    }

    #[test]
    fn regra_ruim_descartada_boa_fica() {
        let lista = "\
||doubleclick.net^\n\
||dominio com espaco.com^\n\
||*.curinga.com^\n\
||sem-tld^\n\
||ok-exemplo.com/caminho ruim^\n\
||ok-exemplo.com/pagead/^\n\
@@||doubleclick.net^\n\
http://nao-e-regra.com/ads\n\
m.youtube.com##.ad-container\n\
m.youtube.com##.x{display:none}\n\
m.youtube.com##[data-x=\"aberto]\n\
site-ruim##.ad\n";
        let json = regras_webkit_de(lista);
        let regras: Vec<serde_json::Value> = serde_json::from_str(&json).unwrap();
        // Só doubleclick, ok-exemplo/pagead e o cosmético válido.
        assert_eq!(regras.len(), 3, "{json}");
        assert!(json.contains("doubleclick"));
        assert!(json.contains("ok-exemplo"));
        assert!(!json.contains("curinga"));
        assert!(!json.contains("{display"));
    }

    #[test]
    fn denylist_protegidos_e_curingas() {
        // Domínio protegido inteiro fora; caminho de anúncio fica.
        let lista = "||youtube.com^\n||m.youtube.com^\n||googlevideo.com^\n\
                     ||accounts.google.com^\n||accounts.google.com/signin^\n\
                     ||google.com^\n||adservice.google.com^\n\
                     ||youtube.com/pagead/^\n||ok.com/a*b*c*d*e^\n\
                     m.youtube.com##body\nm.youtube.com##.ad-container\n";
        let json = regras_webkit_de(lista);
        let regras: Vec<serde_json::Value> = serde_json::from_str(&json).unwrap();
        assert_eq!(regras.len(), 3, "{json}"); // adservice, pagead, .ad-container
        assert!(json.contains("adservice"));
        assert!(json.contains(r"youtube\\.com/pagead/.*$"), "{json}");
        // Âncora de fronteira em caminho sem barra final.
        let json2 = regras_webkit_de("||youtube.com/api/stats/ads^\n");
        assert!(json2.contains(r"ads([/?#]|$)"), "{json2}");
        // /* em protegido = domínio inteiro disfarçado: fora.
        let json3 = regras_webkit_de(
            "||youtube.com/*^\n||googlevideo.com/*^\n||google.com/*^\n\
             ||youtube.com/pagead/^\n",
        );
        let regras3: Vec<serde_json::Value> = serde_json::from_str(&json3).unwrap();
        assert_eq!(regras3.len(), 1, "{json3}"); // só pagead
                                                 // Seletores que escondem a raiz em forma funcional: fora.
        for seletor in [
            ":root",
            ":is(body)",
            ":where(html)",
            "html:has(body)",
            ":is(*)",
            "div:has(> body)",
            ":not(body)",
            "body.jaci",
            // Descendente dentro de funcional (rodada 3): espaço
            // é combinador, não some — `html body` casa o body e
            // `html *` casa tudo que está na página.
            ":where(html body)",
            ":is(.ad, html *)",
            ":where(html>body)",
            ":is(.ad, div body)",
            ":has(html *)",
            // Descendente fora de funcional também.
            "div body",
            ".ad html",
            "html *",
            // * pelado em qualquer posição (conferência final):
            // descendente/irmão em massa, não só abrindo a lista.
            "div *",
            ".ad *",
            "div * span",
            "div + *",
            "div ~ *",
            ".ad, div *",
            "div *:hover",
            "div *:not(.ad)",
        ] {
            assert!(!seletor_valido(seletor), "{seletor}");
        }
        assert!(seletor_valido(":is(.ad-container, .promo)"));
        assert!(seletor_valido("ytm-ad-slot-renderer:has(.badge)"));
        // * restrito por classe/id/atributo segue válido.
        assert!(seletor_valido("div *.ad"));
        assert!(seletor_valido("div *#ad"));
        assert!(seletor_valido("div *[data-ad]"));
        assert!(seletor_valido(".body-ad"));
        assert!(seletor_valido("[aria-label=\"body\"]"));
    }

    #[test]
    fn teto_de_regras_e_dedup() {
        let mut lista = String::new();
        for i in 0..(MAX_REGRAS + 500) {
            lista.push_str(&format!("||ads{i}.exemplo.com^\n"));
        }
        lista.push_str("||ads0.exemplo.com^\n"); // duplicada não conta
        let json = regras_webkit_de(&lista);
        let regras: Vec<serde_json::Value> = serde_json::from_str(&json).unwrap();
        assert_eq!(regras.len(), MAX_REGRAS);
        assert_eq!(regras_validadas(FILTROS).len(), 26);
    }

    #[test]
    fn dominio_e_seletor_validacao() {
        assert!(dominio_valido("m.youtube.com"));
        assert!(!dominio_valido("-youtube.com"));
        assert!(!dominio_valido("youtube.c"));
        assert!(!dominio_valido("youtube.com:443"));
        assert!(seletor_valido("ytm-ad-slot-renderer"));
        assert!(seletor_valido("[aria-label=\"Anúncio\"]"));
        assert!(!seletor_valido("html"));
        assert!(!seletor_valido("body > div"));
        assert!(!seletor_valido("*"));
        assert!(!seletor_valido(".ok, body.jaci"));
        assert!(seletor_valido("ytm-ad-slot-renderer"));
        assert!(!seletor_valido(".x{background:url(evil)}"));
        assert!(!seletor_valido(".a;.b"));
        // P2: namespace/coluna e escape CSS fora — `*|*` casa
        // tudo e `\62 ody` é body disfarçado pra denylist.
        assert!(!seletor_valido("*|*"));
        assert!(!seletor_valido("div|*"));
        assert!(!seletor_valido("*|body"));
        assert!(!seletor_valido("div || span"));
        assert!(!seletor_valido("\\62 ody"));
        assert!(!seletor_valido("b\\6fdy"));
        assert!(!seletor_valido(".\\61 d"));
    }
}
