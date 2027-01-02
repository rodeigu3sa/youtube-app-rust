// Fronteira única casca Swift <-> núcleo Rust (crates/nucleo).
// Regra mora no Rust; aqui só as declarações.
#ifndef NUCLEO_H
#define NUCLEO_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Código da rota: 0 início, 1 shorts, 2 assistir, 3 busca, 4 você,
/// 5 inscrições, 6 notificações, 7 podcasts, 8 canal, 9 music,
/// 10 outra.
int32_t jaci_rota(const char *caminho);
/// Rota com host (a casca usa esta: /watch no Music é music).
int32_t jaci_rota_url(const char *host, const char *caminho);

/// 1 se o host é de anúncio/rastreio e deve ser bloqueado.
int32_t jaci_deve_bloquear(const char *host);

/// Script de layout embutido (UTF-8). Ponteiro estático, não liberar.
const uint8_t *jaci_script_layout(size_t *tamanho);

/// Script de player embutido (UTF-8). Ponteiro estático, não liberar.
const uint8_t *jaci_script_player(size_t *tamanho);

/// Regras content blocker WebKit (JSON). Copiar e liberar com
/// jaci_liberar_texto.
uint8_t *jaci_regras_webkit(size_t *tamanho);
void jaci_liberar_texto(uint8_t *ponteiro, size_t tamanho);

/// Opções de download (JSON) da resposta do player. Liberar com
/// jaci_liberar_texto.
uint8_t *jaci_download_opcoes(const char *resposta, size_t *tamanho);
/// Nome de arquivo seguro do título. Liberar com jaci_liberar_texto.
uint8_t *jaci_nome_arquivo(const char *titulo, int32_t so_audio, size_t *tamanho);
/// Motivo honesto de não haver download. Liberar com jaci_liberar_texto.
uint8_t *jaci_motivo_sem_opcoes(const char *resposta, size_t *tamanho);
/// Filtros OTA alimentam também o motor adblock-rust.
int32_t jaci_definir_filtros(const char *filtros);

/// 1 se o manifesto OTA baixado tem assinatura Ed25519 válida.
int32_t jaci_ota_valido(const char *manifesto, const char *assinatura_hex);
const char *jaci_url_ota(void);

int32_t jaci_deve_bloquear_url(const char *url, const char *origem);
uint8_t *jaci_regras_webkit_de(const char *filtros, size_t *tamanho);

/// URL inicial e user-agent, strings C estáticas.
const char *jaci_url_inicial(void);
const char *jaci_user_agent(void);

