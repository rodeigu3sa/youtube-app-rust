import SwiftUI
import WebKit
import AVFoundation

@main
struct YouTubeDoAndersonApp: App {
    @StateObject private var downloads = GerenciadorDownloads()
    @StateObject private var ponte = PonteWeb.compartilhada
    @State private var urlAtual = ""
    @State private var urlAbaAtual = ""
    @State private var arrastoMini = CGSize.zero
    @State private var arrastoMiniBase = CGSize.zero
    @State private var logado: Bool? = nil
    @State private var fonteLogin = "aguardando"
    @State private var mostrandoBusca = false
    @State private var mostrandoCria = false
    @State private var inicioCarga = Date()
    @State private var primeiraCarga = true
    @State private var avisoLogin = false
    @State private var mostrandoDiag = false
    @State private var diagTexto = "coletando…"
    @State private var ultimoPip = "não testado"
    @State private var tique = 0
    @State private var semRespostaLoginDesde: Date? = nil
    @State private var geracaoLogin = 0
    @State private var hostLoginAnterior = ""
    @State private var verificouOTA = false
    @State private var conferindoLogin = false
    @State private var geracaoPip = 0
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceTransparency) private var reduzirTransparencia
    private let relogio = Timer.publish(
        every: jaci_token(Int32(TOKEN_RELOGIO_TICK_S)), on: .main, in: .common).autoconnect()

    /// Rota decidida no núcleo Rust com host+caminho (B32/B60):
    /// /watch no Music não é vídeo; /watchfoo não casa.
    var codigoRota: Int32 {
        guard let url = URL(string: urlAtual) else { return 10 }
        return jaci_rota_url(url.host ?? "", url.path)
    }
    var emVideo: Bool { ponte.estadoPlayer != .oculto }
    var emShorts: Bool { ponte.abaAtiva == .shorts && ponte.estadoPlayer != .expandido }
    /// Rota da aba ativa (chips só Home — regra Rust).
    var rotaAbaAtual: Int32 {
        guard let url = URL(string: urlAbaAtual) else { return 10 }
        return jaci_rota_url(url.host ?? "", url.path)
    }
    var mostrarChips: Bool {
        // Chips continuam visíveis com o miniplayer por cima.
        jaci_mostrar_chips(ponte.abaAtiva.codigo, rotaAbaAtual) == 1
            && ponte.estadoPlayer != .expandido
    }
    /// Chip ativo derivado da rota (regra/normalização no Rust:
    /// barra final e "ao vivo" codificado contam igual).
    var chipAtivoCodigo: Int32 {
        guard let url = URL(string: urlAbaAtual) else { return -1 }
        return jaci_chip_ativo(url.host ?? "", url.path, url.query ?? "")
    }
    var mostrarTopo: Bool {
        !emLogin && ponte.estadoPlayer != .expandido
            && ponte.abaAtiva != .music && ponte.abaAtiva != .shorts
    }
    /// Login Google: chrome nativo some pra não competir com a
    /// tela de contas (nem fingir que é parte dela).
    var emLogin: Bool {
        // Login é da aba ativa, não do player por cima.
        let host = URL(string: urlAbaAtual)?.host ?? ""
        return ["accounts.google.com", "consent.google.com",
                "myaccount.google.com"].contains(host)
            || host.hasSuffix(".accounts.google.com")
    }

    // Alerts/folhas nunca simultâneos: prioridade fixa
    // diag > folha de qualidade > arquivo pronto > erro de carga
    // > aviso de download > login/busca. O que perdeu a vez
    // aparece quando o da frente fecha (fila, não descarte).
    private var algumaFolha: Bool {
        mostrandoDiag || downloads.mostrandoFolha || downloads.arquivoPronto != nil
            || mostrandoBusca || mostrandoCria
    }
    // Setters mascarados NÃO apagam a fila: quando o SwiftUI põe
    // false/nil porque outro alerta tomou a frente (get mascarado),
    // o valor guardado continua esperando a vez.
    private var ligacaoFolhaQualidade: Binding<Bool> {
        Binding(get: {
                    downloads.mostrandoFolha && !mostrandoDiag
                        && !mostrandoBusca && !mostrandoCria
                },
                set: { if $0 || (!mostrandoDiag && !mostrandoBusca
                    && !mostrandoCria) { downloads.mostrandoFolha = $0 } })
    }
    private var ligacaoBusca: Binding<Bool> {
        Binding(get: { mostrandoBusca && !mostrandoDiag },
                set: { if $0 || !mostrandoDiag { mostrandoBusca = $0 } })
    }
    private var ligacaoCria: Binding<Bool> {
        Binding(get: { mostrandoCria && !mostrandoDiag && !mostrandoBusca },
                set: { if $0 || (!mostrandoDiag && !mostrandoBusca) {
                    mostrandoCria = $0
                } })
    }
    private var ligacaoArquivoPronto: Binding<URL?> {
        Binding(get: {
                    (mostrandoDiag || downloads.mostrandoFolha
                        || mostrandoBusca || mostrandoCria)
                        ? nil : downloads.arquivoPronto
                },
                set: { if $0 != nil || (!mostrandoDiag && !downloads.mostrandoFolha) {
                    downloads.arquivoPronto = $0
                } })
    }
    private var ligacaoErroCarga: Binding<Bool> {
        Binding(get: { ponte.erroCarga != nil && !algumaFolha },
                set: { if !$0, !algumaFolha { ponte.erroCarga = nil; ponte.erroCargaChave = nil } })
    }
    private var ligacaoAvisoDownload: Binding<Bool> {
        Binding(get: {
                    downloads.aviso != nil && ponte.erroCarga == nil && !algumaFolha
                },
                set: { if !$0, !algumaFolha, ponte.erroCarga == nil { downloads.aviso = nil } })
    }
    private var ligacaoAvisoLogin: Binding<Bool> {
        Binding(get: {
                    avisoLogin && ponte.erroCarga == nil
                        && downloads.aviso == nil && !algumaFolha
                },
                set: { if $0 || (ponte.erroCarga == nil && downloads.aviso == nil && !algumaFolha) {
                    avisoLogin = $0
                } })
    }

    /// Navega sem recarregar o mundo: vídeo abre em overlay,
    /// outra aba só troca o foco (webview viva = cache), mesmo
    /// site usa o roteador SPA da própria página.
    func ir(_ u: String) {
        guard let url = URL(string: u) else { return }
        let codigoAba = jaci_aba_url(url.host ?? "", url.path)
        if codigoAba == 4 {
            ponte.abrirVideo(url)
            return
        }
        let aba = AbaApp.de(codigo: codigoAba) ?? .inicio
        ponte.trocarAba(aba)
        let web = ponte.webView(para: aba.rawValue)
        if web.url?.absoluteString == u {
            web.evaluateJavaScript(
                "window.scrollTo({top:0,behavior:'smooth'})", completionHandler: nil)
            return
        }
        // Webview sem página (carga falhou/nunca nasceu): carrega
        // direto, clique nunca morre em SPA de página em branco.
        if web.url == nil || web.url?.scheme == "about" {
            web.load(URLRequest(url: url))
            return
        }
        let mesmoSite = jaci_host_youtube(url.host ?? "", 0) == 1
            && jaci_host_youtube(web.url?.host ?? "", 0) == 1
        if mesmoSite {
            // Clique sintético marcado: interceptador JS ignora
            // (sem loop ponte -> ir -> clique -> ponte).
            let js = "(()=>{const a=document.createElement('a');a.href=\(u.debugDescription);a.dataset.jaciSintetico='1';a.style.display='none';document.body.appendChild(a);a.click();a.remove();return true})()"
            web.evaluateJavaScript(js) { _, _ in
                DispatchQueue.main.asyncAfter(
                    deadline: .now() + jaci_token(Int32(TOKEN_FALLBACK_SPA_S))) {
                    let destino = url.path + (url.query.map { "?\($0)" } ?? "")
                    let atual = (web.url?.path ?? "")
                        + (web.url?.query.map { "?\($0)" } ?? "")
                    if atual != destino { web.load(URLRequest(url: url)) }
                }
            }
        } else {
            web.load(URLRequest(url: url))
        }
    }

    /// Toque na ilha: troca aba viva; toque na atual volta à raiz
    /// da aba (ou ao topo se já está nela).
    func tocarAba(_ aba: AbaApp) {
        if aba != ponte.abaAtiva {
            ponte.trocarAba(aba)
            // Aba criada mas sem página (pré-aquecimento falhou,
            // Você incluso): carrega a raiz, clique não morre.
            if ponte.webAbaAtiva?.url == nil,
               let raiz = URL(string: aba.urlInicial) {
                ponte.webAbaAtiva?.load(URLRequest(url: raiz))
            }
            return
        }
        ponte.ilhaRecolhida = false
        guard let web = ponte.webAbaAtiva,
              let raiz = URL(string: aba.urlInicial) else { return }
        if web.url == nil || web.url?.path != raiz.path
            || web.url?.host != raiz.host || web.url?.query != raiz.query {
            ir(aba.urlInicial)
        } else {
            web.evaluateJavaScript(
                "window.scrollTo({top:0,behavior:'smooth'})", completionHandler: nil)
        }
    }

    /// PiP aguardando a Promise (B21); se rejeitar, fallback mini
    /// rolando até o vídeo antes de encolher (B22).
    func pip() {
        guard let web = PonteWeb.compartilhada.webPlayer else { return }
        try? AVAudioSession.sharedInstance().setActive(true)
        geracaoPip += 1
        let geracao = geracaoPip
        // Abrir/fechar player invalida este PiP pendente também.
        let geracaoPlayer = ponte.geracaoPlayer
        Task { @MainActor in
            let js = """
            const v = window.__jaciVideoPrincipal ? window.__jaciVideoPrincipal()
                                                  : document.querySelector('video');
            if (!v) return 'sem-video';
            // Listener de saída (uma vez por vídeo): sair do PiP
            // avisa a casca, que volta como miniplayer.
            if (!v.__jaciPipOuvindo) {
              v.__jaciPipOuvindo = true;
              const avisar = () => {
                const emPip = v.webkitPresentationMode === 'picture-in-picture' ||
                  document.pictureInPictureElement === v;
                if (!emPip && window.webkit && window.webkit.messageHandlers.jaciPipSaiu) {
                  window.webkit.messageHandlers.jaciPipSaiu.postMessage('saiu');
                }
              };
              v.addEventListener('webkitpresentationmodechanged', avisar);
              v.addEventListener('leavepictureinpicture', avisar);
            }
            try {
              if (v.webkitSupportsPresentationMode &&
                  v.webkitSupportsPresentationMode('picture-in-picture')) {
                // Transição é assíncrona: aguarda o evento (timeout 800ms)
                // em vez de ler o modo no mesmo tick e abrir mini junto.
                const entrou = await new Promise(res => {
                  const fim = ok => { v.removeEventListener('webkitpresentationmodechanged', ouve); res(ok); };
                  const ouve = () => { if (v.webkitPresentationMode === 'picture-in-picture') fim(true); };
                  v.addEventListener('webkitpresentationmodechanged', ouve);
                  v.webkitSetPresentationMode('picture-in-picture');
                  setTimeout(() => fim(v.webkitPresentationMode === 'picture-in-picture'), \(Int(jaci_token(Int32(TOKEN_TIMEOUT_PIP_TRANSICAO_MS)))));
                });
                if (entrou) return 'pip-webkit';
              }
              if (v.requestPictureInPicture) {
                await v.requestPictureInPicture();
                return 'pip-promise';
              }
            } catch (e) { return 'rejeitado:' + (e && e.name || 'erro'); }
            return 'indisponivel';
            """
            let resultado = try? await web.callAsyncJavaScript(
                js, arguments: [:], in: nil, contentWorld: .page)
            guard geracao == geracaoPip,
                  geracaoPlayer == ponte.geracaoPlayer else { return }
            let texto = (resultado as? String) ?? "erro"
            ultimoPip = texto
            if texto.hasPrefix("pip") {
                // PiP entrou: player some da tela (nunca PiP + mini).
                ponte.pipAtivo = true
                ponte.estadoPlayer = .oculto
            } else if geracao == geracaoPip,
                      geracaoPlayer == ponte.geracaoPlayer {
                ponte.minimizarPlayer()
                // O webkit pode entrar em PiP DEPOIS do timeout do
                // JS: confere de novo e desfaz o mini se entrou.
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: UInt64(
                        jaci_token(Int32(TOKEN_TIMEOUT_PIP_TARDIO_S)) * 1_000_000_000))
                    guard geracao == geracaoPip,
                          geracaoPlayer == ponte.geracaoPlayer,
                          ponte.estadoPlayer == .mini else { return }
                    let entrou = try? await web.evaluateJavaScript(
                        "(()=>{const v=window.__jaciVideoPrincipal?window.__jaciVideoPrincipal():document.querySelector('video');"
                        + "return !!((v&&v.webkitPresentationMode==='picture-in-picture')"
                        + "||document.pictureInPictureElement)})()")
                    if (entrou as? Bool) == true, geracao == geracaoPip,
                       geracaoPlayer == ponte.geracaoPlayer {
                        ponte.pipAtivo = true
                        ponte.estadoPlayer = .oculto
                        ultimoPip = "pip-tardio"
                    }
                }
            }
        }
    }

    @ViewBuilder func chip(_ t: String, _ u: String, _ codigo: Int32) -> some View {
        let ativo: Bool = chipAtivoCodigo == codigo
        Button {
            ir(u)
        } label: {
            Text(t)
                .foregroundStyle(ativo ? Color.white : Color.primary)
                .font(.subheadline.weight(.medium))
                .padding(.horizontal, CGFloat(jaci_token(Int32(TOKEN_CHIP_PADDING_HORIZONTAL))))
                .frame(minHeight: CGFloat(jaci_token(Int32(TOKEN_TOQUE_ALTURA_MINIMA))))
                .background(ativo ? Color.black : Color.clear, in: Capsule())
                .vidroCapsula()
        }.buttonStyle(.plain)
    }

    @ViewBuilder var linhaChips: some View {
        HStack(spacing: CGFloat(jaci_token(Int32(TOKEN_VIDRO_SPACING_CONTAINER)))) {
            chip("Início", "https://m.youtube.com/", 0)
            chip("Inscrições", "https://m.youtube.com/feed/subscriptions", 1)
            chip("Música", "https://music.youtube.com/", 2)
            chip("Ao vivo", "https://m.youtube.com/results?search_query=ao+vivo&sp=EgJAAQ%253D%253D", 3)
            chip("Podcasts", "https://m.youtube.com/podcasts", 4)
            chip("Mais", "https://m.youtube.com/feed/trending", 5)
        }.padding(.horizontal, CGFloat(jaci_token(Int32(TOKEN_CHIPS_PADDING_HORIZONTAL))))
            .frame(minHeight: CGFloat(jaci_token(Int32(TOKEN_TOQUE_ALTURA_MINIMA))))
    }

    /// Clamp do miniplayer decidido no Rust (eixos + folgas).
    func miniClampado(_ valor: CGSize, tamanho: CGSize) -> CGSize {
        var x = 0.0, y = 0.0
        jaci_mini_clamp(Double(valor.width), Double(valor.height),
                        Double(tamanho.width), Double(tamanho.height), &x, &y)
        return CGSize(width: x, height: y)
    }

    /// Player overlay: expandido cobre as abas (Home viva atrás),
    /// mini é cartão arrastável no canto; deslizar a barra do
    /// player (ou o vídeo, via ponte JS) minimiza sem sair.
    @ViewBuilder func playerOverlay(tamanho: CGSize) -> some View {
        if ponte.playerCriado, ponte.estadoPlayer != .oculto {
            let mini: Bool = ponte.estadoPlayer == .mini
            ZStack(alignment: .top) {
                TelaWeb(chave: PonteWeb.chavePlayer)
                    .frame(
                        width: mini ? CGFloat(jaci_token(Int32(TOKEN_MINI_LARGURA))) : tamanho.width,
                        height: mini ? CGFloat(jaci_token(Int32(TOKEN_MINI_ALTURA_VIDEO))) : nil)
                    .clipped()
                    .overlay {
                        if mini {
                            Color.clear
                                .contentShape(Rectangle())
                                .onTapGesture { ponte.expandirPlayer() }
                                .accessibilityLabel("Expandir vídeo")
                        }
                    }
                if mini {
                    VStack(spacing: 0) {
                        Spacer(minLength: 0)
                        controlesMini(tamanho: tamanho)
                    }
                } else {
                    barraSuperiorPlayer
                }
            }
            .frame(
                width: mini ? CGFloat(jaci_token(Int32(TOKEN_MINI_LARGURA))) : tamanho.width,
                height: mini ? CGFloat(jaci_token(Int32(TOKEN_MINI_ALTURA_CARTAO)))
                    : tamanho.height)
            .background(mini ? Color(.systemBackground) : Color.black)
            .clipShape(RoundedRectangle(
                cornerRadius: mini ? CGFloat(jaci_token(Int32(TOKEN_MINI_RAIO))) : 0))
            .shadow(radius: mini ? CGFloat(jaci_token(Int32(TOKEN_MINI_SOMBRA_RAIO))) : 0,
                    y: mini ? CGFloat(jaci_token(Int32(TOKEN_MINI_SOMBRA_Y))) : 0)
            .offset(
                x: mini ? arrastoMini.width : 0,
                y: mini ? arrastoMini.height : ponte.deslocamentoArrastoPlayer)
            .frame(
                maxWidth: .infinity, maxHeight: .infinity,
                alignment: mini ? .bottomTrailing : .center)
            .padding(.trailing, mini ? CGFloat(jaci_token(Int32(TOKEN_MINI_MARGEM_TRAILING))) : 0)
            .padding(.bottom, mini ? CGFloat(jaci_token(Int32(TOKEN_MINI_MARGEM_BOTTOM))) : 0)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    @ViewBuilder private var barraSuperiorPlayer: some View {
        HStack(spacing: 10) {
            Capsule().fill(.secondary.opacity(0.5))
                .frame(width: 40, height: 5)
            Spacer()
            // Botões clear sobre o vídeo: foreground
            // branco sempre (primary no claro sumia no
            // dimming do clear); o .primary do HStack
            // abaixo não sobrescreve o de cada botão.
            botaoBarraPlayer("Minimizar", "chevron.down") {
                ponte.minimizarPlayer()
            }
            botaoBarraPlayer("PiP", "pip.enter") { pip() }
            botaoBarraPlayer("Download", "arrow.down.circle.fill") {
                if let web = ponte.webPlayer {
                    downloads.pedirOpcoes(da: web)
                }
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
        .background(LinearGradient(
            colors: [.black.opacity(0.55), .clear],
            startPoint: .top, endPoint: .bottom))
        .contentShape(Rectangle())
        .gesture(gestoBarraPlayer)
    }

    @ViewBuilder private func botaoBarraPlayer(
        _ rotulo: String, _ icone: String,
        acao: @escaping () -> Void) -> some View {
        Button(action: acao) {
            Label(rotulo, systemImage: icone)
                .font(.caption.bold()).frame(minHeight: 44)
                .foregroundStyle(.white)
                .padding(.horizontal, 10).vidroCapsula(claro: true)
        }
    }

    private var gestoBarraPlayer: some Gesture {
        DragGesture(minimumDistance: CGFloat(jaci_token(Int32(TOKEN_GESTO_DISTANCIA_BARRA))))
            .onChanged { gesto in
                ponte.arrastandoPlayer = true
                ponte.deslocamentoArrastoPlayer = CGFloat(
                    jaci_clamp_eixo(
                        Double(gesto.translation.height), 0, 2_000))
            }
            .onEnded { gesto in
                ponte.arrastandoPlayer = false
                // Limiar ou velocidade (projeção do
                // gesto) minimiza; senão volta animado.
                if jaci_gesto_minimiza(
                    Double(gesto.translation.height),
                    Double(gesto.predictedEndTranslation.height),
                    0) == 1 {
                    ponte.deslocamentoArrastoPlayer = 0
                    ponte.minimizarPlayer()
                } else {
                    withAnimation(springIlha()) {
                        ponte.deslocamentoArrastoPlayer = 0
                    }
                }
            }
    }

    @ViewBuilder private func controlesMini(tamanho: CGSize) -> some View {
        HStack(spacing: 4) {
            Button {
                ponte.webPlayer?.evaluateJavaScript(
                    "(()=>{const v=window.__jaciVideoPrincipal?window.__jaciVideoPrincipal():document.querySelector('video');if(v){v.paused?v.play():v.pause()}})()",
                    completionHandler: nil)
            } label: {
                Image(systemName: "playpause.fill")
                    .frame(width: 44, height: 44)
            }.accessibilityLabel("Pausar ou continuar")
            Spacer()
            Button { ponte.expandirPlayer() } label: {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .frame(width: 44, height: 44)
            }.accessibilityLabel("Expandir vídeo")
            Button { ponte.fecharPlayer() } label: {
                Image(systemName: "xmark")
                    .frame(width: 44, height: 44)
            }.accessibilityLabel("Fechar vídeo")
        }
        .foregroundStyle(.primary)
        .padding(.horizontal, 6)
        .background(.ultraThinMaterial)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: CGFloat(jaci_token(Int32(TOKEN_GESTO_DISTANCIA_MINI))))
                .onChanged { gesto in
                    arrastoMini = miniClampado(
                        CGSize(
                            width: arrastoMiniBase.width
                                + gesto.translation.width,
                            height: arrastoMiniBase.height
                                + gesto.translation.height),
                        tamanho: tamanho)
                }
                .onEnded { _ in arrastoMiniBase = arrastoMini }
        )
    }

    var body: some Scene {
        WindowGroup {
            telaComAlertasEfolhas
        }
    }

    // Expressão do body quebrada em subviews nomeadas: uma única
    // expressão de 221 linhas estourava o type-checker (timeout
    // em 456) e o .onChange(of: geo.size) fora do GeometryReader
    // usava `geo` fora de escopo (612). Cada pedaço abaixo é uma
    // expressão separada, com tipo inferido isolado.

    @ViewBuilder private var telaComAlertasEfolhas: some View {
        telaComAlertas
            .sheet(isPresented: $mostrandoDiag) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Diagnóstico").font(.headline)
                        Text(diagTexto)
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.padding().presentationDetents([.medium, .large])
            }
            .sheet(isPresented: ligacaoFolhaQualidade) {
                FolhaQualidade(gerenciador: downloads, titulo: downloads.tituloAtual)
            }
            .sheet(item: ligacaoArquivoPronto) { arquivo in
                ShareLink(item: arquivo) {
                    Label("Salvar / compartilhar", systemImage: "square.and.arrow.up")
                        .padding().frame(minHeight: 44)
                }.presentationDetents([.medium])
            }
            .alert("Download", isPresented: ligacaoAvisoDownload) {
                Button("OK") { downloads.aviso = nil }
            } message: { Text(downloads.aviso ?? "") }
    }

    @ViewBuilder private var telaComAlertas: some View {
        telaPrincipal
            .alert("Login Google", isPresented: ligacaoAvisoLogin) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("Google pode bloquear login em WKWebView (disallowed_useragent). ASWebAuthenticationSession não compartilha cookies com o app, então não fingimos essa rota. Tente dentro do app; se bloquear, use sem login ou Safari.")
            }
            .sheet(isPresented: ligacaoBusca) {
                FolhaBusca { termo in
                    mostrandoBusca = false
                    ir(textoDoNucleo { jaci_url_busca(termo, $0) })
                }
            }
            .sheet(isPresented: ligacaoCria) {
                FolhaCria(
                    shorts: { mostrandoCria = false; tocarAba(.shorts) },
                    enviar: {
                        mostrandoCria = false
                        ir("https://m.youtube.com/upload")
                    },
                    music: { mostrandoCria = false; tocarAba(.music) })
                .presentationDetents([.medium])
            }
            .alert("Carga", isPresented: ligacaoErroCarga) {
                Button("Tentar de novo") {
                    let chave = ponte.erroCargaChave
                    ponte.erroCarga = nil
                    ponte.erroCargaChave = nil
                    if let chave,
                       let web = PonteWeb.compartilhada.webExistente(chave) {
                        web.reload()
                    } else {
                        PonteWeb.compartilhada.web?.reload()
                    }
                }
                Button("Fechar", role: .cancel) {
                    ponte.erroCarga = nil
                    ponte.erroCargaChave = nil
                }
            } message: { Text(ponte.erroCarga ?? "") }
    }

    @ViewBuilder private var telaPrincipal: some View {
        GeometryReader { geo in
            conteudoPrincipal(tamanho: geo.size)
                .onChange(of: geo.size) { _, tamanho in
                    // Rotação/redimensionamento: mini reclampa.
                    // Dentro do GeometryReader: `geo` em escopo.
                    arrastoMini = miniClampado(arrastoMini, tamanho: tamanho)
                    arrastoMiniBase = arrastoMini
                }
        }
            .background(emShorts ? Color.black : Color(.systemBackground))
            .onAppear {
                // Início nasce explícito aqui (não "sempre montada").
                _ = ponte.webView(para: AbaApp.inicio.rawValue)
                // OTA verifica DEPOIS do snapshot/montagem (B42).
                if !verificouOTA {
                    verificouOTA = true
                    AtualizadorOTA.verificar()
                }
            }
            .onReceive(relogio) { _ in tiqueRelogio() }
            .onChange(of: ponte.estadoPlayer) { _, estado in
                // Mini volta pro canto ao fechar/abrir o player.
                if estado != .mini {
                    arrastoMini = .zero
                    arrastoMiniBase = .zero
                }
            }
            .onChange(of: mostrandoDiag) { _, aberto in
                if aberto, let web = PonteWeb.compartilhada.web {
                    coletarDiag(web)
                }
            }
    }

    @ViewBuilder private func conteudoPrincipal(tamanho: CGSize) -> some View {
        ZStack(alignment: .bottom) {
            colunaPrincipal
            // Durante o arrasto, a área revelada atrás do
            // player não recebe toque nas abas.
            if ponte.arrastandoPlayer {
                Color.clear
                    .contentShape(Rectangle())
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            playerOverlay(tamanho: tamanho)
            cartaoProgressoDownload
            ilhaFlutuante
        }
    }

    @ViewBuilder private var colunaPrincipal: some View {
        VStack(spacing: 0) {
            if mostrarTopo {
                barraTopo
            }
            if mostrarChips {
                faixaChips
            }
            areaAbas
        }
    }

    @ViewBuilder private var barraTopo: some View {
        HStack(spacing: 4) {
            Button { ir("https://m.youtube.com/") } label: {
                HStack(spacing: 5) {
                    Image(systemName: "play.rectangle.fill")
                        .foregroundStyle(.red).font(.title2)
                    Text("YouTube").font(.headline)
                }.frame(minHeight: 44)
            }.accessibilityLabel("YouTube, início")
            Spacer(minLength: 0)
            if logado == false {
                Menu {
                    Button("Tentar dentro do app") {
                        ir("https://accounts.google.com/ServiceLogin?service=youtube&continue=https%3A%2F%2Fm.youtube.com%2F")
                    }
                    // Rótulo honesto (B6): cookie do Safari não volta.
                    Button("Usar no Safari (login não volta pro app)") {
                        if let u = URL(string: "https://m.youtube.com/") {
                            UIApplication.shared.open(u)
                        }
                    }
                    Button("Por que pode falhar?") { avisoLogin = true }
                } label: {
                    Text("Entrar").font(.subheadline.bold())
                        .padding(.horizontal, 12).frame(minHeight: 44)
                        .overlay(Capsule().stroke(.secondary))
                }
            }
            Button { ir("https://m.youtube.com/feed/notifications") } label: {
                Image(systemName: "bell").frame(width: 44, height: 44)
            }.accessibilityLabel("Notificações")
            Button { mostrandoBusca = true } label: {
                Image(systemName: "magnifyingglass")
                    .frame(width: 44, height: 44)
            }.accessibilityLabel("Buscar")
            Button { mostrandoDiag = true } label: {
                Image(systemName: "info.circle").frame(width: 44, height: 44)
            }.accessibilityLabel("Diagnóstico")
        }.foregroundStyle(.primary).tint(.primary).padding(.horizontal, 12)
    }

    @ViewBuilder private var faixaChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            if #available(iOS 26.0, *), !reduzirTransparencia {
                GlassEffectContainer(
                    spacing: CGFloat(jaci_token(Int32(TOKEN_VIDRO_SPACING_CONTAINER)))) { linhaChips }
            } else {
                linhaChips
            }
        }.frame(minHeight: 44)
    }

    @ViewBuilder private var areaAbas: some View {
        ZStack {
            // Abas vivas: trocar de aba só troca o foco,
            // estado/scroll ficam (cache, sem skeleton).
            ForEach(AbaApp.allCases, id: \.rawValue) { aba in
                abaViva(aba)
            }
            if primeiraCarga {
                esqueletoPrimeiraCarga
            }
        }
        .padding(.bottom, emLogin ? 0 : 86)
    }

    @ViewBuilder private func abaViva(_ aba: AbaApp) -> some View {
        if ponte.chavesCriadas.contains(aba.rawValue) {
            ZStack {
                TelaWeb(chave: aba.rawValue)
                // Aba renascida: snapshot cobre
                // até o didFinish limpar.
                if ponte.renascendo.contains(aba.rawValue),
                   let foto = ponte.snapshots[aba.rawValue] {
                    Image(uiImage: foto)
                        .resizable()
                        .scaledToFill()
                        .frame(maxWidth: .infinity,
                               maxHeight: .infinity)
                        .clipped()
                        .allowsHitTesting(false)
                }
            }
            .opacity(ponte.abaAtiva == aba ? 1 : 0)
            .allowsHitTesting(ponte.abaAtiva == aba)
            .accessibilityHidden(ponte.abaAtiva != aba)
        }
    }

    @ViewBuilder private var esqueletoPrimeiraCarga: some View {
        VStack(alignment: .leading, spacing: 14) {
            RoundedRectangle(cornerRadius: 0).fill(.gray.opacity(0.25))
                .frame(height: 220)
            ForEach(0..<3, id: \.self) { _ in
                VStack(alignment: .leading, spacing: 8) {
                    RoundedRectangle(cornerRadius: 6)
                        .fill(.gray.opacity(0.25)).frame(height: 18)
                    RoundedRectangle(cornerRadius: 6)
                        .fill(.gray.opacity(0.18)).frame(width: 180, height: 14)
                }.padding(.horizontal, 16)
            }
            Spacer()
        }.background(Color(.systemBackground)).allowsHitTesting(false)
    }

    // Progresso/cancelar e busca de opções ACIMA do player.
    @ViewBuilder private var cartaoProgressoDownload: some View {
        if downloads.progresso != nil || downloads.buscandoOpcoes {
            VStack(spacing: 4) {
                if let progresso = downloads.progresso {
                    ProgressView("Baixando…", value: progresso)
                    Button("Cancelar download") { downloads.cancelarDownload() }
                        .font(.caption.bold()).frame(minHeight: 44)
                } else {
                    ProgressView("Buscando opções de download…")
                        .frame(minHeight: 44)
                }
            }.padding(.horizontal)
                .background(.ultraThinMaterial,
                            in: RoundedRectangle(cornerRadius: 16))
                .padding(.horizontal, 24)
                .padding(.bottom, 170)
        }
    }

    @ViewBuilder private var ilhaFlutuante: some View {
        if !emLogin, ponte.estadoPlayer != .expandido {
            IlhaAbas(
                abaAtiva: ponte.abaAtiva,
                recolhida: $ponte.ilhaRecolhida,
                escuro: emShorts,
                avatarURL: ponte.avatarURL,
                tocar: tocarAba,
                criar: { mostrandoCria = true })
        }
    }


    /// Tick leve (B4): URL só atribui se mudou; login/diag a cada
    /// ~2,4 s, não a cada 0,8 s com getAllCookies eterno.
    func tiqueRelogio() {
        // Em segundo plano o timer não trabalha (nem JS, nem cookie).
        guard scenePhase == .active else { return }
        let web = PonteWeb.compartilhada.web
        let novaUrl = web?.url?.absoluteString ?? ""
        if novaUrl != urlAtual { urlAtual = novaUrl }
        let novaUrlAba = PonteWeb.compartilhada.webAbaAtiva?.url?.absoluteString ?? ""
        if novaUrlAba != urlAbaAtual { urlAbaAtual = novaUrlAba }
        // Timer consulta sem criar nem registrar uso no LRU.
        if let webInicio = PonteWeb.compartilhada.webExistente(AbaApp.inicio.rawValue),
           webInicio.estimatedProgress > jaci_token(Int32(TOKEN_PRIMEIRA_CARGA_PROGRESSO))
            || Date().timeIntervalSince(inicioCarga)
                > jaci_token(Int32(TOKEN_PRIMEIRA_CARGA_TIMEOUT_S)) {
            if primeiraCarga { primeiraCarga = false }
        }
        tique += 1
        guard tique % Int(jaci_token(Int32(TOKEN_RELOGIO_TICKS_LOGIN))) == 0, let web else { return }
        if let webAba = PonteWeb.compartilhada.webAbaAtiva {
            conferirLogin(webAba)
        }
        // Diagnóstico coleta só na abertura (tick reescrevia a
        // folha aberta = duplicado/piscando no vídeo).
    }

    /// Login com fonte única (B1/B2/B3/B5): LOGGED_IN do JS manda;
    /// cookie só desempata quando o JS não sabe, exigindo SAPISID
    /// (SID sozinho não prova nada) em domínio exato/subdomínio —
    /// `fakeyoutube.com` não casa. Sem resposta por ~3 s fora de
    /// /watch e fora do login Google, mostra o Entrar.
    func conferirLogin(_ web: WKWebView) {
        let host = web.url?.host ?? ""
        // Geração só troca quando o host troca — não a cada tick,
        // senão callback lento (cookie) é sempre descartado e o
        // botão Entrar nunca aparece. Uma conferência por vez.
        if host != hostLoginAnterior {
            hostLoginAnterior = host
            geracaoLogin += 1
            semRespostaLoginDesde = nil
            conferindoLogin = false
        }
        guard !conferindoLogin else { return }
        conferindoLogin = true
        let geracao = geracaoLogin
        web.evaluateJavaScript(
            "(()=>{try{var v=window.ytcfg&&(ytcfg.get?ytcfg.get('LOGGED_IN'):(ytcfg.data_&&ytcfg.data_.LOGGED_IN));return typeof v==='boolean'?v:null}catch(e){return null}})()"
        ) { valor, _ in
            guard geracao == geracaoLogin else { return }
            if let b = valor as? Bool {
                conferindoLogin = false
                if logado != b { logado = b }
                fonteLogin = "ytcfg.LOGGED_IN"
                semRespostaLoginDesde = nil
                return
            }
            web.configuration.websiteDataStore.httpCookieStore.getAllCookies { cookies in
                guard geracao == geracaoLogin else { return }
                conferindoLogin = false
                let tem = cookies.contains { cookie in
                    let dominio = cookie.domain.hasPrefix(".")
                        ? String(cookie.domain.dropFirst()) : cookie.domain
                    let site = ["youtube.com", "google.com"].contains {
                        dominio == $0 || dominio.hasSuffix("." + $0)
                    }
                    return site && ["SAPISID", "__Secure-3PAPISID"].contains(cookie.name)
                }
                if tem {
                    if logado != true { logado = true }
                    fonteLogin = "cookie SAPISID (indício)"
                    semRespostaLoginDesde = nil
                } else if semRespostaLoginDesde == nil {
                    semRespostaLoginDesde = Date()
                } else if let desde = semRespostaLoginDesde,
                          Date().timeIntervalSince(desde) > jaci_token(Int32(TOKEN_TIMEOUT_LOGIN_S)),
                          !emVideo,
                          web.url?.host != "accounts.google.com" {
                    if logado != false { logado = false }
                    fonteLogin = "sem resposta (timeout)"
                }
            }
        }
    }

    /// Rota pro diagnóstico sem query/fragmento (token não vaza).
    static func rotaSemSegredo(_ texto: String) -> String {
        guard let url = URL(string: texto), let host = url.host else { return "—" }
        return "\(url.scheme ?? "https")://\(host)\(url.path)"
    }

    /// Apaga valores de chave/token/senha/cookie de texto livre
    /// (diag JS pode trazer o que não deve ser mostrado).
    static func semSegredo(_ texto: String) -> String {
        let padrao = "(?i)(api[_-]?key|access[_-]?token|refresh[_-]?token"
            + "|id[_-]?token|token|chave|senha|password|authorization"
            + #"|cookie|sapisid)("?\s*[:=]\s*"?)[A-Za-z0-9._~+/=-]+"#
        let limpo = texto.replacingOccurrences(
            of: padrao, with: "$1$2<oculto>", options: .regularExpression)
        return String(limpo.prefix(600))
    }

    /// Instrumentação mínima do conselho: versões, login, SPA,
    /// qualidade real, PiP e anúncios — visível no botão (i).
    /// Sem token: rota sem query e diag JS com segredos apagados.
    func coletarDiag(_ web: WKWebView) {
        web.evaluateJavaScript(
            "(()=>{try{return JSON.stringify(window.__jaciDiag||{})}catch(e){return '{}'}})()"
        ) { valor, _ in
            let js = Self.semSegredo((valor as? String) ?? "{}")
            let pacote = AtualizadorOTA.snapshot()
            let bloqueada = AtualizadorOTA.versaoBloqueada()
            diagTexto = """
            OTA instalada: v\(AtualizadorOTA.versaoInstalada()) \
            (embutida v\(AtualizadorOTA.versaoEmbutida), em uso v\(pacote.versao)\(bloqueada > 0 ? ", bloqueada v\(bloqueada)" : ""))
            OTA status: \(AtualizadorOTA.statusDiag())
            login: \(logado.map { $0 ? "sim" : "não" } ?? "?") via \(fonteLogin)
            rota: \(Self.rotaSemSegredo(urlAtual))
            PiP último: \(ultimoPip)
            cache abas vivas: \(ponte.chavesCriadas.sorted().joined(separator: ","))
            aba: \(ponte.abaAtiva.rawValue) player: \(ponte.estadoPlayer) ilhaRecolhida: \(ponte.ilhaRecolhida)
            diag JS: \(js)
            """
        }
    }
}

