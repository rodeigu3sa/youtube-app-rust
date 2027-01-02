import SwiftUI
import WebKit

@main
struct YouTubeDoAndersonApp: App {
    @StateObject private var downloads = GerenciadorDownloads()
    @StateObject private var ponte = PonteWeb.compartilhada
    @State private var urlAtual = ""
    @State private var logado: Bool? = nil
    @State private var fonteLogin = "aguardando"
    @State private var mostrandoBusca = false
    @State private var termoBusca = ""
    @State private var inicioCarga = Date()
    @State private var primeiraCarga = true
    @State private var minimizado = false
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
    var emVideo: Bool { codigoRota == 2 }
    var emShorts: Bool { codigoRota == 1 }
    /// Login Google: chrome nativo some pra não competir com a
    /// tela de contas (nem fingir que é parte dela).
    var emLogin: Bool {
        let host = URL(string: urlAtual)?.host ?? ""
        return host == "accounts.google.com" || host.hasSuffix(".accounts.google.com")
    }

    // Alerts/folhas nunca simultâneos: prioridade fixa
    // diag > folha de qualidade > arquivo pronto > erro de carga
    // > aviso de download > login/busca. O que perdeu a vez
    // aparece quando o da frente fecha (fila, não descarte).
    private var algumaFolha: Bool {
        mostrandoDiag || downloads.mostrandoFolha || downloads.arquivoPronto != nil
    }
    private var ligacaoFolhaQualidade: Binding<Bool> {
        Binding(get: { downloads.mostrandoFolha && !mostrandoDiag },
                set: { downloads.mostrandoFolha = $0 })
    }
    private var ligacaoArquivoPronto: Binding<URL?> {
        Binding(get: {
                    (mostrandoDiag || downloads.mostrandoFolha)
                        ? nil : downloads.arquivoPronto
                },
                set: { downloads.arquivoPronto = $0 })
    }
    private var ligacaoErroCarga: Binding<Bool> {
        Binding(get: { ponte.erroCarga != nil && !algumaFolha },
                set: { if !$0 { ponte.erroCarga = nil } })
    }
    private var ligacaoAvisoDownload: Binding<Bool> {
        Binding(get: {
                    downloads.aviso != nil && ponte.erroCarga == nil && !algumaFolha
                },
                set: { if !$0 { downloads.aviso = nil } })
    }
    private var ligacaoAvisoLogin: Binding<Bool> {
        Binding(get: {
                    avisoLogin && ponte.erroCarga == nil
                        && downloads.aviso == nil && !algumaFolha
                },
                set: { avisoLogin = $0 })
    }
    private var ligacaoBusca: Binding<Bool> {
        Binding(get: {
                    mostrandoBusca && !avisoLogin && ponte.erroCarga == nil
                        && downloads.aviso == nil && !algumaFolha
                },
                set: { mostrandoBusca = $0 })
    }

