import SwiftUI
import WebKit
import AVFoundation
import CryptoKit

/// Aba viva do app: cada aba tem seu WKWebView mantido vivo
/// (cache de estado/scroll — trocar de aba não recarrega nem
/// mostra skeleton). Vídeo abre em overlay separado (player),
/// então a Home fica intacta atrás do miniplayer.
/// Regra de qual aba/chips/ilha mora no núcleo Rust; aqui é casca.
enum AbaApp: String, CaseIterable {
    case inicio, shorts, music, voce

    var codigo: Int32 {
        switch self {
        case .inicio: return 0
        case .shorts: return 1
        case .music: return 2
        case .voce: return 3
        }
    }

    var urlInicial: String {
        switch self {
        case .inicio: return String(cString: jaci_url_inicial())
        case .shorts: return "https://m.youtube.com/shorts"
        case .music: return "https://music.youtube.com/"
        case .voce: return "https://m.youtube.com/feed/you"
        }
    }

    static func de(codigo: Int32) -> AbaApp? {
        allCases.first { $0.codigo == codigo }
    }
}

enum EstadoPlayer {
    case oculto, expandido, mini
}

/// Ponte pra UI nativa alcançar as webviews e mostrar falha.
/// Dona das webviews vivas (abas + player) e do estado de chrome.
final class PonteWeb: ObservableObject {
    static let compartilhada = PonteWeb()

    @Published var abaAtiva: AbaApp = .inicio
    @Published var estadoPlayer: EstadoPlayer = .oculto
    @Published var ilhaRecolhida = false
    @Published var erroCarga: String?
    @Published private(set) var chavesCriadas: Set<String> = []
    @Published private(set) var snapshots: [String: UIImage] = [:]

    private var webs: [String: WKWebView] = [:]
    private var coordenadores: [String: Coordenador] = [:]
    private var regraBloqueio: WKContentRuleList?
    private var compilandoRegra = false
    private var preaqueceu = false
    /// Teto de abas vivas (Hyper/Conselho: SPA pesada, jetsam):
    /// player é papel separado; aba despejada guarda URL+scroll
    /// +snapshot e renasce restaurando, sem skeleton de aba nova.
    private let limiteAbasVivas = 3
    private var ordemUso: [String] = []
    private var estadoSalvo: [String: (url: URL, rolagem: CGFloat)] = [:]
    var recarregouAposCrash = false

    static let chavePlayer = "player"

    /// Webview em foco (download/diag/login): player aberto manda.
    var web: WKWebView? {
        estadoPlayer != .oculto ? webs[Self.chavePlayer] : webs[abaAtiva.rawValue]
    }
    var webAbaAtiva: WKWebView? { webs[abaAtiva.rawValue] }
    var webPlayer: WKWebView? { webs[Self.chavePlayer] }
    var playerCriado: Bool { webs[Self.chavePlayer] != nil }

    // MARK: - Criação preguiçosa (cache vivo)

    func webView(para chave: String) -> WKWebView {
        if let existente = webs[chave] {
            registrarUso(chave)
            return existente
        }
        if AbaApp(rawValue: chave) != nil { despejarSePreciso() }

        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)

        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.allowsPictureInPictureMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.websiteDataStore = .default() // login + cache HTTP em disco

        let coordenador = Coordenador(chave: chave, ponte: self)
        coordenadores[chave] = coordenador
        for nome in ["jaciVideo", "jaciShorts", "jaciMinimizar"] {
            config.userContentController.add(coordenador, name: nome)
        }
        if let regraBloqueio {
            config.userContentController.add(regraBloqueio)
        }

        config.userContentController.addUserScript(WKUserScript(
            source: "window.__jaciApp = true;",
            injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .page))

        // Snapshot único do OTA por abertura (todas as abas iguais).
        let pacote = AtualizadorOTA.pacoteParaAbertura()
        var tamanho = 0
        if let bytes = jaci_script_layout(&tamanho), tamanho > 0,
           let fonte = pacote.layout
            ?? String(data: Data(bytes: bytes, count: tamanho), encoding: .utf8) {
            config.userContentController.addUserScript(WKUserScript(
                source: fonte, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .page))
        }
        var tamanhoPlayer = 0
        if let bytes = jaci_script_player(&tamanhoPlayer), tamanhoPlayer > 0,
           let fonte = pacote.player
            ?? String(data: Data(bytes: bytes, count: tamanhoPlayer), encoding: .utf8) {
            config.userContentController.addUserScript(WKUserScript(
                source: fonte, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .page))
        }