extension URL: @retroactive Identifiable { public var id: String { absoluteString } }

/// Liquid Glass real do sistema no iOS 26/27; fallback de
/// material (e sólido com Reduzir Transparência) antes/sem vidro.
/// TODOS os tokens vêm do núcleo Rust (B54): raio, transparência
/// (tint), borda e sombra — nada hardcodado divergente.
struct VidroCapsula: ViewModifier {
    var escuro = false
    var raio: Double?
    /// Preset clear do liquid-rust (sobre mídia/vídeo, botões do
    /// player): `.clear` do sistema + dimming do token no iOS
    /// 26+; parâmetros ópticos publicados (refraction/depth/...)
    /// não têm knob no glassEffect e ficam só declarados em
    /// vidro.rs. Antes do iOS 26 não há clear: fallback é só
    /// dimming + borda sobre o conteúdo, sem material.
    var claro = false
    @Environment(\.accessibilityReduceTransparency)
    private var reduzirTransparencia

    @ViewBuilder func body(content: Content) -> some View {
        let raioFinal: CGFloat = raio.map { CGFloat($0) }
            ?? CGFloat(jaci_token(Int32(TOKEN_VIDRO_RAIO_CAPSULA)))
        // Forma conhecida (RoundedRectangle contínuo do sistema;
        // squircle smoothing 60% do liquid não tem knob aqui e
        // fica só declarado): glassEffect interativo do iOS 26.
        let forma: RoundedRectangle = RoundedRectangle(
            cornerRadius: raioFinal, style: .continuous)
        if #available(iOS 26.0, *), !reduzirTransparencia {
            vidroSistema(content: content, forma: forma)
        } else {
            vidroFallback(content: content, forma: forma)
        }
    }

    @available(iOS 26.0, *)
    @ViewBuilder private func vidroSistema(
        content: Content, forma: RoundedRectangle) -> some View {
        if claro {
            content.glassEffect(
                .clear.tint(.black.opacity(
                    jaci_token(Int32(TOKEN_LIQUID_CLEAR_DIMMING)))).interactive(),
                in: forma)
        } else if escuro {
            // Vidro tingido escuro, não sólido preto (B56).
            content.glassEffect(
                .regular.tint(.black.opacity(
                    jaci_token(Int32(TOKEN_VIDRO_TINT_ESCURO)))).interactive(),
                in: forma)
        } else {
            content.glassEffect(
                .regular.tint(.white.opacity(
                    jaci_token(Int32(TOKEN_VIDRO_TRANSPARENCIA))
                        * jaci_token(Int32(TOKEN_VIDRO_TINT_CLARO_FATOR)))).interactive(),
                in: forma)
        }
    }

    @ViewBuilder private func vidroFallback(
        content: Content, forma: RoundedRectangle) -> some View {
        if claro, !reduzirTransparencia {
            // Sem glassEffect não há preset clear de verdade:
            // dimming do token + borda, conteúdo atrás visível.
            // Com Reduzir Transparência cai no fundo sólido abaixo.
            content
                .background(
                    Color.black.opacity(
                        jaci_token(Int32(TOKEN_LIQUID_CLEAR_DIMMING))),
                    in: forma)
                .overlay(forma.stroke(.white.opacity(
                    jaci_token(Int32(TOKEN_VIDRO_BORDA_FALLBACK_ESCURO)))))
        } else if escuro {
            content
                .background(.ultraThinMaterial, in: forma)
                .background(
                    Color.black.opacity(reduzirTransparencia
                        ? jaci_token(Int32(TOKEN_VIDRO_FUNDO_FALLBACK_ESCURO_REDUZIR))
                        : jaci_token(Int32(TOKEN_VIDRO_FUNDO_FALLBACK_ESCURO))),
                    in: forma)
                .overlay(forma.stroke(.white.opacity(
                    jaci_token(Int32(TOKEN_VIDRO_BORDA_FALLBACK_ESCURO)))))
        } else if reduzirTransparencia {
            content
                .background(Color(.secondarySystemBackground), in: forma)
                .overlay(forma.stroke(.primary.opacity(
                    jaci_token(Int32(TOKEN_VIDRO_BORDA_FALLBACK_REDUZIR)))))
        } else {
            content
                .background(.ultraThinMaterial, in: forma)
                .overlay(forma.stroke(.primary.opacity(
                    jaci_token(Int32(TOKEN_VIDRO_BORDA_FALLBACK_CLARO)))))
        }
    }
}