/// Tokens do núcleo (códigos nomeados, sem mágica): movimento,
/// vidro, miniplayer, springs, limiares, tetos LRU, breaker OTA,
/// timeouts PiP/download/login, liquid-rust (ópticos do preset
/// clear documentados — refraction/depth/dispersion/frost/splay/
/// light sem knob no glassEffect; dimming e springs expandir/
/// colapsar consumidos pela casca, ver vidro.rs), chips/toque e
/// alpha do vidro JS injetado no script-layout.
/// 0-6 são os tokens de vidro originais (jaci_vidro = jaci_token).
enum {
    TOKEN_VIDRO_RAIO_ILHA = 0,
    TOKEN_VIDRO_ALTURA_ILHA = 1,
    TOKEN_VIDRO_TRANSPARENCIA = 2,
    TOKEN_VIDRO_BORDA_OPACIDADE = 3,
    TOKEN_VIDRO_SOMBRA_RAIO = 4,
    TOKEN_VIDRO_SOMBRA_Y = 5,
    TOKEN_VIDRO_ESCALA_RECOLHIDA = 6,
    TOKEN_SPRING_ILHA_RESPOSTA = 7,
    TOKEN_SPRING_ILHA_AMORTECIMENTO = 8,
    TOKEN_SPRING_PLAYER_RESPOSTA = 9,
    TOKEN_SPRING_PLAYER_AMORTECIMENTO = 10,
    TOKEN_DURACAO_TROCA_ABA = 11,
    TOKEN_GESTO_LIMIAR_DY = 12,
    TOKEN_GESTO_PROJECAO = 13,
    TOKEN_GESTO_DISTANCIA_BARRA = 14,
    TOKEN_GESTO_DISTANCIA_MINI = 15,
    TOKEN_MINI_LARGURA = 16,
    TOKEN_MINI_ALTURA_VIDEO = 17,
    TOKEN_MINI_ALTURA_CARTAO = 18,
    TOKEN_MINI_RAIO = 19,
    TOKEN_MINI_SOMBRA_RAIO = 20,
    TOKEN_MINI_SOMBRA_Y = 21,
    TOKEN_MINI_MARGEM_TRAILING = 22,
    TOKEN_MINI_MARGEM_BOTTOM = 23,
    TOKEN_MINI_CLAMP_FOLGA_LARGURA = 24,
    TOKEN_MINI_CLAMP_FOLGA_ALTURA = 25,
    TOKEN_MINI_CLAMP_Y_MAX = 26,
    TOKEN_CACHE_TETO_ABAS = 27,
    TOKEN_CACHE_TETO_WEBS = 28,
    TOKEN_CACHE_MAX_INATIVAS_PLAYER = 29,
    TOKEN_OTA_BREAKER_ABERTURAS = 30,
    TOKEN_OTA_BREAKER_FALHAS = 31,
    TOKEN_TIMEOUT_PIP_TRANSICAO_MS = 32,
    TOKEN_TIMEOUT_PIP_TARDIO_S = 33,
    TOKEN_TIMEOUT_DOWNLOAD_INNERTUBE_S = 34,
    TOKEN_TIMEOUT_DOWNLOAD_PEDIDO_S = 35,
    TOKEN_TIMEOUT_DOWNLOAD_RECURSO_S = 36,
    TOKEN_TIMEOUT_MUX_S = 37,
    TOKEN_MUX_POLLING_MS = 38,
    TOKEN_TIMEOUT_LOGIN_S = 39,
    TOKEN_RELOGIO_TICK_S = 40,
    TOKEN_RELOGIO_TICKS_LOGIN = 41,
    TOKEN_PRIMEIRA_CARGA_PROGRESSO = 42,
    TOKEN_PRIMEIRA_CARGA_TIMEOUT_S = 43,
    TOKEN_TIMEOUT_OTA_BAIXAR_S = 44,
    TOKEN_OTA_TETO_BYTES = 45,
    TOKEN_OTA_MINIMO_SCRIPT = 46,
    TOKEN_OTA_MINIMO_FILTROS = 47,
    TOKEN_OTA_VERSAO_MAXIMA = 48,
    TOKEN_VIDRO_TINT_ESCURO = 49,
    TOKEN_VIDRO_TINT_CLARO_FATOR = 50,
    TOKEN_VIDRO_BORDA_FALLBACK_ESCURO = 51,
    TOKEN_VIDRO_BORDA_FALLBACK_REDUZIR = 52,
    TOKEN_VIDRO_BORDA_FALLBACK_CLARO = 53,
    TOKEN_VIDRO_FUNDO_FALLBACK_ESCURO_REDUZIR = 54,
    TOKEN_VIDRO_FUNDO_FALLBACK_ESCURO = 55,
    TOKEN_VIDRO_RAIO_CAPSULA = 56,
    TOKEN_VIDRO_SPACING_CONTAINER = 57,
    TOKEN_ILHA_CIRCULO_LADO = 58,
    TOKEN_ILHA_ICONE = 59,
    TOKEN_ILHA_PADDING = 60,
    TOKEN_ILHA_MARGEM_HORIZONTAL = 61,
    TOKEN_ILHA_MARGEM_BOTTOM = 62,
    TOKEN_ILHA_SOMBRA_CIRCULO_ESCURO = 63,
    TOKEN_ILHA_SOMBRA_CIRCULO_CLARO = 64,
    TOKEN_ILHA_SOMBRA_CIRCULO_Y = 65,
    TOKEN_ILHA_SELECIONADO_ESCURO = 66,
    TOKEN_ILHA_SELECIONADO_CLARO = 67,
    TOKEN_LIQUID_CLEAR_REFRACTION = 68,
    TOKEN_LIQUID_CLEAR_DEPTH = 69,
    TOKEN_LIQUID_CLEAR_DISPERSION = 70,
    TOKEN_LIQUID_CLEAR_FROST = 71,
    TOKEN_LIQUID_CLEAR_SPLAY = 72,
    TOKEN_LIQUID_CLEAR_LIGHT = 73,
    TOKEN_LIQUID_SPRING_EXPANDIR_DURACAO = 74,
    TOKEN_LIQUID_SPRING_EXPANDIR_BOUNCE = 75,
    TOKEN_LIQUID_SPRING_COLAPSAR_DURACAO = 76,
    TOKEN_LIQUID_SPRING_COLAPSAR_BOUNCE = 77,
    TOKEN_LIQUID_LIMIAR_ADAPTATIVO_PT = 78,
    TOKEN_LIQUID_SQUIRCLE_SMOOTHING = 79,
    TOKEN_LIQUID_SPACING_REF_MIN = 80,
    TOKEN_LIQUID_SPACING_REF_MAX = 81,
    TOKEN_LIQUID_CLEAR_DIMMING = 82,
    TOKEN_PREAQUECER_STAGGER_S = 83,
    TOKEN_CONTENT_BLOCKER_ESPERA_S = 84,
    TOKEN_SNAPSHOT_LARGURA_MAXIMA = 85,
    TOKEN_FALLBACK_SPA_S = 86,
    TOKEN_VIDRO_BLUR_FALLBACK = 87,
    TOKEN_VIDRO_SATURATE_FALLBACK = 88,
    TOKEN_GESTO_JS_DY_MINIMO = 89,
    TOKEN_GESTO_JS_RAZAO_VERTICAL = 90,
    TOKEN_GESTO_JS_SCROLL_TOPO = 91,
    TOKEN_DOWNLOAD_MARGEM_ESPACO = 92,
    TOKEN_DOWNLOAD_PROGRESSO_PESO = 93,
    TOKEN_DOWNLOAD_PROGRESSO_MUX_INICIO = 94,
    TOKEN_MUX_INTERSECAO_MINIMA_S = 95,
    TOKEN_ILHA_TOPO = 96,
    TOKEN_ILHA_DELTA_RECOLHE = 97,
    TOKEN_ILHA_DELTA_EXPANDE = 98,
    TOKEN_CHIPS_PADDING_HORIZONTAL = 99,
    TOKEN_TOQUE_ALTURA_MINIMA = 100,
    TOKEN_CHIP_PADDING_HORIZONTAL = 101,
    TOKEN_VIDRO_ALPHA_JS = 102,
    TOKEN_ILHA_LARGURA_MAXIMA = 103,
    TOKEN_ILHA_RECOLHIDA_LADO = 104,
    TOKEN_ILHA_ICONE_OFICIAL = 105
};
/// Aliases antigos de vidro (mesmos códigos).
enum {
    VIDRO_RAIO_ILHA = TOKEN_VIDRO_RAIO_ILHA,
    VIDRO_ALTURA_ILHA = TOKEN_VIDRO_ALTURA_ILHA,
    VIDRO_TRANSPARENCIA = TOKEN_VIDRO_TRANSPARENCIA,
    VIDRO_BORDA_OPACIDADE = TOKEN_VIDRO_BORDA_OPACIDADE,
    VIDRO_SOMBRA_RAIO = TOKEN_VIDRO_SOMBRA_RAIO,
    VIDRO_SOMBRA_Y = TOKEN_VIDRO_SOMBRA_Y,
    VIDRO_ESCALA_RECOLHIDA = TOKEN_VIDRO_ESCALA_RECOLHIDA
};
double jaci_token(int32_t codigo);
double jaci_vidro(int32_t codigo);
/// Conversão declarada spring duration/bounce (liquid-rust) para
/// response/dampingFraction (SwiftUI); aproximação em vidro.rs.
double jaci_spring_resposta(double duracao);
double jaci_spring_amortecimento(double bounce);