        let web = WKWebView(frame: .zero, configuration: config)
        web.customUserAgent = String(cString: jaci_user_agent())
        web.navigationDelegate = coordenador
        web.uiDelegate = coordenador
        web.allowsBackForwardNavigationGestures = true
        web.scrollView.contentInsetAdjustmentBehavior = .never
        web.isOpaque = true
        web.backgroundColor = .systemBackground
        web.scrollView.backgroundColor = .systemBackground
        coordenador.observarRolagem(de: web)
        webs[chave] = web
        if !chavesCriadas.contains(chave) { chavesCriadas.insert(chave) }

        // Aba fora de foco nasce com mídia suspensa: pré-aquecer
        // Shorts/Music nunca toca áudio escondido.
        let emFoco = chave == abaAtiva.rawValue
        if !emFoco {
            web.setAllMediaPlaybackSuspended(true, completionHandler: nil)
        }

        if chave == AbaApp.inicio.rawValue {
            prepararBloqueioEcarregar(web, pacote: pacote)
        } else if let aba = AbaApp(rawValue: chave) {
            // Renasce onde estava (URL salva no despejo) ou na raiz.
            let destino = estadoSalvo[chave]?.url ?? URL(string: aba.urlInicial)
            if let destino { web.load(URLRequest(url: destino)) }
        }
        registrarUso(chave)
        return web
    }

    private func registrarUso(_ chave: String) {
        ordemUso.removeAll { $0 == chave }
        ordemUso.append(chave)
    }

    /// Despeja a aba inativa menos usada quando o teto estoura.
    private func despejarSePreciso() {
        let abasVivas = webs.keys.filter { AbaApp(rawValue: $0) != nil }
        guard abasVivas.count >= limiteAbasVivas else { return }
        guard let vitima = ordemUso.first(where: {
            AbaApp(rawValue: $0) != nil && $0 != abaAtiva.rawValue && webs[$0] != nil
        }), let web = webs[vitima] else { return }
        capturarSnapshot(vitima)
        if let url = web.url {
            estadoSalvo[vitima] = (url, web.scrollView.contentOffset.y)
        }
        web.stopLoading()
        web.setAllMediaPlaybackSuspended(true, completionHandler: nil)
        webs.removeValue(forKey: vitima)
        coordenadores.removeValue(forKey: vitima)
        chavesCriadas.remove(vitima)
        ordemUso.removeAll { $0 == vitima }
    }

    /// Scroll salvo da aba despejada, pra restaurar ao renascer.
    func rolagemSalva(_ chave: String) -> CGFloat? {
        estadoSalvo[chave]?.rolagem
    }

    /// Content blocker do núcleo Rust compilado uma vez e reusado
    /// em todas as webviews; primeira carga da Home espera a lista
    /// (teto 8 s), abas seguintes já nascem com ela.
    private func prepararBloqueioEcarregar(
        _ web: WKWebView, pacote: AtualizadorOTA.Pacote
    ) {
        func carregarInicial() {
            if web.url == nil, let u = URL(string: AbaApp.inicio.urlInicial) {
                web.load(URLRequest(url: u))
            }
        }
        guard !compilandoRegra else { carregarInicial(); return }
        compilandoRegra = true

        var filtrosAceitos: String? = nil
        if let filtrosOTA = pacote.filtros, jaci_definir_filtros(filtrosOTA) == 1 {
            filtrosAceitos = filtrosOTA
        }
        var tamanhoRegras = 0
        let ponteiroRegras: UnsafeMutablePointer<UInt8>?
        if let filtrosAceitos {
            ponteiroRegras = jaci_regras_webkit_de(filtrosAceitos, &tamanhoRegras)
                ?? jaci_regras_webkit(&tamanhoRegras)
        } else {
            ponteiroRegras = jaci_regras_webkit(&tamanhoRegras)
        }
        guard let ponteiro = ponteiroRegras, tamanhoRegras > 0 else {
            carregarInicial()
            return
        }
        let json = String(
            data: Data(bytes: ponteiro, count: tamanhoRegras), encoding: .utf8) ?? "[]"
        jaci_liberar_texto(ponteiro, tamanhoRegras)
        let identificador = "jaci-bloqueio-" + SHA256.hash(data: Data(json.utf8))
            .map { String(format: "%02x", $0) }.joined().prefix(16)
        guard let loja = WKContentRuleListStore.default() else {
            carregarInicial() // sem loja: motor Rust segue bloqueando
            return
        }
        loja.getAvailableContentRuleListIdentifiers { ids in
            for id in ids ?? [] where id.hasPrefix("jaci-bloqueio-") && id != identificador {
                loja.removeContentRuleList(forIdentifier: id) { _ in }
            }
        }
        var carregou = false
        let carregarUmaVez = {
            if !carregou { carregou = true; carregarInicial() }
        }
        loja.compileContentRuleList(
            forIdentifier: identificador, encodedContentRuleList: json
        ) { [weak self] lista, _ in
            if let lista {
                if let self {
                    self.regraBloqueio = lista
                    // Aplica também nas abas já criadas (vale do próximo load).
                    for existente in self.webs.values {
                        existente.configuration.userContentController.add(lista)
                    }
                }
            }
            carregarUmaVez()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { carregarUmaVez() }
    }

    /// Pré-aquece as outras abas depois da Home carregar, uma por
    /// vez e com mídia suspensa: primeira visita já vem pronta,
    /// sem skeleton e sem áudio escondido.
    func preaquecerAbas() {
        guard !preaqueceu else { return }
        preaqueceu = true
        let ordem: [AbaApp] = [.voce, .music] // Shorts é pesado/autoplay: nasce no 1º toque
        for (indice, aba) in ordem.enumerated() {
            DispatchQueue.main.asyncAfter(
                deadline: .now() + 1.5 * Double(indice + 1)
            ) { [weak self] in
                _ = self?.webView(para: aba.rawValue)
            }
        }
    }

    // MARK: - Troca de aba / player

    func capturarSnapshot(_ chave: String) {
        guard let web = webs[chave], web.bounds.width > 0 else { return }
        web.takeSnapshot(with: nil) { [weak self] imagem, _ in
            if let imagem { self?.snapshots[chave] = imagem }
        }
    }

    func trocarAba(_ aba: AbaApp) {
        if aba == abaAtiva {
            // Toque na aba atual volta ao topo, como o oficial.
            webAbaAtiva?.evaluateJavaScript(
                "window.scrollTo({top:0,behavior:'smooth'})", completionHandler: nil)
            ilhaRecolhida = false
            return
        }
        capturarSnapshot(abaAtiva.rawValue)
        let destino = webView(para: aba.rawValue)
        registrarUso(aba.rawValue)
        // Aba que sai suspende mídia (Shorts/Music não tocam atrás);
        // player em mini continua tocando por cima.
        webAbaAtiva?.setAllMediaPlaybackSuspended(true, completionHandler: nil)
        destino.setAllMediaPlaybackSuspended(false, completionHandler: nil)
        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
            abaAtiva = aba
            ilhaRecolhida = false
        }
    }

    func abrirVideo(_ url: URL) {
        let player = webView(para: Self.chavePlayer)
        player.setAllMediaPlaybackSuspended(false, completionHandler: nil)
        if player.url?.absoluteString != url.absoluteString {
            // Relacionado dentro do player: SPA, sem recarregar a
            // página; primeira abertura carrega de verdade.
            let jaNoPlayer = player.url?.host?.hasSuffix("youtube.com") == true
                && player.url?.path == "/watch"
            if jaNoPlayer {
                let js = "(()=>{const a=document.createElement('a');a.href=\(url.absoluteString.debugDescription);a.style.display='none';document.body.appendChild(a);a.click();a.remove();return true})()"
                player.evaluateJavaScript(js) { _, _ in
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                        if player.url?.absoluteString != url.absoluteString {
                            player.load(URLRequest(url: url))
                        }
                    }
                }
            } else {
                player.load(URLRequest(url: url))
            }
        }
        player.evaluateJavaScript(
            "window.__jaciMini&&window.__jaciMini(false)", completionHandler: nil)
        withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) {
            estadoPlayer = .expandido
            ilhaRecolhida = false
        }
    }

    func minimizarPlayer() {
        guard estadoPlayer == .expandido else { return }
        webPlayer?.evaluateJavaScript(
            "window.__jaciMini&&window.__jaciMini(true)", completionHandler: nil)
        withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) {
            estadoPlayer = .mini
        }
    }

    func expandirPlayer() {
        guard estadoPlayer == .mini else { return }
        webPlayer?.evaluateJavaScript(
            "window.__jaciMini&&window.__jaciMini(false)", completionHandler: nil)
        withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) {
            estadoPlayer = .expandido
        }
    }

    func fecharPlayer() {
        webPlayer?.evaluateJavaScript(
            "(()=>{document.querySelectorAll('video').forEach(v=>v.pause());"
            + "window.__jaciMini&&window.__jaciMini(false)})()",
            completionHandler: nil)
        webPlayer?.setAllMediaPlaybackSuspended(true, completionHandler: nil)
        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
            estadoPlayer = .oculto
        }
    }
}

