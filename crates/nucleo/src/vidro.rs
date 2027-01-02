//! Tokens Liquid Glass calibrados (referência liquid-rust/iOS 26-27):
//! regra e parâmetros moram no Rust; casca só desenha com glassEffect
//! nativo (iOS 26+) ou material (fallback). Sem wgpu: WKWebView não
//! entrega textura do backdrop, snapshot por frame seria pesado/lento.
pub const RAIO_ILHA: f64 = 31.0;
pub const ALTURA_ILHA: f64 = 62.0;
pub const TRANSPARENCIA: f64 = 0.5; // slider iOS 27: 0 claro, 1 tingido
pub const BORDA_OPACIDADE: f64 = 0.35;
pub const SOMBRA_RAIO: f64 = 12.0;
pub const SOMBRA_Y: f64 = 4.0;
/// Escala da ilha recolhida ao rolar (oficial minimiza a barra).
pub const ESCALA_RECOLHIDA: f64 = 0.86;

/// Token saneado: NaN/infinito/fora da faixa nunca chega à casca
/// (Swift desenharia raio/opacidade NaN = ilha sumida — P0 vidro).
/// Código desconhecido é `None`; a fronteira C devolve 0.0.
pub fn token(codigo: i32) -> Option<f64> {
    let (valor, min, max, padrao) = match codigo {
        0 => (RAIO_ILHA, 0.0, 200.0, 31.0),
        1 => (ALTURA_ILHA, 44.0, 200.0, 62.0),
        2 => (TRANSPARENCIA, 0.0, 1.0, 0.5),
        3 => (BORDA_OPACIDADE, 0.0, 1.0, 0.35),
        4 => (SOMBRA_RAIO, 0.0, 100.0, 12.0),
        5 => (SOMBRA_Y, -100.0, 100.0, 4.0),
        6 => (ESCALA_RECOLHIDA, 0.5, 1.0, 0.86),
        _ => return None,
    };
    Some(valor_seguro(valor, min, max, padrao))
}

pub fn valor_seguro(valor: f64, min: f64, max: f64, padrao: f64) -> f64 {
    if valor.is_finite() {
        valor.clamp(min, max)
    } else {
        padrao
    }
}
#[cfg(test)]
mod testes {
    use super::*;
    #[test]
    fn tokens_sao_validos() {
        // Todos os 6 tokens em faixa sã (B57), raio = metade da altura.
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
        assert!((0.0..=1.0).contains(&BORDA_OPACIDADE));
        assert!(tokens[1] >= 44.0);
    }

    #[test]
    fn token_nunca_nan() {
        for codigo in 0..7 {
            let v = token(codigo).unwrap();
            assert!(v.is_finite(), "codigo {codigo}");
        }
        assert_eq!(token(99), None);
        assert_eq!(token(-1), None);
        assert_eq!(valor_seguro(f64::NAN, 0.0, 1.0, 0.5), 0.5);
        assert_eq!(valor_seguro(f64::INFINITY, 0.0, 1.0, 0.5), 0.5);
        assert_eq!(valor_seguro(7.0, 0.0, 1.0, 0.5), 1.0);
    }
}
