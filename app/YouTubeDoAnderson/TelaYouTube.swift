import SwiftUI
import WebKit
import AVFoundation
import CryptoKit

/// Casca: só hospeda o WKWebView, injeta o script do núcleo Rust e
/// traduz toque/gesto. Nenhuma regra de layout ou bloqueio mora aqui.
/// Ponte pra UI nativa alcançar a webview (download).
final class PonteWeb {
    static let compartilhada = PonteWeb()
    weak var web: WKWebView?
}

struct TelaYouTube: UIViewRepresentable {
    func makeCoordinator() -> Coordenador { Coordenador() }

    func makeUIView(context: Context) -> WKWebView {
        // Áudio continua com a tela bloqueada / app em segundo plano.
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)

        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.allowsPictureInPictureMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.websiteDataStore = .default() // login Google persiste

        config.userContentController.addUserScript(WKUserScript(
            source: "window.__jaciApp = true;",
            injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .page))

        // Script de layout do núcleo Rust, antes da página desenhar.
        var tamanho = 0
        if let bytes = jaci_script_layout(&tamanho), tamanho > 0 {
            let dados = Data(bytes: bytes, count: tamanho)
            let fonte = AtualizadorOTA.scriptSalvo("script-layout.js")
                ?? String(data: dados, encoding: .utf8)
            if let fonte {
                let script = WKUserScript(
                    source: fonte, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .page)
                config.userContentController.addUserScript(script)
            }
        }

        // Script de player do núcleo (anúncio dentro do vídeo).
        var tamanhoPlayer = 0
        if let bytes = jaci_script_player(&tamanhoPlayer), tamanhoPlayer > 0,
           let fonte = AtualizadorOTA.scriptSalvo("script-player.js")
            ?? String(data: Data(bytes: bytes, count: tamanhoPlayer), encoding: .utf8) {
            config.userContentController.addUserScript(WKUserScript(
                source: fonte, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .page))
        }

        let web = WKWebView(frame: .zero, configuration: config)

        // Regras content blocker geradas pelo núcleo Rust (adblock-rust).
        var tamanhoRegras = 0
        let filtrosOTA = AtualizadorOTA.scriptSalvo("filtros.txt")
        let ponteiroRegras = filtrosOTA.map { jaci_regras_webkit_de($0, &tamanhoRegras) }
            ?? jaci_regras_webkit(&tamanhoRegras)
        if let ponteiro = ponteiroRegras, tamanhoRegras > 0 {
            let json = String(
                data: Data(bytes: ponteiro, count: tamanhoRegras), encoding: .utf8) ?? "[]"
            jaci_liberar_texto(ponteiro, tamanhoRegras)
            WKContentRuleListStore.default().compileContentRuleList(
                forIdentifier: "jaci-bloqueio-" + SHA256.hash(data: Data(json.utf8)).map { String(format: "%02x", $0) }.joined().prefix(16), encodedContentRuleList: json
            ) { lista, _ in
                if let lista { web.configuration.userContentController.add(lista) }
                if web.url == nil, let u = URL(string: String(cString: jaci_url_inicial())) { web.load(URLRequest(url: u)) }
            }
        }
        web.customUserAgent = String(cString: jaci_user_agent())
        web.navigationDelegate = context.coordinator
        web.uiDelegate = context.coordinator
        web.allowsBackForwardNavigationGestures = true
        web.scrollView.contentInsetAdjustmentBehavior = .never
        web.isOpaque = false
        web.backgroundColor = .systemBackground; web.scrollView.backgroundColor = .systemBackground

        PonteWeb.compartilhada.web = web
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
            if web.url == nil, let url = URL(string: String(cString: jaci_url_inicial())) { web.load(URLRequest(url: url)) }
        }
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {}

    final class Coordenador: NSObject, WKNavigationDelegate, WKUIDelegate {
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction,
                 windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = navigationAction.request.url { webView.load(URLRequest(url: url)) }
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
            // Bloqueio decidido no núcleo Rust (motor adblock-rust).
            if jaci_deve_bloquear_url(url.absoluteString, "https://m.youtube.com/") == 1 {
                decisionHandler(.cancel)
                return
            }
            // Link externo abre fora; YouTube/Google ficam dentro.
            let dentro = ["youtube.com", "youtu.be", "google.com", "googlevideo.com"]
            if navigationAction.navigationType == .linkActivated,
               let host = url.host,
               !dentro.contains(where: { host == $0 || host.hasSuffix("." + $0) }) {
                UIApplication.shared.open(url)
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        }
    }
}
