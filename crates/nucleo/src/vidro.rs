//! Tokens de movimento/vidro/miniplayer/timeouts calibrados.
//!
//! Referência liquid-rust 0.2.6 / kit iOS 26-27 (mapa 02/01/2027):
//! transparência 0,5 é o padrão do kit (0 ultra-claro, 1 tingido);
//! preset `clear` publicado: refraction 70, depth 30, dispersion 20,
//! frost 6, splay 20, light 40%; squircle smoothing 60%; limiar
//! adaptativo ~180 pt; springs do modelo Apple em duration/bounce
//! (expandir 0,5/0,2, colapsar 0,35/0,0). Os parâmetros ópticos
//! (refraction/depth/dispersion/frost/splay/light, smoothing,
//! limiar adaptativo, spacing de referência) NÃO têm knob no
//! `glassEffect` do iOS 26+ — quem renderiza é o sistema; aqui
//! eles são tokens documentados/declarados, nunca fingimos
//! refração própria. O que a casca consome de verdade: preset
//! clear como `.clear` + dimming (token 82) nos botões sobre o
//! vídeo do player, e os springs liquid expandir/colapsar na
//! ilha (tokens 74-77, convertidos abaixo). Sem wgpu: WKWebView
//! não entrega textura do backdrop e snapshot por frame seria
//! pesado/lento (provado no mapa).
//!
//! Conversão spring declarada (aproximação, medir no aparelho):
//! `response ≈ duration` e `dampingFraction ≈ 1 - bounce`
//! (bounce 0 = criticamente amortecido, 0,2 ≈ 0,8). Não é a
//! fórmula interna da Apple. Ilha expandir/colapsar usa os
//! tokens liquid via `spring_resposta`/`spring_amortecimento`;
//! aba/player seguem nos tokens response/damping já provados
//! (7-10), sem misturar os dois modelos na mesma animação.
//!
//! Alpha do vidro JS (token 102, 0,72) é outra coisa que a
//! transparência 0,5: é a opacidade CSS do fundo claro da barra
//! de vidro no script-layout, injetada pela casca como
//! `transparenciaJS` (fallback do Safari avulso é o mesmo 0,72).
pub const RAIO_ILHA: f64 = 29.0;
pub const ALTURA_ILHA: f64 = 58.0;
pub const TRANSPARENCIA: f64 = 0.5; // slider iOS 27: 0 claro, 1 tingido
pub const BORDA_OPACIDADE: f64 = 0.35;
pub const SOMBRA_RAIO: f64 = 12.0;
pub const SOMBRA_Y: f64 = 4.0;
/// Escala da ilha recolhida ao rolar (oficial minimiza a barra).
pub const ESCALA_RECOLHIDA: f64 = 0.86;

