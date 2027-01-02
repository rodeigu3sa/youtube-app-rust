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

#[derive(Debug, Clone, PartialEq)]
pub struct OpcaoDownload {
    pub itag: i64,
    pub rotulo: String,
    pub url: String,
    pub mime: String,
    pub altura: i64,
    pub largura: i64,
    /// fps pode vir fracionário (29.97/59.94): float, nunca truncado a 0.
    pub fps: f64,
    pub bitrate: i64,
    pub so_audio: bool,
    pub tamanho_bytes: i64,
    pub url_audio: String,
    /// `audioTrack.audioIsDefault`: a trilha original/padrão ganha da
    /// dublagem mesmo com bitrate menor (mux não troca o idioma).
    pub audio_padrao: bool,
    pub nome_trilha: String,
    /// Idioma da trilha (`audioTrack.id` antes do ponto): dedup de
    /// áudio não junta dublagens de idiomas diferentes.
    pub idioma_trilha: String,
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

/// Número que pode vir inteiro, float (`128000.0`, `29.97`) ou texto
/// (`"128000"`, `"29.97"`). NaN/infinito viram 0.
fn numero_f64(v: &Value, chave: &str) -> f64 {
    let bruto = v.get(chave).and_then(|x| {
        x.as_f64()
            .or_else(|| x.as_str().and_then(|t| t.trim().parse::<f64>().ok()))
    });
    match bruto {
        Some(n) if n.is_finite() => n,
        _ => 0.0,
    }
}

fn numero(v: &Value, chave: &str) -> i64 {
    numero_f64(v, chave).round().clamp(0.0, i64::MAX as f64) as i64
}

/// Só URL https com host de verdade e sem credencial embutida:
/// `http://` e `https://user@host` não entram na folha de download.
/// Host com rótulos válidos (alfanuméricos/hífen, TLD alfabético,
/// sem underscore nem rótulo pelado) — `a..b`, `-x.com`, `x_y.com`
/// e porta não numérica ficam fora.
fn url_https_valida(url: &str) -> bool {
    let Some(resto) = url.strip_prefix("https://") else {
        return false;
    };
    if url.chars().any(|c| c.is_control() || c == ' ') {
        return false;
    }
    let autoridade = resto.split(['/', '?', '#']).next().unwrap_or("");
    if autoridade.is_empty() || autoridade.contains('@') {
        return false;
    }
    let (host, porta) = match autoridade.split_once(':') {
        Some((h, p)) => (h, Some(p)),
        None => (autoridade, None),
    };
    // Porta de verdade: 1-65535 (0, 99999 e texto ficam fora).
    if porta.is_some_and(|p| {
        p.is_empty()
            || !p.bytes().all(|b| b.is_ascii_digit())
            || p.parse::<u32>()
                .map_or(true, |n| !(1..=65_535).contains(&n))
    }) {
        return false;
    }
    if host.len() > 253 || !host.contains('.') {
        return false;
    }
    let mut rotulos = host.split('.').peekable();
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

/// Caractere invisível de formatação (categoria Cf + bidi): rótulo
/// com U+202E etc. inverte o texto na folha — filtrado sempre.
fn invisivel(c: char) -> bool {
    c.is_control()
        || matches!(c,
            '\u{00ad}' | '\u{061c}' | '\u{180e}' | '\u{200b}'..='\u{200f}'
            | '\u{202a}'..='\u{202e}' | '\u{2060}'..='\u{2064}'
            | '\u{2066}'..='\u{206f}' | '\u{feff}' | '\u{fff9}'..='\u{fffb}')
}

fn rotulo_limpo(texto: &str, teto: usize) -> String {
    texto
        .chars()
        .filter(|c| !invisivel(*c))
        .take(teto)
        .collect::<String>()
        .trim()
        .to_string()
}

/// Codec declarado no mimeType (`codecs="avc1.640028, mp4a.40.2"`).
fn codec(mime: &str) -> &str {
    mime.split("codecs=")
        .nth(1)
        .map(|r| r.trim().trim_matches('"'))
        .unwrap_or("")
}

/// Tokens de codec declarados (`codecs="avc1.640028, mp4a.40.2"`):
/// token de verdade começa com o prefixo — `xavc1`/`avc1x` não contam.
fn tem_token_codec(mime: &str, prefixo: &str) -> bool {
    codec(mime).split(',').any(|token| {
        let token = token.trim().trim_matches('"');
        token == prefixo
            || token
                .strip_prefix(prefixo)
                .is_some_and(|resto| resto.starts_with('.'))
    })
}

/// Vídeo que o iPhone exporta/decodifica: mp4 H.264 com token
/// `avc1` explícito. Progressivo (áudio+vídeo juntos) exige também
/// token `mp4a`: sem declarar o áudio, pode ser opus disfarçado e
/// o arquivo final não toca — fora da folha.
/// Tipo MIME exato: `video/mp4` seguido de `;`/espaço/fim —
/// `video/mp4x` (ou `audio/mp4x`) não é mp4 e fica fora.
fn mime_exato(mime: &str, tipo: &str) -> bool {
    mime.strip_prefix(tipo)
        .is_some_and(|resto| resto.is_empty() || resto.starts_with([';', ' ', '\t']))
}

fn video_compativel(mime: &str, _itag: i64, adaptativo: bool) -> bool {
    if !mime_exato(mime, "video/mp4") {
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
    tem_token_codec(mime, "avc1") && (adaptativo || tem_token_codec(mime, "mp4a"))
}

/// Áudio AAC em mp4 (opus/webm não vira `.m4a`): token `mp4a`
/// explícito sempre, adaptativo ou não.
fn audio_compativel(mime: &str, _adaptativo: bool) -> bool {
    mime_exato(mime, "audio/mp4") && tem_token_codec(mime, "mp4a")
}

fn opcao_de(formato: &Value, adaptativo: bool) -> Option<OpcaoDownload> {
    let url = texto(formato, "url");
    if !url_https_valida(&url) {
        return None; // cipher/sem URL direta ou não-https: indisponível
    }
    let mime = texto(formato, "mimeType");
    let itag = numero(formato, "itag");
    let so_audio = mime.starts_with("audio/");
    if so_audio {
        if !audio_compativel(&mime, adaptativo) {
            return None;
        }
    } else if !video_compativel(&mime, itag, adaptativo) {
        return None;
    }
    let altura = numero(formato, "height").min(16_384);
    let largura = numero(formato, "width").min(16_384);
    let fps_bruto = numero_f64(formato, "fps");
    let fps = if (0.0..=240.0).contains(&fps_bruto) {
        fps_bruto
    } else {
        0.0
    };
    // averageBitrate é o bitrate real; `bitrate` é pico — média manda.
    let media = numero(formato, "averageBitrate");
    let bitrate = if media > 0 {
        media
    } else {
        numero(formato, "bitrate")
    };
    let trilha = formato.get("audioTrack");
    let audio_padrao = trilha
        .and_then(|t| t.get("audioIsDefault"))
        .and_then(Value::as_bool)
        .unwrap_or(false);
    let nome_trilha = rotulo_limpo(
        &trilha.map(|t| texto(t, "displayName")).unwrap_or_default(),
        40,
    );
    let idioma_trilha = rotulo_limpo(
        trilha
            .map(|t| texto(t, "id"))
            .unwrap_or_default()
            .split('.')
            .next()
            .unwrap_or(""),
        16,
    );
    let qualidade = rotulo_limpo(&texto(formato, "qualityLabel"), 24);
    let rotulo = if so_audio {
        let kbps = (bitrate as f64 / 1000.0).round() as i64;
        let base = if kbps > 0 {
            format!("Áudio AAC {kbps} kbps")
        } else {
            "Áudio AAC".to_string()
        };
        if nome_trilha.is_empty() {
            base
        } else {
            format!("{base} · {nome_trilha}")
        }
    } else if !qualidade.is_empty() {
        qualidade
    } else if altura > 0 && fps > 30.0 {
        format!("{altura}p{}", fps.round() as i64)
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
        largura,
        fps,
        bitrate,
        so_audio,
        tamanho_bytes: numero(formato, "contentLength"),
        url_audio: String::new(),
        audio_padrao,
        nome_trilha,
        idioma_trilha,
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
    // Teto de formatos varridos: resposta gigante/adulterada não
    // vira varredura sem fim (o legítimo tem dezenas).
    const MAX_FORMATOS: usize = 200;
    let mut opcoes: Vec<OpcaoDownload> = Vec::new();
    if let Some(lista) = streaming.get("formats").and_then(Value::as_array) {
        opcoes.extend(
            lista
                .iter()
                .take(MAX_FORMATOS)
                .filter_map(|f| opcao_de(f, false)),
        );
    }
    if let Some(lista) = streaming.get("adaptiveFormats").and_then(Value::as_array) {
        let adaptativos: Vec<OpcaoDownload> = lista
            .iter()
            .take(MAX_FORMATOS)
            .filter_map(|f| opcao_de(f, true))
            .collect();
        // Melhor áudio por bitrate (tamanho desempata; sem os dois,
        // o primeiro — nunca o último por acidente do max_by_key).
        // Fold first-wins: max_by_key devolveria o ÚLTIMO entre iguais.
        // Trilha padrão (original) antes de bitrate: dublagem com
        // bitrate maior não pode virar o áudio do mux em silêncio.
        let melhor_audio = adaptativos
            .iter()
            .filter(|o| o.so_audio)
            .fold(None::<&OpcaoDownload>, |melhor, o| match melhor {
                Some(m)
                    if (m.audio_padrao, m.bitrate, m.tamanho_bytes)
                        >= (o.audio_padrao, o.bitrate, o.tamanho_bytes) =>
                {
                    Some(m)
                }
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
                video.tamanho_bytes = video.tamanho_bytes.saturating_add(audio.tamanho_bytes);
                video.rotulo = format!("{} (vídeo+áudio)", video.rotulo);
                opcoes.push(video);
            }
        }
        opcoes.extend(adaptativos.into_iter().filter(|o| o.so_audio));
    }
    opcoes.sort_by(|a, b| {
        a.so_audio
            .cmp(&b.so_audio)
            .then(b.audio_padrao.cmp(&a.audio_padrao))
            .then(b.altura.cmp(&a.altura))
            .then(b.largura.cmp(&a.largura))
            .then(
                b.fps
                    .partial_cmp(&a.fps)
                    .unwrap_or(std::cmp::Ordering::Equal),
            )
            .then(b.progressivo().cmp(&a.progressivo()))
            .then(b.bitrate.cmp(&a.bitrate))
            .then(b.tamanho_bytes.cmp(&a.tamanho_bytes))
    });
    // Dedup por (altura, largura, fps) no vídeo e por
    // (bitrate, trilha padrão, idioma/nome da trilha) no áudio:
    // dublagem de outro idioma não some atrás da original (B12).
    // HashSet, não busca linear na lista.
    let mut vistas: std::collections::HashSet<(bool, i64, i64, i64, bool, String)> =
        std::collections::HashSet::new();
    opcoes.retain(|o| {
        let chave = if o.so_audio {
            (
                true,
                o.bitrate,
                0,
                0,
                o.audio_padrao,
                format!("{}|{}", o.idioma_trilha, o.nome_trilha),
            )
        } else {
            (
                false,
                o.altura,
                o.largura,
                (o.fps * 100.0).round() as i64,
                false,
                String::new(),
            )
        };
        vistas.insert(chave)
    });
    opcoes.truncate(64);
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
                "mime": o.mime, "altura": o.altura, "largura": o.largura, "fps": o.fps,
                "bitrate": o.bitrate, "extensao": o.extensao(),
                "soAudio": o.so_audio, "tamanhoBytes": o.tamanho_bytes, "urlAudio": o.url_audio,
                "audioPadrao": o.audio_padrao, "nomeTrilha": o.nome_trilha,
                "idiomaTrilha": o.idioma_trilha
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
    let tem_url = formatos.iter().any(|f| url_https_valida(&texto(f, "url")));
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
      {"itag":18,"url":"https://v.example.com/18","mimeType":"video/mp4; codecs=\"avc1.42001E, mp4a.40.2\"","height":360,"fps":30,"qualityLabel":"360p","contentLength":"1000"},
      {"itag":22,"url":"https://v.example.com/22","mimeType":"video/mp4; codecs=\"avc1.64001F, mp4a.40.2\"","height":720,"fps":30,"qualityLabel":"720p","contentLength":"2000"}],
     "adaptiveFormats":[
      {"itag":140,"url":"https://v.example.com/140","mimeType":"audio/mp4; codecs=\"mp4a.40.2\"","averageBitrate":128000},
      {"itag":139,"url":"https://v.example.com/139","mimeType":"audio/mp4; codecs=\"mp4a.40.5\"","averageBitrate":48000},
      {"itag":251,"url":"https://v.example.com/251","mimeType":"audio/webm; codecs=\"opus\"","averageBitrate":160000},
      {"itag":136,"url":"https://v.example.com/136","mimeType":"video/mp4; codecs=\"avc1.4d401f\"","height":720,"fps":30,"qualityLabel":"720p","contentLength":"3000"},
      {"itag":137,"url":"https://v.example.com/137","mimeType":"video/mp4; codecs=\"avc1.640028\"","height":1080,"fps":30,"qualityLabel":"1080p","contentLength":"5000"},
      {"itag":399,"url":"https://v.example.com/399","mimeType":"video/mp4; codecs=\"av01.0.12M.08\"","height":1080,"fps":30,"qualityLabel":"1080p","contentLength":"4000"},
      {"itag":248,"url":"https://v.example.com/248","mimeType":"video/webm; codecs=\"vp9\"","height":1080,"fps":30,"qualityLabel":"1080p"},
      {"itag":1400,"mimeType":"video/mp4; codecs=\"avc1.640028\"","height":1080,"signatureCipher":"s=abc"}]}}"#;

    #[test]
    fn so_h264_aac_sem_cipher_sem_duplicar_qualidade() {
        let opcoes = opcoes_da_resposta(RESPOSTA);
        // 1080 adaptativo, 720 progressivo (dedup vence 136), 360, áudios 128/48.
        assert_eq!(
            opcoes.iter().map(|o| o.itag).collect::<Vec<_>>(),
            vec![137, 22, 18, 140, 139]
        );
        assert_eq!(opcoes[0].url_audio, "https://v.example.com/140"); // melhor AAC, não opus
        assert!(opcoes.iter().all(|o| o.itag != 399 && o.itag != 251));
        assert_eq!(opcoes.last().unwrap().extensao(), "m4a");
    }

    #[test]
    fn melhor_audio_por_bitrate_sem_tamanho() {
        let r = r#"{"streamingData":{"adaptiveFormats":[
          {"itag":140,"url":"https://v.example.com/140","mimeType":"audio/mp4; codecs=\"mp4a.40.2\"","averageBitrate":128000},
          {"itag":139,"url":"https://v.example.com/139","mimeType":"audio/mp4; codecs=\"mp4a.40.5\"","averageBitrate":48000},
          {"itag":137,"url":"https://v.example.com/137","mimeType":"video/mp4; codecs=\"avc1.640028\"","height":1080}]}}"#;
        let opcoes = opcoes_da_resposta(r);
        assert_eq!(opcoes[0].url_audio, "https://v.example.com/140");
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
                r#"{"streamingData":{"serverAbrStreamingUrl":"https://x","adaptiveFormats":[{"itag":399,"url":"https://v.example.com/399","mimeType":"video/mp4; codecs=\"av01.0.12M.08\"","height":1080}]}}"#
            ),
            "só formatos incompatíveis com o iPhone (AV1/VP9/opus)"
        );
        assert_eq!(
            motivo_sem_opcoes(r#"{"playabilityStatus":{"status":"LOGIN_REQUIRED"}}"#),
            "vídeo indisponível para este cliente (login/idade/região)"
        );
    }
    #[test]
    fn host_rotulos_codec_token_e_bidi() {
        assert!(url_https_valida("https://rr1---sn.googlevideo.com/v"));
        assert!(!url_https_valida("https://a..b.com/v"));
        assert!(!url_https_valida("https://-x.example.com/v"));
        assert!(!url_https_valida("https://x_y.example.com/v"));
        assert!(!url_https_valida("https://example.com:abc/v"));
        assert!(!url_https_valida("https://example.com:0/v"));
        assert!(!url_https_valida("https://example.com:99999/v"));
        assert!(url_https_valida("https://example.com:443/v"));
        // mime mp4x não é mp4 (vídeo nem áudio).
        assert!(!video_compativel(
            "video/mp4x; codecs=\"avc1.640028, mp4a.40.2\"",
            18,
            false
        ));
        assert!(!audio_compativel("audio/mp4x; codecs=\"mp4a.40.2\"", true));
        assert!(video_compativel(
            "video/mp4; codecs=\"avc1.640028, mp4a.40.2\"",
            18,
            false
        ));
        assert!(!url_https_valida("https://example.c/v"));
        // Progressivo sem mp4a declarado fora; token falso fora.
        let r = r#"{"streamingData":{"formats":[
          {"itag":18,"url":"https://v.example.com/18","mimeType":"video/mp4; codecs=\"avc1.42001E\"","height":360},
          {"itag":22,"url":"https://v.example.com/22","mimeType":"video/mp4","height":720},
          {"itag":59,"url":"https://v.example.com/59","mimeType":"video/mp4; codecs=\"xavc1.1, mp4a.40.2\"","height":480},
          {"itag":37,"url":"https://v.example.com/37","mimeType":"video/mp4; codecs=\"avc1.640028, mp4a.40.2\"","height":1080,"qualityLabel":"1080p\u202e"}],
         "adaptiveFormats":[
          {"itag":140,"url":"https://v.example.com/pt","mimeType":"audio/mp4; codecs=\"mp4a.40.2\"","averageBitrate":128000,"audioTrack":{"id":"pt-BR.4","displayName":"Português","audioIsDefault":true}},
          {"itag":141,"url":"https://v.example.com/en","mimeType":"audio/mp4; codecs=\"mp4a.40.2\"","averageBitrate":128000,"audioTrack":{"id":"en.4","displayName":"English","audioIsDefault":false}}]}}"#;
        let opcoes = opcoes_da_resposta(r);
        // Só 37 + os dois áudios de idiomas diferentes (dedup não junta).
        assert_eq!(
            opcoes.iter().map(|o| o.itag).collect::<Vec<_>>(),
            vec![37, 140, 141]
        );
        assert!(
            !opcoes[0].rotulo.contains('\u{202e}'),
            "{}",
            opcoes[0].rotulo
        );
        assert_eq!(opcoes[1].idioma_trilha, "pt-BR");
    }

    #[test]
    fn nome_seguro() {
        assert_eq!(nome_arquivo("A/B: teste!", false), "A B teste.mp4");
        assert_eq!(nome_arquivo("", true), "video.m4a");
        assert_eq!(nome_arquivo("...oculto", false), "oculto.mp4");
        assert!(nome_arquivo(&"x".repeat(300), false).chars().count() <= 84);
    }

    #[test]
    fn float_https_largura_e_trilha_padrao() {
        let r = r#"{"streamingData":{"adaptiveFormats":[
          {"itag":2510,"url":"http://v.example.com/dub","mimeType":"audio/mp4; codecs=\"mp4a.40.2\"","averageBitrate":192000.0,"audioTrack":{"displayName":"Inglês (dublado)","audioIsDefault":false}},
          {"itag":140,"url":"https://v.example.com/orig","mimeType":"audio/mp4; codecs=\"mp4a.40.2\"","averageBitrate":"128000.5","audioTrack":{"displayName":"Português (original)","audioIsDefault":true}},
          {"itag":137,"url":"https://v.example.com/137","mimeType":"video/mp4; codecs=\"avc1.640028\"","height":1080,"width":1920,"fps":59.94,"bitrate":9000000,"averageBitrate":4500000.0},
          {"itag":999,"url":"https://user@v.example.com/x","mimeType":"video/mp4; codecs=\"avc1.640028\"","height":720,"width":1280,"fps":30}
        ]}}"#;
        let opcoes = opcoes_da_resposta(r);
        // http e URL com credencial fora; vídeo usa a trilha padrão.
        assert_eq!(
            opcoes.iter().map(|o| o.itag).collect::<Vec<_>>(),
            vec![137, 140]
        );
        assert_eq!(opcoes[0].url_audio, "https://v.example.com/orig");
        assert_eq!(opcoes[0].largura, 1920);
        assert!((opcoes[0].fps - 59.94).abs() < 0.001);
        assert_eq!(opcoes[0].bitrate, 4_500_000); // média, não pico
        assert!(opcoes[1].audio_padrao);
        assert!(opcoes[1].rotulo.contains("Português (original)"));
        let json = opcoes_json(r);
        assert!(json.contains("\"largura\":1920"), "{json}");
        assert!(json.contains("\"audioPadrao\":true"), "{json}");
        assert!(json.contains("\"idiomaTrilha\""), "{json}");
    }
}
