//! Download: regra toda no Rust. A casca Swift só executa URLSession,
//! grava em Arquivos e mostra folha/progresso nativos.
//!
//! Fonte das URLs: `streamingData` da resposta do player que a página
//! já recebeu (formatos progressivos com áudio+vídeo juntos e
//! adaptativos separados). Formato sem `url` direta (cipher) é marcado
//! indisponível — não fingimos baixar o que não dá.
//!
//! Mux passthrough do AVFoundation só aceita H.264 (`avc1`) + AAC
//! (`mp4a`): AV1/VP9/opus ficam fora da lista em vez de falharem no
//! fim do download (auditoria B8/B11).

use serde_json::Value;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct OpcaoDownload {
    pub itag: i64,
    pub rotulo: String,
    pub url: String,
    pub mime: String,
    pub altura: i64,
    pub largura: i64,
    pub fps: i64,
    pub bitrate: i64,
    pub so_audio: bool,
    pub tamanho_bytes: i64,
    pub url_audio: String,
}

impl OpcaoDownload {
    /// Extensão honesta do arquivo final (só listamos mp4/m4a).
    pub fn extensao(&self) -> &'static str {
        if self.so_audio {
            "m4a"
        } else {
            "mp4"
        }
    }
    fn progressivo(&self) -> bool {
        !self.so_audio && self.url_audio.is_empty()
    }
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

/// Codec declarado no mimeType (`codecs="avc1.640028, mp4a.40.2"`).
fn codec(mime: &str) -> &str {
    mime.split("codecs=")
        .nth(1)
        .map(|r| r.trim().trim_matches('"'))
        .unwrap_or("")
}

/// Vídeo que o iPhone exporta/decodifica: mp4 H.264. Sem `codecs=`
/// declarado só passa progressivo clássico (itag 18/22); adaptativo
/// exige `avc1` explícito.
fn video_compativel(mime: &str, itag: i64, adaptativo: bool) -> bool {
    if !mime.starts_with("video/mp4") {
        return false;
    }
    let c = codec(mime);
    if c.contains("av01")
        || c.contains("vp09")
        || c.contains("vp9")
        || c.contains("hev1")
        || c.contains("hvc1")
    {
        return false;
    }
    if adaptativo {
        c.contains("avc1")
    } else {
        c.contains("avc1") || (c.is_empty() && matches!(itag, 18 | 22))
    }
}

/// Áudio AAC em mp4 (opus/webm não vira `.m4a`).
fn audio_compativel(mime: &str) -> bool {
    mime.starts_with("audio/mp4") && (codec(mime).contains("mp4a") || codec(mime).is_empty())
}

fn opcao_de(formato: &Value, adaptativo: bool) -> Option<OpcaoDownload> {
    let url = texto(formato, "url");
    if url.is_empty() {
        return None; // cipher/sem URL direta: indisponível, declarado
    }
    let mime = texto(formato, "mimeType");
    let itag = numero(formato, "itag");
    let so_audio = mime.starts_with("audio/");
    if so_audio {
        if !audio_compativel(&mime) {
            return None;
        }
    } else if !video_compativel(&mime, itag, adaptativo) {
        return None;
    }
    let altura = numero(formato, "height");
    let fps = numero(formato, "fps");
    let bitrate = numero(formato, "averageBitrate").max(numero(formato, "bitrate"));
    let qualidade = texto(formato, "qualityLabel");
    let rotulo = if so_audio {
        let kbps = bitrate / 1000;
        if kbps > 0 {
            format!("Áudio AAC {kbps} kbps")
        } else {
            "Áudio AAC".to_string()
        }
    } else if !qualidade.is_empty() {
        qualidade
    } else if altura > 0 && fps > 30 {
        format!("{altura}p{fps}")
    } else if altura > 0 {
        format!("{altura}p")
    } else {
        "Vídeo".to_string()
    };
    Some(OpcaoDownload {
        itag,
        rotulo,
        url,
        mime,
        altura,
        largura: numero(formato, "width"),
        fps,
        bitrate,
        so_audio,
        tamanho_bytes: numero(formato, "contentLength"),
        url_audio: String::new(),
    })
}

