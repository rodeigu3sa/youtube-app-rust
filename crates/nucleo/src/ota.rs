//! Pacote OTA assinado (arquitetura do estudo): filtros/scripts/layout
//! atualizam sem rebuild, mas só trocam depois de verificar assinatura
//! Ed25519 do manifesto + hash SHA-256 de cada arquivo. Chave pública
//! nossa embutida; chave privada nunca sai da máquina do Anderson.

use crate::vidro::token;
use ed25519_dalek::{Signature, VerifyingKey};
use sha2::{Digest, Sha256};

/// Versão dos scripts embutidos neste binário (= pacote OTA v19).
/// Fonte única: casca (versaoEmbutida), selo/diag JS e manifesto
/// do repositório têm que bater com este número (teste abaixo).
pub const VERSAO_EMBUTIDA: i32 = 19;

/// Chave pública OTA embutida (privada fora do repositório, com a Jaci).
pub const CHAVE_PUBLICA: [u8; 32] = [
    0x99, 0x19, 0xda, 0xf4, 0x66, 0x48, 0x26, 0x1d, 0xd8, 0x3e, 0xff, 0xd1, 0xe3, 0x72, 0x97, 0x2e,
    0x66, 0x9c, 0x86, 0x62, 0x31, 0x98, 0xcf, 0xc8, 0xbc, 0xc8, 0x15, 0x72, 0x4b, 0xfc, 0x97, 0x4f,
];

/// URL do pacote OTA no repositório público do Anderson.
pub const URL_OTA: &str = "https://raw.githubusercontent.com/rodeigu3sa/youtube-app-rust/main/ota/";
/// Mesma URL como string C (fonte única, sem literal duplicado — B61).
pub static URL_OTA_C: &[u8] =
    b"https://raw.githubusercontent.com/rodeigu3sa/youtube-app-rust/main/ota/\0";

/// Verifica assinatura Ed25519 do manifesto (64 bytes) com a chave
/// pública embutida (32 bytes).
pub fn manifesto_valido(chave_publica: &[u8; 32], manifesto: &[u8], assinatura: &[u8; 64]) -> bool {
    let Ok(chave) = VerifyingKey::from_bytes(chave_publica) else {
        return false;
    };
    chave
        .verify_strict(manifesto, &Signature::from_bytes(assinatura))
        .is_ok()
}

/// Hash SHA-256 em hexadecimal, pra conferir cada arquivo do pacote.
pub fn hash_hex(dados: &[u8]) -> String {
    let resumo = Sha256::digest(dados);
    resumo.iter().map(|b| format!("{b:02x}")).collect()
}

/// Prefixo de hash do SponsorBlock: só os 4 primeiros caracteres do
/// SHA-256 do id do vídeo vão pra API (privacidade, como no estudo).
pub fn prefixo_sponsorblock(id_video: &str) -> String {
    hash_hex(id_video.as_bytes()).chars().take(4).collect()
}

/// Teto do hex aceito: assinatura Ed25519 tem 64 bytes = 128 chars.
/// Hex gigante é rejeitado antes de alocar (P0: de_hex sem tamanho).
const MAX_HEX: usize = 256;

fn de_hex(texto: &str) -> Option<Vec<u8>> {
    // Itera bytes, nunca fatia &str: caractere multibyte na assinatura
    // vira "inválido", não panic em fronteira de char (B43).
    let bytes = texto.trim().as_bytes();
    if bytes.is_empty() || bytes.len() > MAX_HEX || bytes.len() % 2 != 0 {
        return None;
    }
    (0..bytes.len())
        .step_by(2)
        .map(|i| {
            let par = [bytes[i], bytes[i + 1]];
            let digito = |b: u8| match b {
                b'0'..=b'9' => Some(b - b'0'),
                b'a'..=b'f' => Some(b - b'a' + 10),
                b'A'..=b'F' => Some(b - b'A' + 10),
                _ => None,
            };
            Some(digito(par[0])? * 16 + digito(par[1])?)
        })
        .collect()
}

