// Ferramenta local (não vai no app): gera chave, monta e assina o
// manifesto OTA a partir dos arquivos em ota/.
use ed25519_dalek::{Signer, SigningKey};
use sha2::{Digest, Sha256};
use std::{env, fs, path::Path};

fn hex(dados: &[u8]) -> String {
    dados.iter().map(|b| format!("{b:02x}")).collect()
}

fn main() {
    let args: Vec<String> = env::args().collect();
    let chave_path = &args[1]; // fora do repositório
    let ota_dir = Path::new(&args[2]);
    let versao: u64 = args[3].parse().expect("versao numerica");

    let chave = if Path::new(chave_path).exists() {
        let bytes = fs::read(chave_path).expect("ler chave");
        SigningKey::from_bytes(bytes.as_slice().try_into().expect("chave 32 bytes"))
    } else {
        let mut semente = [0u8; 32];
        let aleatorio = fs::read("/dev/urandom").expect("urandom");
        semente.copy_from_slice(&aleatorio[..32]);
        let chave = SigningKey::from_bytes(&semente);
        fs::write(chave_path, semente).expect("salvar chave");
        chave
    };

    let mut arquivos = Vec::new();
    for nome in ["script-layout.js", "script-player.js", "filtros.txt"] {
        let dados = fs::read(ota_dir.join(nome)).expect("arquivo ota");
        arquivos.push(format!(
            "{{\"nome\":\"{nome}\",\"sha256\":\"{}\"}}",
            hex(&Sha256::digest(&dados))
        ));
    }
    let manifesto = format!(
        "{{\"versao\":{versao},\"arquivos\":[{}]}}",
        arquivos.join(",")
    );
    fs::write(ota_dir.join("manifest.json"), &manifesto).expect("manifesto");
    let assinatura = chave.sign(manifesto.as_bytes()).to_bytes();
    fs::write(ota_dir.join("manifest.sig"), hex(&assinatura)).expect("assinatura");
    println!("chave_publica_hex={}", hex(&chave.verifying_key().to_bytes()));
    println!("manifesto={manifesto}");
}
