import SwiftUI
import WebKit
import AVFoundation
import CryptoKit

/// Casca: só hospeda o WKWebView, injeta o script do núcleo Rust e
/// traduz toque/gesto. Nenhuma regra de layout ou bloqueio mora aqui.
/// Ponte pra UI nativa alcançar a webview (download) e mostrar falha.
final class PonteWeb: ObservableObject {
    static let compartilhada = PonteWeb()
    weak var web: WKWebView?
    @Published var erroCarga: String?
    var recarregouAposCrash = false
}

struct TelaYouTube: UIViewRepresentable {
    func makeCoordinator() -> Coordenador { Coordenador() }

    func makeUIView(context: Context) -> WKWebView {
        // Áudio em segundo plano: configura a categoria, sem ativar
        // agora — o WebKit ativa no primeiro play (B25).
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)

        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.allowsPictureInPictureMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.websiteDataStore = .default() // login Google persiste

        config.userContentController.addUserScript(WKUserScript(
            source: "window.__jaciApp = true;",
            injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .page))

        // Snapshot único do OTA antes de montar (B42); a verificação
        // de atualização só roda depois (onAppear da casca).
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
        web.navigationDelegate = context.coordinator
        web.uiDelegate = context.coordinator
        web.allowsBackForwardNavigationGestures = true
        web.scrollView.contentInsetAdjustmentBehavior = .never
        web.isOpaque = true
        web.backgroundColor = .systemBackground
        web.scrollView.backgroundColor = .systemBackground
        PonteWeb.compartilhada.web = web

        // Regras content blocker geradas pelo núcleo Rust (adblock-rust).
        // Filtros do OTA alimentam regras E motor (B41).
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
        func carregarInicial() {
            if web.url == nil, let u = URL(string: String(cString: jaci_url_inicial())) {
                web.load(URLRequest(url: u))
            }
        }
        if let ponteiro = ponteiroRegras, tamanhoRegras > 0 {
            let json = String(
                data: Data(bytes: ponteiro, count: tamanhoRegras), encoding: .utf8) ?? "[]"
            jaci_liberar_texto(ponteiro, tamanhoRegras)
            let identificador = "jaci-bloqueio-" + SHA256.hash(data: Data(json.utf8))
                .map { String(format: "%02x", $0) }.joined().prefix(16)
            // default() devolve opcional: sem loja, carrega sem
            // content blocker (motor Rust segue bloqueando).
            guard let loja = WKContentRuleListStore.default() else {
                carregarInicial()
                return web
            }
            // Remove listas antigas acumuladas (B64).
            loja.getAvailableContentRuleListIdentifiers { ids in
                for id in ids ?? [] where id.hasPrefix("jaci-bloqueio-") && id != identificador {
                    loja.removeContentRuleList(forIdentifier: id) { _ in }
                }
            }
            // Primeiro load só depois da lista compilar (B64), com
            // teto de 8 s pra nunca travar a abertura.
            var carregou = false
            let carregarUmaVez = {
                if !carregou { carregou = true; carregarInicial() }
            }
            loja.compileContentRuleList(
                forIdentifier: identificador, encodedContentRuleList: json
            ) { lista, _ in
                if let lista { web.configuration.userContentController.add(lista) }
                carregarUmaVez()
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 8) { carregarUmaVez() }
        } else {
            carregarInicial()
        }
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {}

    final class Coordenador: NSObject, WKNavigationDelegate, WKUIDelegate {
        private var observadorAudio: NSObjectProtocol?

        override init() {
            super.init()
            observadorAudio = NotificationCenter.default.addObserver(
                forName: AVAudioSession.interruptionNotification, object: nil, queue: .main
            ) { aviso in
                // Fim de interrupção (ligação etc.): reafirma a categoria.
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
            // target=_blank passa pela MESMA allowlist (B58): externo
            // abre no Safari; interno carrega o pedido inteiro
            // (método/corpo preservados, não só a URL).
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
            // Bloqueio decidido no núcleo Rust (motor adblock-rust),
            // com a origem real da página.
            let origem = webView.url?.absoluteString ?? "https://m.youtube.com/"
            if jaci_deve_bloquear_url(url.absoluteString, origem) == 1 {
                decisionHandler(.cancel)
                return
            }
            if navigationAction.navigationType == .linkActivated, !Self.dentroDoApp(url) {
                UIApplication.shared.open(url)
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        }

        // Recuperação de falha (B59): nada de tela branca eterna.
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
                     withError error: Error) {
            let ns = error as NSError
            // Cancelamento por nova navegação não é falha do usuário.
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
            // Crash do processo web: recarrega uma vez; se repetir,
            // avisa em vez de loopar.
            // Crash com OTA sem saúde confirmada conta pro
            // circuit-breaker (rollback na próxima abertura).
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
            // Saúde do OTA: script do player tem que ter rodado
            // (__jaciPlayer/__jaciDiag). Ausente = falha do script;
            // presente confirma e zera o circuit-breaker.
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
}
