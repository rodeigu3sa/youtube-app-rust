//! Pacote OTA assinado (arquitetura do estudo): filtros/scripts/layout
//! atualizam sem rebuild, mas só trocam depois de verificar assinatura
//! Ed25519 do manifesto + hash SHA-256 de cada arquivo. Chave pública
//! nossa embutida; chave privada nunca sai da máquina do Anderson.

use ed25519_dalek::{Signature, Verifier, VerifyingKey};
use sha2::{Digest, Sha256};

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
    fn hash_e_prefixo() {
        assert_eq!(hash_hex(b"").len(), 64);
        assert_eq!(prefixo_sponsorblock("dQw4w9WgXcQ").len(), 4);
    }
}