/// Token saneado: NaN/infinito/fora da faixa nunca chega à casca
/// (Swift desenharia raio/opacidade NaN = ilha sumida — P0 vidro).
/// Código desconhecido é `None`; a fronteira C devolve 0.0.
/// Códigos nomeados em `Nucleo.h` (enum TOKEN_*; 0-6 = vidro antigo).
pub fn token(codigo: i32) -> Option<f64> {
    let (valor, min, max, padrao) = match codigo {
        0 => (RAIO_ILHA, 0.0, 200.0, 29.0),
        1 => (ALTURA_ILHA, 44.0, 200.0, 58.0),
        2 => (TRANSPARENCIA, 0.0, 1.0, 0.5),
        3 => (BORDA_OPACIDADE, 0.0, 1.0, 0.35),
        4 => (SOMBRA_RAIO, 0.0, 100.0, 12.0),
        5 => (SOMBRA_Y, -100.0, 100.0, 4.0),
        6 => (ESCALA_RECOLHIDA, 0.5, 1.0, 0.86),
        // Springs provados (response/dampingFraction do SwiftUI).
        7 => (0.35, 0.05, 2.0, 0.35), // spring ilha/aba/fechar: response
        8 => (0.85, 0.0, 1.5, 0.85),  // spring ilha/aba/fechar: damping
        9 => (0.4, 0.05, 2.0, 0.4),   // spring player: response
        10 => (0.85, 0.0, 1.5, 0.85), // spring player: damping
        11 => (0.25, 0.0, 2.0, 0.25), // duração easeInOut troca de aba
        // Gesto de minimizar (barra nativa e gesto JS no vídeo).
        12 => (90.0, 1.0, 1_000.0, 90.0),   // limiar dy
        13 => (180.0, 1.0, 2_000.0, 180.0), // projeção predictedEnd
        14 => (12.0, 0.0, 200.0, 12.0),     // minimumDistance barra
        15 => (8.0, 0.0, 200.0, 8.0),       // minimumDistance mini
        // Geometria/clamp do miniplayer arrastável.
        16 => (216.0, 44.0, 1_000.0, 216.0), // mini largura
        17 => (128.0, 44.0, 1_000.0, 128.0), // mini altura do vídeo
        18 => (172.0, 44.0, 1_000.0, 172.0), // mini altura do cartão
        19 => (16.0, 0.0, 200.0, 16.0),      // mini raio
        20 => (18.0, 0.0, 200.0, 18.0),      // mini sombra raio
        21 => (6.0, -100.0, 100.0, 6.0),     // mini sombra Y
        22 => (12.0, 0.0, 200.0, 12.0),      // mini margem trailing
        23 => (92.0, 0.0, 400.0, 92.0),      // mini margem bottom
        24 => (240.0, 0.0, 2_000.0, 240.0),  // clamp mini: folga largura
        25 => (320.0, 0.0, 2_000.0, 320.0),  // clamp mini: folga altura
        26 => (40.0, -200.0, 400.0, 40.0),   // clamp mini: y máximo
        // Tetos LRU de abas/webviews vivas.
        27 => (3.0, 1.0, 10.0, 3.0), // teto abas vivas
        28 => (4.0, 1.0, 10.0, 4.0), // teto webviews vivas (player conta)
        29 => (1.0, 0.0, 10.0, 1.0), // inativas além das protegidas c/ player
        // Circuit-breaker OTA.
        30 => (3.0, 1.0, 20.0, 3.0), // aberturas sem saúde antes de bloquear
        31 => (2.0, 1.0, 20.0, 2.0), // falhas seguidas antes de bloquear
        // Timeouts PiP/download/login/OTA (segundos, salvo ms nomeado).
        32 => (800.0, 0.0, 60_000.0, 800.0), // PiP transição (ms, no JS)
        33 => (1.5, 0.0, 60.0, 1.5),         // PiP rechecagem tardia (s)
        34 => (15.0, 0.0, 600.0, 15.0),      // download InnerTube (s)
        35 => (30.0, 0.0, 600.0, 30.0),      // download pedido/arquivo (s)
        36 => (1_800.0, 0.0, 86_400.0, 1_800.0), // download recurso (s)
        37 => (600.0, 0.0, 86_400.0, 600.0), // mux teto (s)
        38 => (200.0, 0.0, 60_000.0, 200.0), // mux polling (ms)
        39 => (3.0, 0.0, 600.0, 3.0),        // login sem resposta (s)
        40 => (0.8, 0.0, 60.0, 0.8),         // tick do relógio (s)
        41 => (3.0, 1.0, 100.0, 3.0),        // ticks por login/diag
        42 => (0.85, 0.0, 1.0, 0.85),        // 1ª carga: progresso some
        43 => (6.0, 0.0, 600.0, 6.0),        // 1ª carga: timeout (s)
        44 => (20.0, 0.0, 600.0, 20.0),      // OTA baixar (s)
        45 => (2_000_000.0, 0.0, 1e9, 2_000_000.0), // OTA teto bytes/arquivo
        46 => (1_000.0, 0.0, 1e6, 1_000.0),  // OTA tamanho mínimo script
        47 => (50.0, 0.0, 1e6, 50.0),        // OTA tamanho mínimo filtros
        48 => (9_999.0, 1.0, 1e6, 9_999.0),  // OTA versão máxima manifesto
        // Vidro na casca (tint/borda/raio/spacing saem do Swift).
        49 => (0.55, 0.0, 1.0, 0.55), // tint escuro (opacidade do preto)
        50 => (0.5, 0.0, 1.0, 0.5),   // tint claro: transparência × fator
        51 => (0.18, 0.0, 1.0, 0.18), // borda fallback escuro
        52 => (0.12, 0.0, 1.0, 0.12), // borda fallback reduzir transparência
        53 => (0.08, 0.0, 1.0, 0.08), // borda fallback claro
        54 => (0.88, 0.0, 1.0, 0.88), // fundo fallback escuro reduzir
        55 => (0.55, 0.0, 1.0, 0.55), // fundo fallback escuro
        56 => (18.0, 0.0, 200.0, 18.0), // raio cápsula chip/botão de vidro
        57 => (8.0, 0.0, 200.0, 8.0), // spacing GlassEffectContainer chips
        58 => (52.0, 44.0, 200.0, 52.0), // círculo ilha recolhida (lado)
        59 => (20.0, 0.0, 100.0, 20.0), // ícone ilha (pt)
        60 => (5.0, 0.0, 100.0, 5.0), // padding ilha
        61 => (24.0, 0.0, 200.0, 24.0), // margem horizontal ilha
        62 => (18.0, 0.0, 200.0, 18.0), // margem bottom ilha (régua oficial)
        63 => (10.0, 0.0, 200.0, 10.0), // sombra círculo escuro raio
        64 => (4.0, 0.0, 200.0, 4.0), // sombra círculo claro raio
        65 => (3.0, -100.0, 100.0, 3.0), // sombra círculo Y
        66 => (0.22, 0.0, 1.0, 0.22), // selecionado escuro opacidade
        67 => (0.08, 0.0, 1.0, 0.08), // selecionado claro opacidade
        // liquid-rust preset clear publicado (documentado; ver topo).
        68 => (70.0, 0.0, 1_000.0, 70.0),   // refraction
        69 => (30.0, 0.0, 1_000.0, 30.0),   // depth
        70 => (20.0, 0.0, 1_000.0, 20.0),   // dispersion
        71 => (6.0, 0.0, 1_000.0, 6.0),     // frost
        72 => (20.0, 0.0, 1_000.0, 20.0),   // splay
        73 => (40.0, 0.0, 100.0, 40.0),     // light (%)
        74 => (0.5, 0.0, 5.0, 0.5),         // spring liquid expandir duration
        75 => (0.2, 0.0, 1.0, 0.2),         // spring liquid expandir bounce
        76 => (0.35, 0.0, 5.0, 0.35),       // spring liquid colapsar duration
        77 => (0.0, 0.0, 1.0, 0.0),         // spring liquid colapsar bounce
        78 => (180.0, 0.0, 2_000.0, 180.0), // limiar adaptativo vidro (pt)
        79 => (0.60, 0.0, 1.0, 0.60),       // squircle smoothing (60%)
        80 => (14.0, 0.0, 200.0, 14.0),     // spacing container referência mín.
        81 => (16.0, 0.0, 200.0, 16.0),     // spacing container referência máx.
        82 => (0.35, 0.0, 1.0, 0.35),       // dimming clear sobre mídia clara
        // Pré-aquecimento / content-blocker / snapshot / fallback SPA.
        83 => (1.5, 0.0, 60.0, 1.5),  // stagger pré-aquecer abas (s)
        84 => (8.0, 0.0, 600.0, 8.0), // espera content-blocker (s)
        85 => (402.0, 44.0, 4_000.0, 402.0), // snapshot largura máxima (pt)
        86 => (0.6, 0.0, 60.0, 0.6),  // fallback SPA mesmo site (s)
        // Vidro fallback JS (blur/saturate) e gesto JS no vídeo.
        87 => (26.0, 0.0, 200.0, 26.0),     // blur fallback (px)
        88 => (190.0, 0.0, 1_000.0, 190.0), // saturate fallback (%)
        89 => (8.0, 0.0, 200.0, 8.0),       // gesto JS: dy mínimo p/ arrastar
        90 => (1.5, 0.0, 100.0, 1.5),       // gesto JS: dy > razão × |dx|
        91 => (5.0, 0.0, 1_000.0, 5.0),     // gesto JS: scrollY máximo no topo
        // Download: margem/progresso/interseção.
        92 => (52_428_800.0, 0.0, 1e12, 52_428_800.0), // margem espaço (50 MiB)
        93 => (0.45, 0.0, 1.0, 0.45),                  // progresso peso vídeo/áudio
        94 => (0.9, 0.0, 1.0, 0.9),                    // progresso início do mux
        95 => (0.5, 0.0, 600.0, 0.5),                  // interseção mínima trilhas (s)
        // Ilha: histerese (a regra em lib.rs lê daqui).
        96 => (40.0, 0.0, 2_000.0, 40.0), // perto do topo sempre expandida
        97 => (60.0, 0.0, 2_000.0, 60.0), // delta acumulado recolhe
        98 => (-30.0, -2_000.0, 0.0, -30.0), // delta acumulado expande
        // Chips/toque.
        99 => (12.0, 0.0, 200.0, 12.0), // padding horizontal linha chips
        100 => (44.0, 0.0, 200.0, 44.0), // altura mínima de toque
        101 => (14.0, 0.0, 200.0, 14.0), // padding horizontal chip
        // Alpha CSS do vidro claro no JS (injetado, ver topo).
        102 => (0.72, 0.0, 1.0, 0.72), // vidro JS: alpha fundo claro
        // Ilha régua oficial (quadro 130s): ~75% da largura, fixa.
        103 => (340.0, 200.0, 600.0, 340.0), // ilha largura máxima
        104 => (58.0, 44.0, 120.0, 58.0),    // ilha recolhida (lado)
        105 => (26.0, 0.0, 100.0, 26.0),     // ícone ilha oficial (sem rótulo)
        _ => return None,
    };
    Some(valor_seguro(valor, min, max, padrao))
}