/// Opções de download da resposta do player, melhor primeiro:
/// vídeo por altura/fps (progressivo ganha do adaptativo na mesma
/// altura+fps), depois áudio por bitrate.
pub fn opcoes_da_resposta(resposta_json: &str) -> Vec<OpcaoDownload> {
    let Ok(raiz) = serde_json::from_str::<Value>(resposta_json) else {
        return Vec::new();
    };
    let Some(streaming) = raiz.get("streamingData") else {
        return Vec::new();
    };
    let mut opcoes: Vec<OpcaoDownload> = Vec::new();
    if let Some(lista) = streaming.get("formats").and_then(Value::as_array) {
        opcoes.extend(lista.iter().filter_map(|f| opcao_de(f, false)));
    }
    if let Some(lista) = streaming.get("adaptiveFormats").and_then(Value::as_array) {
        let adaptativos: Vec<OpcaoDownload> =
            lista.iter().filter_map(|f| opcao_de(f, true)).collect();
        // Melhor áudio por bitrate (tamanho desempata; sem os dois,
        // o primeiro — nunca o último por acidente do max_by_key).
        // Fold first-wins: max_by_key devolveria o ÚLTIMO entre iguais.
        let melhor_audio = adaptativos
            .iter()
            .filter(|o| o.so_audio)
            .fold(None::<&OpcaoDownload>, |melhor, o| match melhor {
                Some(m) if (m.bitrate, m.tamanho_bytes) >= (o.bitrate, o.tamanho_bytes) => Some(m),
                _ => Some(o),
            })
            .cloned();
        for mut video in adaptativos
            .iter()
            .filter(|o| {
                !o.so_audio
                    && o.altura > 0
                    && o.altura
                        .min(if o.largura > 0 { o.largura } else { o.altura })
                        <= 1080
            })
            .cloned()
        {
            if let Some(audio) = &melhor_audio {
                video.url_audio = audio.url.clone();
                video.tamanho_bytes += audio.tamanho_bytes;
                video.rotulo = format!("{} (vídeo+áudio)", video.rotulo);
                opcoes.push(video);
            }
        }
        opcoes.extend(adaptativos.into_iter().filter(|o| o.so_audio));
    }
    opcoes.sort_by(|a, b| {
        a.so_audio
            .cmp(&b.so_audio)
            .then(b.altura.cmp(&a.altura))
            .then(b.fps.cmp(&a.fps))
            .then(b.progressivo().cmp(&a.progressivo()))
            .then(b.bitrate.cmp(&a.bitrate))
            .then(b.tamanho_bytes.cmp(&a.tamanho_bytes))
    });
    // Dedup por (altura, fps) no vídeo e por bitrate no áudio:
    // uma linha por qualidade, progressivo primeiro (B12).
    let mut vistas: Vec<(bool, i64, i64)> = Vec::new();
    opcoes.retain(|o| {
        let chave = if o.so_audio {
            (true, o.bitrate, 0)
        } else {
            (false, o.altura, o.fps)
        };
        if vistas.contains(&chave) {
            false
        } else {
            vistas.push(chave);
            true
        }
    });
    opcoes
}

/// Nome de arquivo seguro a partir do título (regra única, usada
/// pela casca via FFI nos dois caminhos de download — B17).
pub fn nome_arquivo(titulo: &str, so_audio: bool) -> String {
    nome_arquivo_com_extensao(titulo, if so_audio { "m4a" } else { "mp4" })
}

pub fn nome_arquivo_com_extensao(titulo: &str, extensao: &str) -> String {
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
    let base: String = limpo.chars().take(80).collect();
    let base = base.trim().trim_start_matches('.').trim();
    let base = if base.is_empty() { "video" } else { base };
    format!("{base}.{extensao}")
}

/// JSON das opções pra casca montar a folha nativa de qualidade.
pub fn opcoes_json(resposta_json: &str) -> String {
    let itens: Vec<Value> = opcoes_da_resposta(resposta_json)
        .iter()
        .map(|o| {
            serde_json::json!({
                "itag": o.itag, "rotulo": o.rotulo, "url": o.url,
                "mime": o.mime, "altura": o.altura, "fps": o.fps,
                "bitrate": o.bitrate, "extensao": o.extensao(),
                "soAudio": o.so_audio, "tamanhoBytes": o.tamanho_bytes, "urlAudio": o.url_audio
            })
        })
        .collect();
    Value::Array(itens).to_string()
}

/// Diagnóstico honesto quando não há opção utilizável (B18):
/// `serverAbrStreamingUrl` presente NÃO implica ausência de URL
/// direta — só é SABR se nenhuma URL direta existir.
pub fn motivo_sem_opcoes(resposta_json: &str) -> &'static str {
    let Ok(raiz) = serde_json::from_str::<Value>(resposta_json) else {
        return "resposta inválida do player";
    };
    if let Some(status) = raiz
        .pointer("/playabilityStatus/status")
        .and_then(Value::as_str)
    {
        if status != "OK" {
            return "vídeo indisponível para este cliente (login/idade/região)";
        }
    }
    let Some(streaming) = raiz.get("streamingData") else {
        return "sem streamingData (SABR/PO token pode ter barrado)";
    };
    let formatos: Vec<&Value> = ["formats", "adaptiveFormats"]
        .iter()
        .filter_map(|k| streaming.get(k).and_then(Value::as_array))
        .flat_map(|l| l.iter())
        .collect();
    let tem_url = formatos.iter().any(|f| !texto(f, "url").is_empty());
    if tem_url {
        return "só formatos incompatíveis com o iPhone (AV1/VP9/opus)";
    }
    if streaming.get("serverAbrStreamingUrl").is_some() {
        return "SABR sem URL direta";
    }
    if formatos
        .iter()
        .any(|f| f.get("signatureCipher").is_some() || f.get("cipher").is_some())
    {
        "cipher sem decipher"
    } else {
        "sem formato direto"
    }
}

