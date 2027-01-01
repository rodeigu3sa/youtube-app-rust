//! Download: regra toda no Rust. A casca Swift só executa URLSession,
//! grava em Arquivos e mostra folha/progresso nativos.
//!
//! Fonte das URLs: `streamingData` da resposta do player que a página
//! já recebeu (formatos progressivos com áudio+vídeo juntos e
//! adaptativos separados). Formato sem `url` direta (cipher) é marcado
//! indisponível — não fingimos baixar o que não dá.

use serde_json::Value;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct OpcaoDownload {
    pub itag: i64,
    pub rotulo: String,
    pub url: String,
    pub mime: String,
    pub altura: i64,
    pub so_audio: bool,
    pub tamanho_bytes: i64,
}

fn texto(v: &Value, chave: &str) -> String {
    v.get(chave)
        .and_then(Value::as_str)
        .unwrap_or_default()
        .to_string()
}

fn numero(v: &Value, chave: &str) -> i64 {
    v.get(chave)
        .and_then(|x| x.as_i64().or_else(|| x.as_str()?.parse().ok()))
        .unwrap_or(0)
}

fn opcao_de(formato: &Value) -> Option<OpcaoDownload> {
    let url = texto(formato, "url");
    if url.is_empty() {
        return None; // cipher/sem URL direta: indisponível, declarado
    }
    let mime = texto(formato, "mimeType");
    let so_audio = mime.starts_with("audio/");
    let altura = numero(formato, "height");
    let qualidade = texto(formato, "qualityLabel");
    let rotulo = if so_audio {
        let kbps = numero(formato, "averageBitrate") / 1000;
        if kbps > 0 {
            format!("Áudio {kbps} kbps")
        } else {
            "Áudio".to_string()
        }
    } else if !qualidade.is_empty() {
        qualidade
    } else if altura > 0 {
        format!("{altura}p")
    } else {
        "Vídeo".to_string()
    };
    Some(OpcaoDownload {
        itag: numero(formato, "itag"),
        rotulo,
        url,
        mime,
        altura,
        so_audio,
        tamanho_bytes: numero(formato, "contentLength"),
    })
}

/// Opções de download da resposta do player, melhor primeiro:
/// vídeo progressivo (áudio junto) por altura, depois áudio.
pub fn opcoes_da_resposta(resposta_json: &str) -> Vec<OpcaoDownload> {
    let Ok(raiz) = serde_json::from_str::<Value>(resposta_json) else {
        return Vec::new();
    };
    let Some(streaming) = raiz.get("streamingData") else {
        return Vec::new();
    };
    let mut opcoes: Vec<OpcaoDownload> = Vec::new();
    // Só progressivo (áudio+vídeo juntos) e áudio adaptativo: vídeo
    // adaptativo puro entregaria arquivo sem som (revisão 01/01).
    if let Some(lista) = streaming.get("formats").and_then(Value::as_array) {
        opcoes.extend(lista.iter().filter_map(opcao_de));
    }
    if let Some(lista) = streaming.get("adaptiveFormats").and_then(Value::as_array) {
        opcoes.extend(lista.iter().filter_map(opcao_de).filter(|o| o.so_audio));
    }
    opcoes.sort_by_key(|o| (o.so_audio, std::cmp::Reverse(o.altura)));
    opcoes.dedup_by(|a, b| a.itag == b.itag);
    opcoes
}

/// Nome de arquivo seguro a partir do título.
pub fn nome_arquivo(titulo: &str, so_audio: bool) -> String {
    let limpo: String = titulo
        .chars()
        .map(|c| {
            if c.is_alphanumeric() || " -_()".contains(c) {
                c
            } else {
                ' '
            }
        })
        .collect();
    let limpo = limpo.split_whitespace().collect::<Vec<_>>().join(" ");
    let base = if limpo.is_empty() {
        "video".to_string()
    } else {
        limpo.chars().take(80).collect()
    };
    format!("{base}.{}", if so_audio { "m4a" } else { "mp4" })
}

/// JSON das opções pra casca montar a folha nativa de qualidade.
pub fn opcoes_json(resposta_json: &str) -> String {
    let itens: Vec<Value> = opcoes_da_resposta(resposta_json)
        .iter()
        .map(|o| {
            serde_json::json!({
                "itag": o.itag, "rotulo": o.rotulo, "url": o.url,
                "mime": o.mime, "altura": o.altura,
                "soAudio": o.so_audio, "tamanhoBytes": o.tamanho_bytes
            })
        })
        .collect();
    Value::Array(itens).to_string()
}

#[cfg(test)]
mod testes {
    use super::*;

    const RESPOSTA: &str = r#"{"streamingData":{"formats":[
      {"itag":18,"url":"https://v/18","mimeType":"video/mp4","height":360,"qualityLabel":"360p","contentLength":"1000"},
      {"itag":22,"url":"https://v/22","mimeType":"video/mp4","height":720,"qualityLabel":"720p","contentLength":"2000"}],
     "adaptiveFormats":[
      {"itag":140,"url":"https://v/140","mimeType":"audio/mp4","averageBitrate":128000},
      {"itag":137,"mimeType":"video/mp4","height":1080,"signatureCipher":"s=abc"}]}}"#;

    #[test]
    fn opcoes_ordenadas_sem_cipher() {
        let opcoes = opcoes_da_resposta(RESPOSTA);
        assert_eq!(opcoes.len(), 3);
        assert_eq!(opcoes[0].rotulo, "720p");
        assert!(opcoes[2].so_audio);
        assert!(opcoes.iter().all(|o| o.itag != 137));
    }

    #[test]
    fn nome_seguro() {
        assert_eq!(nome_arquivo("A/B: teste!", false), "A B teste.mp4");
        assert_eq!(nome_arquivo("", true), "video.m4a");
    }
}
