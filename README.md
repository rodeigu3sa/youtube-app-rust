# YouTube do Anderson — app próprio em Rust

App iOS próprio: janela sem barra de navegador, layout idêntico ao app
do YouTube (scripts embutidos = pacote OTA v18), Shorts mantido,
bloqueio de anúncio/rastreio, Music/Você em abas vivas, miniplayer
arrastável, PiP e download nativo.

## Arquitetura (regra do Anderson: Rust desde a v1)

- `crates/nucleo` — **núcleo Rust**: rota/aba/chip, bloqueio
  (adblock-rust + regras WebKit), download (formatos/nome/motivo),
  OTA (assinatura Ed25519, decisão instalar/reparar, circuit-breaker,
  escolha do pacote, hash), tokens de movimento/vidro/miniplayer/
  spring/timeouts e decisões puras (gesto que minimiza, clamp do
  mini, teto/proteção/vítima do LRU, dentro-do-app). 29 testes.
- `app/YouTubeDoAnderson` — **casca Swift**: SwiftUI/WKWebView/
  AVFoundation/FileManager/URLSession (desenho, toque,
  acessibilidade e IO de plataforma) executando as decisões e
  tokens do núcleo. Máquinas de estado de player/PiP/login/download
  ainda moram aqui (ver mapa abaixo — não fingimos o contrário).
- `script-layout.js`/`script-player.js` — JS injetado na página
  (CSS/DOM/player). Consome config de tokens especificada pelo Rust
  (`window.__jaciConfig`); o resto da regra JS é executor na página,
  declarado no mapa.
- Fronteira única tipada: `Nucleo.h` (37 funções `jaci_*`, enum de
  102 tokens `TOKEN_*`). Sem UniFFI, sem dependência nova.
- Vidro: `glassEffect` nativo do iOS 26+ (`.regular`/`.clear`,
  `.interactive()`, tint/borda/raio/spacing dos tokens Rust);
  fallback material antes. Parâmetros liquid-rust publicados
  (transparência 0,5, preset clear refraction/depth/dispersion/
  frost/splay/light, springs duration/bounce com conversão
  declarada) são tokens documentados em `vidro.rs` — não têm knob
  no `glassEffect` e não fingimos refração própria. Sem wgpu:
  WKWebView não entrega textura do backdrop (snapshot por frame
  seria pesado/lento; prova no mapa de 02/01/2027).

## Mapa medido Rust/casca (02/01/2027, rodada 2)

Método: linhas de código de produção (não-vazias/não-comentário;
testes Rust fora; JS embutido conta uma vez, cópia em `ota/` é
idêntica por hash e não conta em dobro; `Nucleo.h` fora do total).

| Camada | Linhas de código | Participação |
|---|---:|---:|
| Rust núcleo (produção, sem testes) | ~1.542 | **~29%** |
| Swift casca | ~2.696 | ~50% |
| JS injetado | ~1.117 | ~21% |

Linha não é regra: SwiftUI/CSS inflam a casca legitimamente.
Estimativa por inventário da **regra/estado/token/movimento**:
**~40% executável no Rust (faixa honesta 38–45%)**, contra ~32%
antes desta rodada. O que ainda é regra fora do Rust, declarado:
máquinas de estado do player/PiP/login/folhas e clientes InnerTube
em Swift; qualidade/SponsorBlock/scroll SPA e CSS/DOM em JS.
Meta continua: perto de 100% *da regra* no núcleo, casca só
desenho/toque/acessibilidade/IO — 100% das linhas em Rust é
impossível sem reescrever SwiftUI/WebKit e não é a meta.

## OTA (sem rebuild)

`ota/` é o pacote assinado (scripts + filtros, manifesto Ed25519 +
SHA-256 por arquivo; chave privada fora do repositório). O app
verifica assinatura/hash, instala em pasta versionada guardando
manifesto+assinatura pra revalidar a cada abertura, e vale na
próxima abertura. Circuit-breaker: bloqueia depois de 3 aberturas
sem confirmação de saúde (a 3ª ainda usa) ou 2 falhas seguidas,
voltando pra anterior/embutida. Versão embutida, selo/diag dos
scripts e manifesto são a mesma (v18, teste de hash embutido=OTA
no gate).

## Build (sem Mac)

`.github/workflows/build-ipa.yml` compila num runner macOS do GitHub
Actions: Rust `aarch64-apple-ios` + XcodeGen + `xcodebuild` sem
assinatura → artefato `YouTubeDoAnderson.ipa`. Build só com
autorização do Anderson (cota de compilação não se gasta à toa).

## Instalação

O IPA sai sem assinatura; quem assina é o SideStore no iPhone, com o
Apple ID grátis do Anderson (renovar a cada 7 dias, no Wi-Fi).
Sem PC, a rota de instalação do SideStore precisa ser confirmada com
fonte oficial antes de usar — ferramenta que pede senha do Apple ID
só de fonte oficial verificada, nunca comando colado de vídeo/canal.

## Gate

```bash
export PATH=$HOME/.cargo/bin:$PATH
python3 ~/workspace/custom-skills/rust-gate/gate_rust.py crates/nucleo
# gate: passed (audit + fmt + clippy -D warnings + 29 testes)
node --check crates/nucleo/script-layout.js
node --check crates/nucleo/script-player.js
```