/// Decisões puras da rodada 2 (regra no Rust, casca executa).
int32_t jaci_gesto_minimiza(double dy, double projecao, int32_t cancelado);
double jaci_clamp_eixo(double valor, double minimo, double maximo);
void jaci_mini_clamp(double x, double y, double largura, double altura,
                     double *saida_x, double *saida_y);
int32_t jaci_cache_precisa_despejar(int32_t abas_vivas, int32_t webs_vivas,
                                    int32_t nova_eh_aba, int32_t nova_eh_player,
                                    int32_t inativas_alem_protegidas);
/// Vítima LRU (ordem de uso codificada); -1 = ninguém despejável.
int32_t jaci_cache_vitima(const int32_t *ordem, size_t quantidade,
                          int32_t ativa, int32_t nascendo);
/// OTA: 0 recusar, 1 instalar nova, 2 reparar mesma.
int32_t jaci_ota_decisao(int32_t versao_manifesto, int32_t versao_instalada,
                         int32_t versao_embutida, int32_t bloqueada,
                         int32_t precisa_reparo);
/// Breaker: bloqueia após 3 aberturas sem saúde (3ª ainda usa)
/// ou 2 falhas seguidas.
int32_t jaci_ota_breaker_bloqueia(int32_t tentativas_incluindo_atual,
                                  int32_t falhas_seguidas);