/// Maior código de token válido (testes de tabela varrem 0..=este).
pub const TOKEN_MAXIMO: i32 = 105;

pub fn valor_seguro(valor: f64, min: f64, max: f64, padrao: f64) -> f64 {
    if valor.is_finite() && min.is_finite() && max.is_finite() && min <= max {
        valor.clamp(min, max)
    } else if padrao.is_finite() {
        padrao
    } else {
        0.0
    }
}

/// Conversão declarada duration/bounce (liquid-rust/Apple) para
/// response/dampingFraction (SwiftUI): aproximação documentada no
/// topo do arquivo, saneada contra NaN/fora de faixa.
pub fn spring_resposta(duracao: f64) -> f64 {
    valor_seguro(duracao, 0.05, 2.0, 0.35)
}
pub fn spring_amortecimento(bounce: f64) -> f64 {
    valor_seguro(1.0 - valor_seguro(bounce, 0.0, 1.0, 0.0), 0.0, 1.5, 1.0)
}

#[cfg(test)]
mod testes {
    use super::*;
    #[test]
    fn tokens_sao_validos() {
        let tokens = [
            RAIO_ILHA,
            ALTURA_ILHA,
            TRANSPARENCIA,
            BORDA_OPACIDADE,
            SOMBRA_RAIO,
            SOMBRA_Y,
        ];
        assert!(tokens.iter().all(|t| t.is_finite() && *t >= 0.0));
        assert_eq!(RAIO_ILHA * 2.0, ALTURA_ILHA);
        assert!((0.0..=1.0).contains(&TRANSPARENCIA));
        assert_eq!(TRANSPARENCIA, 0.5); // padrão do kit liquid-rust
    }

