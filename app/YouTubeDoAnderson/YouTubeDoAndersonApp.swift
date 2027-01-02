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
    @State private var termoBusca = ""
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
    private let relogio = Timer.publish(every: 0.8, on: .main, in: .common).autoconnect()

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
    /// Chip ativo derivado da rota da aba (reset automático ao
    /// navegar; nenhum estado solto pra dessincronizar).
    var chipAtivo: String {
        guard let url = URL(string: urlAbaAtual) else { return "" }
        if url.host == "music.youtube.com" { return "Música" }
        switch url.path {
        case "/", "": return "Início"
        case "/feed/subscriptions": return "Inscrições"
        case "/podcasts": return "Podcasts"
        case "/feed/trending": return "Mais"
        case "/results":
            return (url.query ?? "").contains("ao+vivo") ? "Ao vivo" : ""
        default: return ""
        }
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
        return host == "accounts.google.com" || host.hasSuffix(".accounts.google.com")
    }

    // Alerts/folhas nunca simultâneos: prioridade fixa
    // diag > folha de qualidade > arquivo pronto > erro de carga
    // > aviso de download > login/busca. O que perdeu a vez
    // aparece quando o da frente fecha (fila, não descarte).
    private var algumaFolha: Bool {
        mostrandoDiag || downloads.mostrandoFolha || downloads.arquivoPronto != nil
    }
    // Setters mascarados NÃO apagam a fila: quando o SwiftUI põe
    // false/nil porque outro alerta tomou a frente (get mascarado),
    // o valor guardado continua esperando a vez.
    private var ligacaoFolhaQualidade: Binding<Bool> {
        Binding(get: { downloads.mostrandoFolha && !mostrandoDiag },
                set: { if $0 || !mostrandoDiag { downloads.mostrandoFolha = $0 } })
    }
    private var ligacaoArquivoPronto: Binding<URL?> {
        Binding(get: {
                    (mostrandoDiag || downloads.mostrandoFolha)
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
    private var ligacaoBusca: Binding<Bool> {
        Binding(get: {
                    mostrandoBusca && !avisoLogin && ponte.erroCarga == nil
                        && downloads.aviso == nil && !algumaFolha
                },
                set: { if $0 || (!avisoLogin && ponte.erroCarga == nil
                    && downloads.aviso == nil && !algumaFolha) {
                    mostrandoBusca = $0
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
        let mesmoSite = (url.host == "youtube.com" || url.host?.hasSuffix(".youtube.com") == true)
            && url.host != "music.youtube.com"
            && (web.url?.host == "youtube.com" || web.url?.host?.hasSuffix(".youtube.com") == true)
            && web.url?.host != "music.youtube.com"
        if mesmoSite {
            let js = "(()=>{const a=document.createElement('a');a.href=\(u.debugDescription);a.style.display='none';document.body.appendChild(a);a.click();a.remove();return true})()"
            web.evaluateJavaScript(js) { _, _ in
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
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
            return
        }
        ponte.ilhaRecolhida = false
        guard let web = ponte.webAbaAtiva,
              let raiz = URL(string: aba.urlInicial) else { return }
        if web.url?.path != raiz.path || web.url?.host != raiz.host {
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
                  setTimeout(() => fim(v.webkitPresentationMode === 'picture-in-picture'), 800);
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
            guard geracao == geracaoPip else { return } // geração velha não manda
            let texto = (resultado as? String) ?? "erro"
            ultimoPip = texto
            if texto.hasPrefix("pip") {
                // PiP entrou: player some da tela (nunca PiP + mini).
                ponte.estadoPlayer = .oculto
            } else if geracao == geracaoPip {
                ponte.minimizarPlayer()
                // O webkit pode entrar em PiP DEPOIS do timeout do
                // JS: confere de novo e desfaz o mini se entrou.
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                    guard geracao == geracaoPip, ponte.estadoPlayer == .mini else { return }
                    let entrou = try? await web.evaluateJavaScript(
                        "(()=>{const v=window.__jaciVideoPrincipal?window.__jaciVideoPrincipal():document.querySelector('video');"
                        + "return !!((v&&v.webkitPresentationMode==='picture-in-picture')"
                        + "||document.pictureInPictureElement)})()")
                    if (entrou as? Bool) == true, geracao == geracaoPip {
                        ponte.estadoPlayer = .oculto
                        ultimoPip = "pip-tardio"
                    }
                }
            }
        }
    }

    @ViewBuilder func chip(_ t: String, _ u: String) -> some View {
        let ativo = chipAtivo == t
        Button {
            ir(u)
        } label: {
            Text(t)
                .foregroundStyle(ativo ? Color.white : Color.primary)
                .font(.subheadline.weight(.medium))
                .padding(.horizontal, 14).frame(minHeight: 44)
                .background(ativo ? Color.black : Color.clear, in: Capsule())
                .vidroCapsula(raio: 18)
        }.buttonStyle(.plain)
    }

    @ViewBuilder var linhaChips: some View {
        HStack(spacing: 8) {
            chip("Início", "https://m.youtube.com/")
            chip("Inscrições", "https://m.youtube.com/feed/subscriptions")
            chip("Música", "https://music.youtube.com/")
            chip("Ao vivo", "https://m.youtube.com/results?search_query=ao+vivo&sp=EgJAAQ%253D%253D")
            chip("Podcasts", "https://m.youtube.com/podcasts")
            chip("Mais", "https://m.youtube.com/feed/trending")
        }.padding(.horizontal, 12).frame(minHeight: 44)
    }

    /// Player overlay: expandido cobre as abas (Home viva atrás),
    /// mini é cartão arrastável no canto; deslizar a barra do
    /// player (ou o vídeo, via ponte JS) minimiza sem sair.
    @ViewBuilder func playerOverlay(tamanho: CGSize) -> some View {
        if ponte.playerCriado, ponte.estadoPlayer != .oculto {
            let mini = ponte.estadoPlayer == .mini
            VStack(spacing: 0) {
                if !mini {
                    HStack(spacing: 10) {
                        Capsule().fill(.secondary.opacity(0.5))
                            .frame(width: 40, height: 5)
                        Spacer()
                        Button { ponte.minimizarPlayer() } label: {
                            Label("Minimizar", systemImage: "chevron.down")
                                .font(.caption.bold()).frame(minHeight: 44)
                                .padding(.horizontal, 10).vidroCapsula(raio: 18)
                        }
                        Button { pip() } label: {
                            Label("PiP", systemImage: "pip.enter")
                                .font(.caption.bold()).frame(minHeight: 44)
                                .padding(.horizontal, 10).vidroCapsula(raio: 18)
                        }
                        Button {
                            if let web = ponte.webPlayer {
                                downloads.pedirOpcoes(da: web)
                            }
                        } label: {
                            Label("Download", systemImage: "arrow.down.circle.fill")
                                .font(.caption.bold()).frame(minHeight: 44)
                                .padding(.horizontal, 10).vidroCapsula(raio: 18)
                        }
                    }
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 12)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 12)
                            .onChanged { gesto in
                                ponte.arrastandoPlayer = true
                                ponte.deslocamentoArrastoPlayer =
                                    max(0, gesto.translation.height)
                            }
                            .onEnded { gesto in
                                ponte.arrastandoPlayer = false
                                // Limiar ou velocidade (projeção do
                                // gesto) minimiza; senão volta animado.
                                if gesto.translation.height > 90
                                    || gesto.predictedEndTranslation.height > 180 {
                                    ponte.deslocamentoArrastoPlayer = 0
                                    ponte.minimizarPlayer()
                                } else {
                                    withAnimation(.spring(
                                        response: 0.35, dampingFraction: 0.85)) {
                                        ponte.deslocamentoArrastoPlayer = 0
                                    }
                                }
                            }
                    )
                }
                TelaWeb(chave: PonteWeb.chavePlayer)
                    .frame(
                        width: mini ? 216 : tamanho.width,
                        height: mini ? 128 : nil)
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
                        DragGesture(minimumDistance: 8)
                            .onChanged { gesto in
                                arrastoMini = CGSize(
                                    width: min(0, max(-(tamanho.width - 240),
                                                      arrastoMiniBase.width
                                                        + gesto.translation.width)),
                                    height: min(40, max(-(tamanho.height - 320),
                                                        arrastoMiniBase.height
                                                          + gesto.translation.height)))
                            }
                            .onEnded { _ in arrastoMiniBase = arrastoMini }
                    )
                }
            }
            .frame(
                width: mini ? 216 : tamanho.width,
                height: mini ? 172 : tamanho.height)
            .background(Color(.systemBackground))
            .clipShape(RoundedRectangle(cornerRadius: mini ? 16 : 0))
            .shadow(radius: mini ? 18 : 0, y: mini ? 6 : 0)
            .offset(
                x: mini ? arrastoMini.width : 0,
                y: mini ? arrastoMini.height : ponte.deslocamentoArrastoPlayer)
            .frame(
                maxWidth: .infinity, maxHeight: .infinity,
                alignment: mini ? .bottomTrailing : .center)
            .padding(.trailing, mini ? 12 : 0)
            .padding(.bottom, mini ? 92 : 0)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    var body: some Scene {
        WindowGroup {
            GeometryReader { geo in
                ZStack(alignment: .bottom) {
                    VStack(spacing: 0) {
                        if mostrarTopo {
                    HStack(spacing: 4) {
                        Button { ir("https://m.youtube.com/") } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "play.rectangle.fill")
                                    .foregroundStyle(.red).font(.title2)
                                Text("YouTube").font(.headline)
                            }.frame(minHeight: 44)
                        }.accessibilityLabel("YouTube, início")
                        Spacer(minLength: 0)
                        Button { ir("https://music.youtube.com/") } label: {
                            Label("Music", systemImage: "music.note")
                                .font(.subheadline.bold()).frame(minHeight: 44)
                        }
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
                        Button { mostrandoBusca = true } label: {
                            Image(systemName: "magnifyingglass")
                                .frame(width: 44, height: 44)
                        }.accessibilityLabel("Buscar")
                        Button { ir("https://m.youtube.com/feed/notifications") } label: {
                            Image(systemName: "bell").frame(width: 44, height: 44)
                        }.accessibilityLabel("Notificações")
                        Button { mostrandoDiag = true } label: {
                            Image(systemName: "info.circle").frame(width: 44, height: 44)
                        }.accessibilityLabel("Diagnóstico")
                    }.foregroundStyle(.primary).tint(.primary).padding(.horizontal, 12)
                        }
                        if mostrarChips {
                            ScrollView(.horizontal, showsIndicators: false) {
                                if #available(iOS 26.0, *), !reduzirTransparencia {
                                    GlassEffectContainer(spacing: 8) { linhaChips }
                                } else {
                                    linhaChips
                                }
                            }.frame(minHeight: 44)
                        }
                        ZStack {
                            // Abas vivas: trocar de aba só troca o foco,
                            // estado/scroll ficam (cache, sem skeleton).
                            ForEach(AbaApp.allCases, id: \.rawValue) { aba in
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
                            if primeiraCarga {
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
                        }
                        .padding(.bottom, emLogin ? 0 : 86)
                    }
                    .animation(.easeInOut(duration: 0.25), value: ponte.abaAtiva)
                    // Durante o arrasto, a área revelada atrás do
                    // player não recebe toque nas abas.
                    if ponte.arrastandoPlayer {
                        Color.clear
                            .contentShape(Rectangle())
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    playerOverlay(tamanho: geo.size)
                    // Progresso/cancelar e busca de opções ACIMA do player.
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
                    if !emLogin, ponte.estadoPlayer != .expandido {
                        IlhaAbas(
                            abaAtiva: ponte.abaAtiva,
                            recolhida: $ponte.ilhaRecolhida,
                            escuro: emShorts,
                            tocar: tocarAba)
                    }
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
            .onChange(of: geo.size) { _, tamanho in
                // Rotação/redimensionamento: mini reclampa na tela.
                arrastoMini = CGSize(
                    width: min(0, max(-(tamanho.width - 240), arrastoMini.width)),
                    height: min(40, max(-(tamanho.height - 320), arrastoMini.height)))
                arrastoMiniBase = arrastoMini
            }
            .onChange(of: mostrandoDiag) { _, aberto in
                if aberto, let web = PonteWeb.compartilhada.web {
                    coletarDiag(web)
                }
            }
            .alert("Login Google", isPresented: ligacaoAvisoLogin) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("Google pode bloquear login em WKWebView (disallowed_useragent). ASWebAuthenticationSession não compartilha cookies com o app, então não fingimos essa rota. Tente dentro do app; se bloquear, use sem login ou Safari.")
            }
            .alert("Buscar", isPresented: ligacaoBusca) {
                TextField("Pesquisar no YouTube", text: $termoBusca)
                Button("Buscar") {
                    // Escapa & = + ? # (B30): "rock & roll" inteiro.
                    let permitidos = CharacterSet.urlQueryAllowed
                        .subtracting(CharacterSet(charactersIn: "&+=?#"))
                    let q = termoBusca.addingPercentEncoding(
                        withAllowedCharacters: permitidos) ?? ""
                    ir("https://m.youtube.com/results?search_query=" + q)
                }
                Button("Cancelar", role: .cancel) {}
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
            .sheet(isPresented: $mostrandoDiag) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Diagnóstico").font(.headline)
                    Text(diagTexto).font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                    Spacer()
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
           webInicio.estimatedProgress > 0.85
            || Date().timeIntervalSince(inicioCarga) > 6 {
            if primeiraCarga { primeiraCarga = false }
        }
        tique += 1
        guard tique % 3 == 0, let web else { return }
        if let webAba = PonteWeb.compartilhada.webAbaAtiva {
            conferirLogin(webAba)
        }
        // Diagnóstico só coleta com a folha aberta.
        if mostrandoDiag { coletarDiag(web) }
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
                          Date().timeIntervalSince(desde) > 3,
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
            cache abas vivas: \(ponte.chavesCriadas.sorted().joined(separator: ",")) origens=\(ponte.origens)             aba=\(ponte.abaAtiva.rawValue) player=\(ponte.estadoPlayer)             ilhaRecolhida=\(ponte.ilhaRecolhida)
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
    @Environment(\.accessibilityReduceTransparency)
    private var reduzirTransparencia

    @ViewBuilder func body(content: Content) -> some View {
        let raioFinal = raio.map { CGFloat($0) } ?? CGFloat(jaci_vidro(Int32(VIDRO_RAIO_ILHA)))
        let forma = RoundedRectangle(cornerRadius: raioFinal)
        if #available(iOS 26.0, *), !reduzirTransparencia {
            if escuro {
                // Vidro tingido escuro, não sólido preto (B56).
                content.glassEffect(
                    .regular.tint(.black.opacity(0.55)), in: forma)
            } else {
                content.glassEffect(
                    .regular.tint(.white.opacity(Double(jaci_vidro(Int32(VIDRO_TRANSPARENCIA))) * 0.5)),
                    in: forma)
            }
        } else if escuro {
            content
                .background(.ultraThinMaterial, in: forma)
                .background(
                    Color.black.opacity(reduzirTransparencia ? 0.88 : 0.55),
                    in: forma)
                .overlay(forma.stroke(.white.opacity(0.18)))
        } else if reduzirTransparencia {
            content
                .background(Color(.secondarySystemBackground), in: forma)
                .overlay(forma.stroke(.primary.opacity(0.12)))
        } else {
            content
                .background(.ultraThinMaterial, in: forma)
                .overlay(forma.stroke(.primary.opacity(0.08)))
        }
    }
}

extension View {
    func vidroCapsula(escuro: Bool = false, raio: Double? = nil) -> some View {
        modifier(VidroCapsula(escuro: escuro, raio: raio))
    }
}

/// Ilha flutuante em overlay (recolher não redimensiona a
/// webview): expandida com círculo que desliza entre abas;
/// recolhida vira só o círculo da aba atual, toque expande.
struct IlhaAbas: View {
    let abaAtiva: AbaApp
    @Binding var recolhida: Bool
    let escuro: Bool
    let tocar: (AbaApp) -> Void
    @Namespace private var ilhaNS

    var body: some View {
        Group {
            if recolhida {
                Button {
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
                        recolhida = false
                    }
                } label: {
                    ZStack {
                        // Círculo da aba desliza (matchedGeometry) da
                        // ilha expandida pra recolhida; no escuro é
                        // branco com sombra, ícone preto por cima.
                        Circle()
                            .fill(escuro ? Color.white : Color.primary.opacity(0.08))
                            .matchedGeometryEffect(id: "circulo-aba", in: ilhaNS)
                            .shadow(radius: escuro ? 10 : 4, y: 3)
                        Image(systemName: icone(abaAtiva))
                            .font(.system(size: 20))
                            .foregroundStyle(escuro ? Color.black : Color.primary)
                    }
                    .frame(width: 52, height: 52)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Expandir barra de abas")
                .padding(5)
                .vidroCapsula(escuro: escuro)
                .shadow(radius: CGFloat(jaci_vidro(Int32(VIDRO_SOMBRA_RAIO))),
                        y: CGFloat(jaci_vidro(Int32(VIDRO_SOMBRA_Y))))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 24)
            } else {
                HStack {
                    aba(.inicio, "Início", "house.fill")
                    aba(.shorts, "Shorts", "bolt.fill")
                    aba(.music, "Music", "music.note")
                    aba(.voce, "Você", "person.crop.circle")
                }
                .padding(5)
                .frame(minHeight: max(44, CGFloat(jaci_vidro(Int32(VIDRO_ALTURA_ILHA)))))
                .vidroCapsula(escuro: escuro)
                .overlay(
                    RoundedRectangle(cornerRadius: CGFloat(jaci_vidro(Int32(VIDRO_RAIO_ILHA))))
                        .stroke(.white.opacity(Double(jaci_vidro(Int32(VIDRO_BORDA_OPACIDADE)))))
                )
                .shadow(radius: CGFloat(jaci_vidro(Int32(VIDRO_SOMBRA_RAIO))),
                        y: CGFloat(jaci_vidro(Int32(VIDRO_SOMBRA_Y))))
                .padding(.horizontal, 24)
            }
        }
        .foregroundStyle(escuro ? .white : .primary)
        .scaleEffect(recolhida
            ? CGFloat(jaci_vidro(Int32(VIDRO_ESCALA_RECOLHIDA))) : 1,
            anchor: .leading)
        .padding(.bottom, 8)
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: recolhida)
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: abaAtiva)
    }

    @ViewBuilder func aba(_ aba: AbaApp, _ t: String, _ i: String) -> some View {
        let selecionada = abaAtiva == aba
        Button { tocar(aba) } label: {
            ZStack {
                if selecionada {
                    Capsule()
                        .fill(Color.primary.opacity(escuro ? 0.22 : 0.08))
                        .matchedGeometryEffect(id: "circulo-aba", in: ilhaNS)
                }
                VStack(spacing: 1) {
                    Image(systemName: i).font(.system(size: 20))
                    Text(t).font(.system(size: 10, weight: .medium))
                }
            }.frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(t)
        .accessibilityAddTraits(selecionada ? .isSelected : [])
    }

    func icone(_ aba: AbaApp) -> String {
        switch aba {
        case .inicio: return "house.fill"
        case .shorts: return "bolt.fill"
        case .music: return "music.note"
        case .voce: return "person.crop.circle"
        }
    }
}