extension View {
    func vidroCapsula(escuro: Bool = false, raio: Double? = nil,
                      claro: Bool = false) -> some View {
        modifier(VidroCapsula(escuro: escuro, raio: raio, claro: claro))
    }
}

/// Ilha flutuante régua oficial (quadro 130s do vídeo):
/// ~340×58pt embaixo, ícones Início/Shorts/+/avatar sem rótulo.
/// UMA view persistente de tamanho FIXO: branch if/else com
/// glassEffect próprio + matchedGeometry explodia tela inteira
/// ao recolher (vídeo 09:35). Recolhida anima só a largura
/// 340->58 e some com os ícones não-selecionados, um só vidro.
struct IlhaAbas: View {
    let abaAtiva: AbaApp
    @Binding var recolhida: Bool
    let escuro: Bool
    let avatarURL: URL?
    let tocar: (AbaApp) -> Void
    let criar: () -> Void
    @Namespace private var ilhaNS

    private var largura: CGFloat {
        recolhida
            ? CGFloat(jaci_token(Int32(TOKEN_ILHA_RECOLHIDA_LADO)))
            : CGFloat(jaci_token(Int32(TOKEN_ILHA_LARGURA_MAXIMA)))
    }
    private var altura: CGFloat {
        CGFloat(jaci_token(Int32(TOKEN_VIDRO_ALTURA_ILHA)))
    }

