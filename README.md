# YouTube do Anderson — app próprio em Rust

App iOS próprio: janela sem barra de navegador, layout idêntico ao app
do YouTube (script v3.1 embutido), Shorts mantido, bloqueio de
anúncio/rastreio e áudio em segundo plano.

## Arquitetura (regra do Anderson: Rust desde a v1)

- `crates/nucleo` — **núcleo Rust**: rota, lista de bloqueio, script de
  layout embutido, URL inicial e user-agent. Testes + gate Rust.
- `app/YouTubeDoAnderson` — **casca Swift** mínima (85 linhas): hospeda
  o WKWebView, injeta o script do núcleo, traduz gesto/toque. Nenhuma
  regra mora aqui.
- Fronteira única tipada: `Nucleo.h` (`jaci_rota`, `jaci_deve_bloquear`,
  `jaci_script_layout`, `jaci_url_inicial`, `jaci_user_agent`).
- Mapa medido: regra 100% Rust; desenho/toque/acessibilidade da
  plataforma na casca, como manda a regra de portabilidade HoneyOS.

## Build (sem Mac)

`.github/workflows/build-ipa.yml` compila num runner macOS do GitHub
Actions: Rust `aarch64-apple-ios` + XcodeGen + `xcodebuild` sem
assinatura → artefato `YouTubeDoAnderson.ipa`.

## Instalação

O IPA sai sem assinatura; quem assina é o SideStore no iPhone, com o
Apple ID grátis do Anderson (renovar a cada 7 dias, no Wi-Fi).
Sem PC, a rota de instalação do SideStore precisa ser confirmada com
fonte oficial antes de usar — ferramenta que pede senha do Apple ID
só de fonte oficial verificada, nunca comando colado de vídeo/canal.

## Gate

```bash
python3 ~/workspace/custom-skills/rust-gate/gate_rust.py crates/nucleo
# gate: passed (audit + fmt + clippy -D warnings + 3 testes)
```