/// Manifesto baixado é autêntico? (assinatura hex contra chave embutida)
pub fn manifesto_baixado_valido(manifesto: &[u8], assinatura_hex: &str) -> bool {
    // Tamanho exato antes de decodificar: 64 bytes = 128 chars hex.
    if assinatura_hex.trim().len() != 128 {
        return false;
    }
    let Some(assinatura) = de_hex(assinatura_hex) else {
        return false;
    };
    let Ok(assinatura) = <[u8; 64]>::try_from(assinatura.as_slice()) else {
        return false;
    };
    manifesto_valido(&CHAVE_PUBLICA, manifesto, &assinatura)
}

/// Versão declarada no manifesto (0 se ilegível).
pub fn versao_manifesto(manifesto: &[u8]) -> u64 {
    serde_json::from_slice::<serde_json::Value>(manifesto)
        .ok()
        .and_then(|v| v.get("versao").and_then(serde_json::Value::as_u64))
        .unwrap_or(0)
}

/// Decisão de instalação do manifesto baixado (regra no Rust):
/// 0 recusar, 1 instalar versão nova, 2 reparar a mesma versão.
/// Sem downgrade, bloqueada não volta, mesma versão só com reparo.
pub fn decisao_instalar(
    versao_manifesto: i32,
    versao_instalada: i32,
    versao_embutida: i32,
    bloqueada: bool,
    precisa_reparo: bool,
) -> i32 {
    let maxima = token(48).unwrap_or(9_999.0) as i32;
    if !(1..=maxima).contains(&versao_manifesto) || versao_manifesto < versao_embutida || bloqueada
    {
        return 0;
    }
    if versao_manifesto > versao_instalada {
        1
    } else if versao_manifesto == versao_instalada && precisa_reparo {
        2
    } else {
        0
    }
}

/// Circuit-breaker: bloqueia DEPOIS de `limite` aberturas sem
/// confirmação de saúde — a 3ª abertura ainda usa o pacote, o
/// bloqueio vale da 4ª em diante (antes bloqueava na 3ª, antes
/// de usar, e o pacote só tinha 2 chances). Falhas seguidas
/// bloqueiam ao atingir o limite de falhas.
pub fn breaker_bloqueia(tentativas_incluindo_atual: i32, falhas_seguidas: i32) -> bool {
    let limite_aberturas = token(30).unwrap_or(3.0) as i32;
    let limite_falhas = token(31).unwrap_or(2.0) as i32;
    tentativas_incluindo_atual > limite_aberturas || falhas_seguidas >= limite_falhas
}

/// Escolha do pacote local (tudo-ou-nada por pasta, hash já
/// revalidado pela casca): 0 embutido, 1 instalada, 2 anterior,
/// 3 legado. OTA mais velho que o embutido nunca rebaixa;
/// bloqueada/incompleta cai pra anterior, depois legado (só se a
/// instalada não foi bloqueada), depois embutido.
#[allow(
    clippy::too_many_arguments,
    reason = "entradas da escolha OTA são flags simples da fronteira"
)]
pub fn escolher_pacote(
    instalada: i32,
    anterior: i32,
    embutida: i32,
    instalada_bloqueada: bool,
    instalada_completa: bool,
    anterior_bloqueada: bool,
    anterior_completa: bool,
    legado_completo: bool,
) -> i32 {
    if instalada < embutida {
        return 0;
    }
    if !instalada_bloqueada && instalada_completa {
        return 1;
    }
    if anterior >= embutida && anterior != instalada && !anterior_bloqueada && anterior_completa {
        return 2;
    }
    if !instalada_bloqueada && legado_completo {
        return 3;
    }
    0
}

#[cfg(test)]
mod testes {
    use super::*;
    use ed25519_dalek::{Signer, SigningKey};

    #[test]
    fn ota_so_troca_com_assinatura_valida() {
        let chave = SigningKey::from_bytes(&[7u8; 32]);
        let manifesto = b"{\"versao\":2,\"arquivos\":[]}";
        let assinatura = chave.sign(manifesto).to_bytes();
        let publica = chave.verifying_key().to_bytes();
        assert!(manifesto_valido(&publica, manifesto, &assinatura));
        assert!(!manifesto_valido(&publica, b"{\"versao\":3}", &assinatura));
    }

