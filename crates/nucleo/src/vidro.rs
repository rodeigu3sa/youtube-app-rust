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
}