/// Pacote local: 0 embutido, 1 instalada, 2 anterior, 3 legado.
int32_t jaci_ota_escolher_pacote(int32_t instalada, int32_t anterior,
                                 int32_t embutida, int32_t instalada_bloqueada,
                                 int32_t instalada_completa,
                                 int32_t anterior_bloqueada,
                                 int32_t anterior_completa,
                                 int32_t legado_completo);
int32_t jaci_versao_embutida(void);
/// SHA-256 hex (liberar com jaci_liberar_texto).
uint8_t *jaci_hash_hex(const char *texto, size_t *tamanho);
/// Chip ativo: -1 nenhum, 0 Início, 1 Inscrições, 2 Música,
/// 3 Ao vivo, 4 Podcasts, 5 Mais (normalizado no Rust).
int32_t jaci_chip_ativo(const char *host, const char *caminho,
                        const char *query);
/// 1 se fica dentro do app (login/reCAPTCHA/youtu.be inclusos).
int32_t jaci_dentro_do_app(const char *host, const char *caminho);
/// 1 se host YouTube de verdade (Music fora se permitir_music=0).
int32_t jaci_host_youtube(const char *host, int32_t permitir_music);

/// Aba viva: 0 início, 1 shorts, 2 music, 3 você, 4 player/outra.
int32_t jaci_aba_url(const char *host, const char *caminho);
/// 1 se a linha de chips aparece (só Home).
int32_t jaci_mostrar_chips(int32_t aba, int32_t rota);
/// 1 se a ilha recolhe dada a rolagem acumulada.
int32_t jaci_ilha_recolhe(double deslocamento, double delta_acumulado,
                          int32_t recolhida_atual);
/// Busca nativa: sugestões parseadas (uma por linha) e URL de
/// resultados escapada, regra no Rust. Liberar com jaci_liberar_texto.
uint8_t *jaci_sugestoes_busca(const char *bruto, size_t *tamanho);
uint8_t *jaci_url_busca(const char *termo, size_t *tamanho);

#ifdef __cplusplus
}
#endif

#endif