/// Hospeda a webview viva da chave (aba ou player). SwiftUI só
/// posiciona; a webview nunca é recriada ao trocar de aba.
struct TelaWeb: UIViewRepresentable {
    let chave: String

    func makeUIView(context: Context) -> WKWebView {
        PonteWeb.compartilhada.webView(para: chave)
    }

    func updateUIView(_ web: WKWebView, context: Context) {}
}

final class Coordenador: NSObject, WKNavigationDelegate, WKUIDelegate,
    WKScriptMessageHandler {
    let chave: String
    weak var ponte: PonteWeb?
    private var observadorAudio: NSObjectProtocol?
    private var observacaoRolagem: NSKeyValueObservation?
    private var ultimoDeslocamento: CGFloat = 0
    private var deltaAcumulado: CGFloat = 0

    init(chave: String, ponte: PonteWeb) {
        self.chave = chave
        self.ponte = ponte
        super.init()
        observadorAudio = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification, object: nil, queue: .main
        ) { aviso in
            if let tipo = aviso.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
               tipo == AVAudioSession.InterruptionType.ended.rawValue {
                try? AVAudioSession.sharedInstance()
                    .setCategory(.playback, mode: .moviePlayback)
            }
        }
    }

    deinit {
        if let observadorAudio {
            NotificationCenter.default.removeObserver(observadorAudio)
        }
        observacaoRolagem?.invalidate()
    }

    /// Ilha recolhe ao rolar: KVO no contentOffset (delegate do
    /// scrollView é do WebKit, não mexer). Regra no Rust.
    func observarRolagem(de web: WKWebView) {
        observacaoRolagem = web.scrollView.observe(
            \.contentOffset, options: [.new]
        ) { [weak self] _, mudanca in
            guard let self, let novo = mudanca.newValue else { return }
            DispatchQueue.main.async { self.rolou(para: novo.y) }
        }
    }

    private func rolou(para deslocamento: CGFloat) {
        guard let ponte else { return }
        // Só a superfície em foco manda na ilha.
        let emFoco = (chave == PonteWeb.chavePlayer && ponte.estadoPlayer == .expandido)
            || (ponte.estadoPlayer != .expandido && chave == ponte.abaAtiva.rawValue)
        guard emFoco else {
            ultimoDeslocamento = deslocamento
            return
        }
        deltaAcumulado += deslocamento - ultimoDeslocamento
        ultimoDeslocamento = deslocamento
        let recolhe = jaci_ilha_recolhe(
            Double(deslocamento), Double(deltaAcumulado),
            ponte.ilhaRecolhida ? 1 : 0) == 1
        if recolhe != ponte.ilhaRecolhida {
            deltaAcumulado = 0
            withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
                ponte.ilhaRecolhida = recolhe
            }
        }
    }

    // MARK: - Ponte JS -> nativo

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        guard let ponte else { return }
        switch message.name {
        case "jaciVideo":
            if let texto = message.body as? String, let url = URL(string: texto) {
                ponte.abrirVideo(url)
            }
        case "jaciShorts":
            if let texto = message.body as? String, let url = URL(string: texto) {
                let shorts = ponte.webView(para: AbaApp.shorts.rawValue)
                if shorts.url?.absoluteString != url.absoluteString {
                    shorts.load(URLRequest(url: url))
                }
                ponte.trocarAba(.shorts)
            }
        case "jaciMinimizar":
            ponte.minimizarPlayer()
        default:
            break
        }
    }

    /// Hosts que ficam dentro do app (mesma regra nas duas portas).
    static func dentroDoApp(_ url: URL) -> Bool {
        guard let host = url.host else { return false }
        return ["youtube.com", "youtu.be", "google.com", "googlevideo.com"]
            .contains { host == $0 || host.hasSuffix("." + $0) }
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction,
                 windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = navigationAction.request.url {
            if Self.dentroDoApp(url) {
                webView.load(navigationAction.request)
            } else {
                UIApplication.shared.open(url)
            }
        }
        return nil
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        guard let url = navigationAction.request.url else {
            decisionHandler(.allow)
            return
        }
        let origem = webView.url?.absoluteString ?? "https://m.youtube.com/"
        if jaci_deve_bloquear_url(url.absoluteString, origem) == 1 {
            decisionHandler(.cancel)
            return
        }
        // Vídeo/Shorts tocado numa aba abre no overlay/aba certa,
        // nunca navega a aba por baixo (Home preservada). Cobre o
        // toque que a interceptação JS não pegou.
        if navigationAction.navigationType == .linkActivated,
           chave != PonteWeb.chavePlayer, let ponte {
            let abaDestino = jaci_aba_url(url.host ?? "", url.path)
            if abaDestino == 4 {
                decisionHandler(.cancel)
                ponte.abrirVideo(url)
                return
            }
            if abaDestino == 1, chave != AbaApp.shorts.rawValue {
                decisionHandler(.cancel)
                let shorts = ponte.webView(para: AbaApp.shorts.rawValue)
                shorts.load(URLRequest(url: url))
                ponte.trocarAba(.shorts)
                return
            }
        }
        if navigationAction.navigationType == .linkActivated, !Self.dentroDoApp(url) {
            UIApplication.shared.open(url)
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
                 withError error: Error) {
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain, ns.code == NSURLErrorCancelled { return }
        PonteWeb.compartilhada.erroCarga =
            "Não carregou (\(ns.localizedDescription)). Confira a conexão e tente de novo."
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!,
                 withError error: Error) {
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain, ns.code == NSURLErrorCancelled { return }
        PonteWeb.compartilhada.erroCarga =
            "A página falhou ao carregar (\(ns.localizedDescription))."
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        AtualizadorOTA.registrarFalha("processo web terminou")
        if PonteWeb.compartilhada.recarregouAposCrash {
            PonteWeb.compartilhada.erroCarga = "A página travou duas vezes. Toque em tentar de novo."
        } else {
            PonteWeb.compartilhada.recarregouAposCrash = true
            webView.reload()
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        PonteWeb.compartilhada.recarregouAposCrash = false
        PonteWeb.compartilhada.erroCarga = nil
        if chave == AbaApp.inicio.rawValue {
            PonteWeb.compartilhada.preaquecerAbas()
        }
        PonteWeb.compartilhada.capturarSnapshot(chave)
        if let rolagem = PonteWeb.compartilhada.rolagemSalva(chave), rolagem > 0 {
            webView.scrollView.setContentOffset(
                CGPoint(x: 0, y: rolagem), animated: false)
            webView.evaluateJavaScript(
                "window.scrollTo(0,\(Int(rolagem)))", completionHandler: nil)
        }
        let host = webView.url?.host ?? ""
        guard host == "youtube.com" || host.hasSuffix(".youtube.com") else { return }
        webView.evaluateJavaScript(
            "(()=>{try{return !!(window.__jaciPlayer||window.__jaciDiag)}catch(e){return false}})()"
        ) { valor, _ in
            if (valor as? Bool) == true {
                AtualizadorOTA.confirmarSaudavel()
            } else {
                AtualizadorOTA.registrarFalha("script não respondeu após carregar")
            }
        }
    }
}
