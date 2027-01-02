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
/// 5 inscrições, 6 notificações, 7 podcasts, 8 canal, 9 outra.
int32_t jaci_rota(const char *caminho);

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

/// 1 se o manifesto OTA baixado tem assinatura Ed25519 válida.
int32_t jaci_ota_valido(const char *manifesto, const char *assinatura_hex);
const char *jaci_url_ota(void);

int32_t jaci_deve_bloquear_url(const char *url, const char *origem);
uint8_t *jaci_regras_webkit_de(const char *filtros, size_t *tamanho);

/// URL inicial e user-agent, strings C estáticas.
const char *jaci_url_inicial(void);
const char *jaci_user_agent(void);
double jaci_vidro(int32_t codigo);

#ifdef __cplusplus
}
#endif

#endif