    func ir(_ u: String) {
        guard let web = PonteWeb.compartilhada.web, let url = URL(string: u) else { return }
        minimizado = false // desminimiza mesmo na mesma rota (B23)
        if web.url?.absoluteString == u { return } // SPA: não recarrega mesma rota
        let mesmoSite = (url.host == "youtube.com" || url.host?.hasSuffix(".youtube.com") == true)
            && url.host != "music.youtube.com"
            && (web.url?.host == "youtube.com" || web.url?.host?.hasSuffix(".youtube.com") == true)
            && web.url?.host != "music.youtube.com"
        if mesmoSite {
            let js = "(()=>{const a=document.createElement('a');a.href=\(u.debugDescription);a.style.display='none';document.body.appendChild(a);a.click();a.remove();return true})()"
            web.evaluateJavaScript(js) { _, _ in
                // Não finge sucesso (B29): se o roteador ignorou o
                // clique sintético, carrega de verdade.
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

    /// PiP aguardando a Promise (B21); se rejeitar, fallback mini
    /// rolando até o vídeo antes de encolher (B22).
    func pip() {
        guard let web = PonteWeb.compartilhada.web else { return }
        geracaoPip += 1
        let geracao = geracaoPip
        Task { @MainActor in
            let js = """
            const v = window.__jaciVideoPrincipal ? window.__jaciVideoPrincipal()
                                                  : document.querySelector('video');
            if (!v) return 'sem-video';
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
            let texto = (resultado as? String) ?? "erro"
            ultimoPip = texto
            if texto.hasPrefix("pip") {
                // PiP entrou (mesmo tarde, depois de um mini de uma
                // tentativa anterior): desfaz o mini, nunca os dois.
                minimizado = false
            } else if geracao == geracaoPip {
                // Mini-player mostra o VÍDEO, não o topo/comentários.
                web.evaluateJavaScript(
                    "(()=>{const v=window.__jaciVideoPrincipal?window.__jaciVideoPrincipal():document.querySelector('video');"
                    + "const alvo=document.querySelector('#player-container-id,.player-container')||v;"
                    + "if(alvo)alvo.scrollIntoView({block:'start'});})()", completionHandler: nil)
                minimizado = true
                // O webkit pode entrar em PiP DEPOIS do timeout do
                // JS: confere de novo e desfaz o mini se entrou.
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                    let entrou = try? await web.evaluateJavaScript(
                        "(()=>{const v=window.__jaciVideoPrincipal?window.__jaciVideoPrincipal():document.querySelector('video');"
                        + "return !!((v&&v.webkitPresentationMode==='picture-in-picture')"
                        + "||document.pictureInPictureElement)})()")
                    if (entrou as? Bool) == true {
                        minimizado = false
                        ultimoPip = "pip-tardio"
                    }
                }
            }
        }
    }

    @ViewBuilder func aba(_ t: String, _ i: String, _ u: String) -> some View {
        Button { ir(u) } label: {
            VStack(spacing: 1) {
                Image(systemName: i).font(.system(size: 20))
                Text(t).font(.system(size: 10, weight: .medium))
            }.frame(maxWidth: .infinity, minHeight: 44)
        }
    }

    @ViewBuilder func chip(_ t: String, _ u: String) -> some View {
        Button { ir(u) } label: {
            Text(t).foregroundStyle(.primary).font(.subheadline.weight(.medium))
                .padding(.horizontal, 14).frame(minHeight: 44)
                .vidroCapsula(raio: 18)
        }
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

    var body: some Scene {
        WindowGroup {
            VStack(spacing: 0) {
                if !emVideo && !emShorts && !emLogin {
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
                    }.foregroundStyle(.primary).padding(.horizontal, 12)
                    ScrollView(.horizontal, showsIndicators: false) {
                        // Chips de vidro num container só (B56): morph
                        // do iOS 26 em vez de superfícies isoladas.
                        if #available(iOS 26.0, *), !reduzirTransparencia {
                            GlassEffectContainer(spacing: 8) { linhaChips }
                        } else {
                            linhaChips
                        }
                    }.frame(minHeight: 44)
                }
                ZStack {
                    TelaYouTube().frame(height: minimizado ? 240 : nil)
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
                    if downloads.progresso != nil {
                        VStack(spacing: 4) {
                            ProgressView("Baixando…", value: downloads.progresso ?? 0)
                            Button("Cancelar download") { downloads.cancelarDownload() }
                                .font(.caption.bold()).frame(minHeight: 44)
                        }.padding(.horizontal)
                            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
                    }
                }
                if minimizado {
                    HStack(spacing: 16) {
                        Button {
                            PonteWeb.compartilhada.web?.evaluateJavaScript(
                                "(()=>{const v=window.__jaciVideoPrincipal?window.__jaciVideoPrincipal():document.querySelector('video');if(v){v.paused?v.play():v.pause()}})()", completionHandler: nil)
                        } label: {
                            Image(systemName: "playpause.fill")
                                .frame(width: 44, height: 44)
                        }.accessibilityLabel("Pausar ou continuar")
                        Text("Mini-player (janela reduzida)").font(.caption.bold())
                        Spacer()
                        Button("Expandir") { minimizado = false }
                            .frame(minHeight: 44)
                    }.padding(.horizontal, 16).frame(minHeight: 44)
                }
                if (emVideo || emShorts) && !emLogin {
                    HStack(spacing: 12) {
                        if emVideo {
                            Button { pip() } label: {
                                Label("Minimizar (PiP)", systemImage: "pip.enter")
                                    .font(.caption.bold()).frame(minHeight: 44)
                            }
                        }
                        Spacer()
                        Button {
                            if let web = PonteWeb.compartilhada.web {
                                downloads.pedirOpcoes(da: web)
                            }
                        } label: {
                            Label("Download", systemImage: "arrow.down.circle.fill")
                                .font(.caption.bold()).frame(minHeight: 44)
                        }
                    }.padding(.horizontal, 16).frame(minHeight: 44)
                }
                if !emLogin {
                HStack {
                    aba("Início", "house.fill", "https://m.youtube.com/")
                    aba("Shorts", "bolt.fill", "https://m.youtube.com/shorts")
                    aba("Music", "music.note", "https://music.youtube.com/")
                    aba("Você", "person.crop.circle", "https://m.youtube.com/feed/you")
                }
                .padding(5).frame(minHeight: max(44, CGFloat(jaci_vidro(Int32(VIDRO_ALTURA_ILHA)))))
                .vidroCapsula(escuro: emShorts)
                .foregroundStyle(emShorts ? .white : .primary)
                .overlay(
                    RoundedRectangle(cornerRadius: CGFloat(jaci_vidro(Int32(VIDRO_RAIO_ILHA))))
                        .stroke(.white.opacity(Double(jaci_vidro(Int32(VIDRO_BORDA_OPACIDADE)))))
                )
                .shadow(radius: CGFloat(jaci_vidro(Int32(VIDRO_SOMBRA_RAIO))), y: CGFloat(jaci_vidro(Int32(VIDRO_SOMBRA_Y))))
                .padding(.horizontal, 24).padding(.vertical, 8)
                }
            }
            .background(emShorts ? Color.black : Color(.systemBackground))
            .onAppear {
                // OTA verifica DEPOIS do snapshot/montagem (B42).
                if !verificouOTA {
                    verificouOTA = true
                    AtualizadorOTA.verificar()
                }
            }
            .onReceive(relogio) { _ in tiqueRelogio() }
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
                    ponte.erroCarga = nil
                    PonteWeb.compartilhada.web?.reload()
                }
                Button("Fechar", role: .cancel) { ponte.erroCarga = nil }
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
            .sheet(item: ligacaoArquivoPronto, onDismiss: { downloads.arquivoPronto = nil }) { arquivo in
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
        if minimizado, !emVideo { minimizado = false } // B23
        if (web?.estimatedProgress ?? 0) > 0.85
            || Date().timeIntervalSince(inicioCarga) > 6 {
            if primeiraCarga { primeiraCarga = false }
        }
        tique += 1
        guard tique % 3 == 0, let web else { return }
        conferirLogin(web)
        // Diagnóstico só coleta com a folha aberta.
        if mostrandoDiag { coletarDiag(web) }
    }

    /// Login com fonte única (B1/B2/B3/B5): LOGGED_IN do JS manda;
    /// cookie só desempata quando o JS não sabe, exigindo SAPISID
    /// (SID sozinho não prova nada) em domínio exato/subdomínio —
    /// `fakeyoutube.com` não casa. Sem resposta por ~3 s fora de
    /// /watch e fora do login Google, mostra o Entrar.
    func conferirLogin(_ web: WKWebView) {
        let host = URL(string: urlAtual)?.host ?? ""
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
                          URL(string: urlAtual)?.host != "accounts.google.com" {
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
