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

/// Tokens Liquid Glass do núcleo (códigos nomeados, sem mágica).
enum {
    VIDRO_RAIO_ILHA = 0,
    VIDRO_ALTURA_ILHA = 1,
    VIDRO_TRANSPARENCIA = 2,
    VIDRO_BORDA_OPACIDADE = 3,
    VIDRO_SOMBRA_RAIO = 4,
    VIDRO_SOMBRA_Y = 5,
    VIDRO_ESCALA_RECOLHIDA = 6
};
double jaci_vidro(int32_t codigo);

/// Aba viva: 0 início, 1 shorts, 2 music, 3 você, 4 player/outra.
int32_t jaci_aba_url(const char *host, const char *caminho);
/// 1 se a linha de chips aparece (só Home).
int32_t jaci_mostrar_chips(int32_t aba, int32_t rota);
/// 1 se a ilha recolhe dada a rolagem acumulada.
int32_t jaci_ilha_recolhe(double deslocamento, double delta_acumulado,
                          int32_t recolhida_atual);

#ifdef __cplusplus
}
#endif

#endif
