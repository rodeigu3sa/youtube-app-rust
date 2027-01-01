//! Pacote OTA assinado (arquitetura do estudo): filtros/scripts/layout
//! atualizam sem rebuild, mas só trocam depois de verificar assinatura
//! Ed25519 do manifesto + hash SHA-256 de cada arquivo. Chave pública
//! nossa embutida; chave privada nunca sai da máquina do Anderson.

use ed25519_dalek::{Signature, Verifier, VerifyingKey};
use sha2::{Digest, Sha256};

/// Chave pública OTA embutida (privada fora do repositório, com a Jaci).
pub const CHAVE_PUBLICA: [u8; 32] = [
    0x99, 0x19, 0xda, 0xf4, 0x66, 0x48, 0x26, 0x1d, 0xd8, 0x3e, 0xff, 0xd1, 0xe3, 0x72, 0x97, 0x2e,
    0x66, 0x9c, 0x86, 0x62, 0x31, 0x98, 0xcf, 0xc8, 0xbc, 0xc8, 0x15, 0x72, 0x4b, 0xfc, 0x97, 0x4f,
];

/// URL do pacote OTA no repositório público do Anderson.
pub const URL_OTA: &str = "https://raw.githubusercontent.com/rodeigu3sa/youtube-app-rust/main/ota/";

/// Verifica assinatura Ed25519 do manifesto (64 bytes) com a chave
/// pública embutida (32 bytes).
pub fn manifesto_valido(chave_publica: &[u8; 32], manifesto: &[u8], assinatura: &[u8; 64]) -> bool {
    let Ok(chave) = VerifyingKey::from_bytes(chave_publica) else {
        return false;
    };
    chave
        .verify(manifesto, &Signature::from_bytes(assinatura))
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

fn de_hex(texto: &str) -> Option<Vec<u8>> {
    let texto = texto.trim();
    if texto.len() % 2 != 0 {
        return None;
    }
    (0..texto.len())
        .step_by(2)
        .map(|i| u8::from_str_radix(&texto[i..i + 2], 16).ok())
        .collect()
}

/// Manifesto baixado é autêntico? (assinatura hex contra chave embutida)
pub fn manifesto_baixado_valido(manifesto: &[u8], assinatura_hex: &str) -> bool {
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
        assert_eq!(versao_manifesto(manifesto), 2);
    }

    #[test]
    fn hash_e_prefixo() {
        assert_eq!(hash_hex(b"").len(), 64);
        assert_eq!(prefixo_sponsorblock("dQw4w9WgXcQ").len(), 4);
    }
}