    #[test]
    fn tabela_tokens_completa_e_saneada() {
        for codigo in 0..=TOKEN_MAXIMO {
            let v = token(codigo).unwrap_or_else(|| panic!("codigo {codigo}"));
            assert!(v.is_finite(), "codigo {codigo}");
        }
        assert_eq!(token(TOKEN_MAXIMO + 1), None);
        assert_eq!(token(-1), None);
        // Valores-chave da rodada (limiar/projeção/breaker/liquid).
        assert_eq!(token(12), Some(90.0));
        assert_eq!(token(13), Some(180.0));
        assert_eq!(token(30), Some(3.0));
        assert_eq!(token(68), Some(70.0)); // refraction preset clear
        assert_eq!(token(73), Some(40.0)); // light %
        assert_eq!(token(102), Some(0.72)); // alpha vidro JS injetado
        assert_eq!(valor_seguro(f64::NAN, 0.0, 1.0, 0.5), 0.5);
        assert_eq!(valor_seguro(f64::INFINITY, 0.0, 1.0, 0.5), 0.5);
        assert_eq!(valor_seguro(7.0, 0.0, 1.0, 0.5), 1.0);
        // Conversão spring declarada.
        assert_eq!(spring_resposta(0.5), 0.5);
        assert!((spring_amortecimento(0.2) - 0.8).abs() < 1e-9);
        assert_eq!(spring_amortecimento(0.0), 1.0);
        assert!(spring_resposta(f64::NAN).is_finite());
        assert!(spring_amortecimento(f64::NAN).is_finite());
    }
}