    var body: some View {
        HStack(spacing: 0) {
            item(.inicio, "Início", "house.fill")
            item(.shorts, "Shorts", "bolt.fill")
            if !recolhida {
                Button { criar() } label: {
                    Image(systemName: "plus.circle")
                        .font(.system(size: CGFloat(
                            jaci_token(Int32(TOKEN_ILHA_ICONE_OFICIAL)))))
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Criar")
            }
            itemVoce
        }
        .padding(.horizontal, CGFloat(jaci_token(Int32(TOKEN_ILHA_PADDING))))
        .frame(width: largura, height: altura)
        .clipped()
        .vidroCapsula(escuro: escuro,
                      raio: jaci_token(Int32(TOKEN_VIDRO_RAIO_ILHA)))
        .overlay(
            RoundedRectangle(
                cornerRadius: CGFloat(jaci_token(Int32(TOKEN_VIDRO_RAIO_ILHA))),
                style: .continuous)
                .stroke(.white.opacity(jaci_token(Int32(TOKEN_VIDRO_BORDA_OPACIDADE))))
        )
        .shadow(radius: CGFloat(jaci_token(Int32(TOKEN_VIDRO_SOMBRA_RAIO))),
                y: CGFloat(jaci_token(Int32(TOKEN_VIDRO_SOMBRA_Y))))
        .foregroundStyle(escuro ? .white : .primary)
        .frame(maxWidth: .infinity, alignment: .center)
        .offset(x: recolhida
            ? -(CGFloat(jaci_token(Int32(TOKEN_ILHA_LARGURA_MAXIMA)))
                - CGFloat(jaci_token(Int32(TOKEN_ILHA_RECOLHIDA_LADO)))) / 2
            : 0)
        .padding(.bottom, CGFloat(jaci_token(Int32(TOKEN_ILHA_MARGEM_BOTTOM))))
        .animation(springLiquidIlha(recolhida: recolhida), value: recolhida)
        .animation(springIlha(), value: abaAtiva)
    }

    @ViewBuilder private func item(
        _ aba: AbaApp, _ rotulo: String, _ icone: String) -> some View {
        if !recolhida || abaAtiva == aba {
            Button {
                // Recolhida: toque só expande, nunca volta à raiz.
                if recolhida {
                    withAnimation(springLiquidIlha(recolhida: false)) {
                        recolhida = false
                    }
                } else {
                    tocar(aba)
                }
            } label: {
                ZStack {
                    if abaAtiva == aba, !recolhida {
                        Capsule()
                            .fill((escuro ? Color.white : Color.primary).opacity(escuro
                                ? jaci_token(Int32(TOKEN_ILHA_SELECIONADO_ESCURO))
                                : jaci_token(Int32(TOKEN_ILHA_SELECIONADO_CLARO))))
                            .matchedGeometryEffect(id: "circulo-aba", in: ilhaNS)
                    }
                    Image(systemName: icone)
                        .font(.system(size: CGFloat(
                            jaci_token(Int32(TOKEN_ILHA_ICONE_OFICIAL)))))
                }
                .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(rotulo)
            .accessibilityAddTraits(abaAtiva == aba ? .isSelected : [])
        }
    }

    @ViewBuilder private var itemVoce: some View {
        if !recolhida || abaAtiva == .voce || abaAtiva == .music {
            Button {
                if recolhida {
                    withAnimation(springLiquidIlha(recolhida: false)) {
                        recolhida = false
                    }
                } else {
                    tocar(.voce)
                }
            } label: {
                ZStack {
                    if abaAtiva == .voce, !recolhida {
                        Capsule()
                            .fill((escuro ? Color.white : Color.primary).opacity(escuro
                                ? jaci_token(Int32(TOKEN_ILHA_SELECIONADO_ESCURO))
                                : jaci_token(Int32(TOKEN_ILHA_SELECIONADO_CLARO))))
                            .matchedGeometryEffect(id: "circulo-aba", in: ilhaNS)
                    }
                    if let avatarURL {
                        AsyncImage(url: avatarURL) { imagem in
                            imagem.resizable().scaledToFill()
                        } placeholder: {
                            Image(systemName: "person.crop.circle")
                        }
                        .frame(width: 27, height: 27)
                        .clipShape(Circle())
                    } else {
                        Image(systemName: "person.crop.circle")
                            .font(.system(size: CGFloat(
                                jaci_token(Int32(TOKEN_ILHA_ICONE_OFICIAL)))))
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Você")
            .accessibilityAddTraits(abaAtiva == .voce ? .isSelected : [])
        }
    }
}

/// Busca nativa (régua oficial): campo no topo com foco,
/// sugestões ao digitar (parse no Rust), toque busca.
/// Substitui o alerta Buscar/Cancelar do vídeo.
struct FolhaBusca: View {
    let buscar: (String) -> Void
    @State private var termo = ""
    @State private var sugestoes: [String] = []
    @FocusState private var focado: Bool
    @Environment(\.dismiss) private var fechar

    var body: some View {
        NavigationStack {
            // searchFocused é iOS 18+; deployment é 17.0.
            // No 17 a busca abre sem foco automático.
            if #available(iOS 18.0, *) {
                listaBusca.searchFocused($focado)
            } else {
                listaBusca
            }
        }
    }

    @ViewBuilder private var listaBusca: some View {
            List {
                if sugestoes.isEmpty {
                    Text("Digite pra ver sugestões")
                        .foregroundStyle(.secondary)
                }
                ForEach(sugestoes, id: \.self) { sugestao in
                    Button {
                        buscar(sugestao)
                    } label: {
                        Label(sugestao, systemImage: "magnifyingglass")
                            .foregroundStyle(.primary)
                    }
                }
            }
            .listStyle(.plain)
            .navigationTitle("Buscar")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancelar") { fechar() }
                }
            }
            .searchable(text: $termo, placement: .navigationBarDrawer(
                displayMode: .always), prompt: "Pesquisar no YouTube")
            .onSubmit(of: .search) {
                if !termo.trimmingCharacters(in: .whitespaces).isEmpty {
                    buscar(termo)
                }
            }
            .onChange(of: termo) { _, novo in
                Task { await carregarSugestoes(novo) }
            }
            .task {
                try? await Task.sleep(nanoseconds: 350_000_000)
                focado = true
            }
    }

    private func carregarSugestoes(_ texto: String) async {
        let limpo = texto.trimmingCharacters(in: .whitespaces)
        guard limpo.count >= 2 else { sugestoes = []; return }
        var componentes = URLComponents()
        componentes.scheme = "https"
        componentes.host = "suggestqueries.google.com"
        componentes.path = "/complete/search"
        componentes.queryItems = [
            URLQueryItem(name: "client", value: "youtube"),
            URLQueryItem(name: "ds", value: "yt"),
            URLQueryItem(name: "q", value: limpo),
        ]
        guard let url = componentes.url,
              let (dados, resposta) = try? await URLSession.shared.data(from: url),
              (resposta as? HTTPURLResponse)?.statusCode == 200,
              termo.trimmingCharacters(in: .whitespaces) == limpo
        else { return }
        let bruto = String(data: dados, encoding: .utf8) ?? ""
        let linhas = textoDoNucleo { jaci_sugestoes_busca(bruto, $0) }
        sugestoes = linhas.split(separator: "\n").map(String.init)
    }
}

/// Folha do + (Criar), régua oficial.
struct FolhaCria: View {
    let shorts: () -> Void
    let enviar: () -> Void
    let music: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Criar").font(.headline).padding(.bottom, 8)
            linha("bolt.fill", "Criar um Short", shorts)
            linha("arrow.up.circle", "Enviar um vídeo", enviar)
            linha("music.note", "YouTube Music", music)
            Spacer()
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func linha(
        _ icone: String, _ rotulo: String,
        _ acao: @escaping () -> Void) -> some View {
        Button(action: acao) {
            Label(rotulo, systemImage: icone)
                .font(.body)
                .frame(maxWidth: .infinity, minHeight: 44,
                       alignment: .leading)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
    }
}