#[cfg(test)]
mod testes {
    use super::*;

    const RESPOSTA: &str = r#"{"streamingData":{"formats":[
      {"itag":18,"url":"https://v/18","mimeType":"video/mp4; codecs=\"avc1.42001E, mp4a.40.2\"","height":360,"fps":30,"qualityLabel":"360p","contentLength":"1000"},
      {"itag":22,"url":"https://v/22","mimeType":"video/mp4; codecs=\"avc1.64001F, mp4a.40.2\"","height":720,"fps":30,"qualityLabel":"720p","contentLength":"2000"}],
     "adaptiveFormats":[
      {"itag":140,"url":"https://v/140","mimeType":"audio/mp4; codecs=\"mp4a.40.2\"","averageBitrate":128000},
      {"itag":139,"url":"https://v/139","mimeType":"audio/mp4; codecs=\"mp4a.40.5\"","averageBitrate":48000},
      {"itag":251,"url":"https://v/251","mimeType":"audio/webm; codecs=\"opus\"","averageBitrate":160000},
      {"itag":136,"url":"https://v/136","mimeType":"video/mp4; codecs=\"avc1.4d401f\"","height":720,"fps":30,"qualityLabel":"720p","contentLength":"3000"},
      {"itag":137,"url":"https://v/137","mimeType":"video/mp4; codecs=\"avc1.640028\"","height":1080,"fps":30,"qualityLabel":"1080p","contentLength":"5000"},
      {"itag":399,"url":"https://v/399","mimeType":"video/mp4; codecs=\"av01.0.12M.08\"","height":1080,"fps":30,"qualityLabel":"1080p","contentLength":"4000"},
      {"itag":248,"url":"https://v/248","mimeType":"video/webm; codecs=\"vp9\"","height":1080,"fps":30,"qualityLabel":"1080p"},
      {"itag":1400,"mimeType":"video/mp4; codecs=\"avc1.640028\"","height":1080,"signatureCipher":"s=abc"}]}}"#;

    #[test]
    fn so_h264_aac_sem_cipher_sem_duplicar_qualidade() {
        let opcoes = opcoes_da_resposta(RESPOSTA);
        // 1080 adaptativo, 720 progressivo (dedup vence 136), 360, áudios 128/48.
        assert_eq!(
            opcoes.iter().map(|o| o.itag).collect::<Vec<_>>(),
            vec![137, 22, 18, 140, 139]
        );
        assert_eq!(opcoes[0].url_audio, "https://v/140"); // melhor AAC, não opus
        assert!(opcoes.iter().all(|o| o.itag != 399 && o.itag != 251));
        assert_eq!(opcoes.last().unwrap().extensao(), "m4a");
    }

    #[test]
    fn melhor_audio_por_bitrate_sem_tamanho() {
        let r = r#"{"streamingData":{"adaptiveFormats":[
          {"itag":140,"url":"https://v/140","mimeType":"audio/mp4; codecs=\"mp4a.40.2\"","averageBitrate":128000},
          {"itag":139,"url":"https://v/139","mimeType":"audio/mp4; codecs=\"mp4a.40.5\"","averageBitrate":48000},
          {"itag":137,"url":"https://v/137","mimeType":"video/mp4; codecs=\"avc1.640028\"","height":1080}]}}"#;
        let opcoes = opcoes_da_resposta(r);
        assert_eq!(opcoes[0].url_audio, "https://v/140");
    }

    #[test]
    fn motivo_sabr_cipher_e_incompativel() {
        assert_eq!(
            motivo_sem_opcoes(r#"{"streamingData":{"serverAbrStreamingUrl":"https://x"}}"#),
            "SABR sem URL direta"
        );
        // SABR presente MAS com URL direta incompatível: não é SABR.
        assert_eq!(
            motivo_sem_opcoes(
                r#"{"streamingData":{"serverAbrStreamingUrl":"https://x","adaptiveFormats":[{"itag":399,"url":"https://v/399","mimeType":"video/mp4; codecs=\"av01.0.12M.08\"","height":1080}]}}"#
            ),
            "só formatos incompatíveis com o iPhone (AV1/VP9/opus)"
        );
        assert_eq!(
            motivo_sem_opcoes(r#"{"playabilityStatus":{"status":"LOGIN_REQUIRED"}}"#),
            "vídeo indisponível para este cliente (login/idade/região)"
        );
    }
    #[test]
    fn nome_seguro() {
        assert_eq!(nome_arquivo("A/B: teste!", false), "A B teste.mp4");
        assert_eq!(nome_arquivo("", true), "video.m4a");
        assert_eq!(nome_arquivo("...oculto", false), "oculto.mp4");
        assert!(nome_arquivo(&"x".repeat(300), false).chars().count() <= 84);
    }
}