    #[test]
    fn manifesto_do_repositorio_eh_valido() {
        let manifesto = include_bytes!("../../../ota/manifest.json");
        let assinatura = include_str!("../../../ota/manifest.sig");
        assert!(manifesto_baixado_valido(manifesto, assinatura));
        assert_eq!(versao_manifesto(manifesto), VERSAO_EMBUTIDA as u64);
        // Coerência do pacote: hash de cada arquivo do manifesto é
        // o hash do arquivo em ota/ (manifesto velho não passa).
        let json: serde_json::Value = serde_json::from_slice(manifesto).unwrap();
        let arquivos = json["arquivos"].as_array().unwrap();
        assert_eq!(arquivos.len(), 3);
        for arquivo in arquivos {
            let nome = arquivo["nome"].as_str().unwrap();
            let dados: &[u8] = match nome {
                "script-layout.js" => include_bytes!("../../../ota/script-layout.js"),
                "script-player.js" => include_bytes!("../../../ota/script-player.js"),
                "filtros.txt" => include_bytes!("../../../ota/filtros.txt"),
                outro => panic!("arquivo fora do pacote: {outro}"),
            };
            assert_eq!(
                arquivo["sha256"].as_str().unwrap(),
                hash_hex(dados),
                "{nome}"
            );
        }
    }

    #[test]
    fn assinatura_multibyte_nao_panica() {
        assert!(!manifesto_baixado_valido(b"{}", "éééé"));
        assert_eq!(de_hex("0g"), None);
        assert_eq!(de_hex("0A"), Some(vec![10]));
        assert_eq!(de_hex(""), None);
        assert_eq!(de_hex("abc"), None); // ímpar
        assert_eq!(de_hex(&"ab".repeat(MAX_HEX)), None); // gigante: sem alocar
        assert!(!manifesto_baixado_valido(b"{}", &"ab".repeat(200)));
    }

    #[test]
    fn hash_e_prefixo() {
        assert_eq!(hash_hex(b"").len(), 64);
        assert_eq!(prefixo_sponsorblock("dQw4w9WgXcQ").len(), 4);
    }
    #[test]
    fn decisao_ota_e_breaker_tabela() {
        // Instalar nova / reparar mesma / recusar o resto.
        assert_eq!(decisao_instalar(19, 18, 18, false, false), 1);
        assert_eq!(decisao_instalar(18, 18, 18, false, true), 2);
        assert_eq!(decisao_instalar(18, 18, 18, false, false), 0);
        assert_eq!(decisao_instalar(17, 18, 18, false, true), 0); // downgrade
        assert_eq!(decisao_instalar(19, 18, 18, true, false), 0); // bloqueada
        assert_eq!(decisao_instalar(0, 0, 18, false, false), 0);
        assert_eq!(decisao_instalar(10_000, 18, 18, false, false), 0);
        // Breaker: 3 aberturas sem saúde ainda usam; bloqueia na 4ª.
        assert!(!breaker_bloqueia(1, 0));
        assert!(!breaker_bloqueia(3, 0));
        assert!(breaker_bloqueia(4, 0));
        assert!(!breaker_bloqueia(0, 1));
        assert!(breaker_bloqueia(0, 2));
        // Escolha do pacote local.
        assert_eq!(
            escolher_pacote(18, 0, 18, false, true, false, false, false),
            1
        );
        assert_eq!(
            escolher_pacote(18, 17, 18, true, true, false, true, true),
            0
        );
        assert_eq!(
            escolher_pacote(19, 18, 18, true, true, false, true, false),
            2
        );
        assert_eq!(
            escolher_pacote(19, 18, 18, false, false, false, false, true),
            3
        );
        assert_eq!(
            escolher_pacote(17, 0, 18, false, true, false, false, true),
            0
        );
        assert_eq!(
            escolher_pacote(19, 19, 18, true, true, false, true, false),
            0
        );
    }
}
