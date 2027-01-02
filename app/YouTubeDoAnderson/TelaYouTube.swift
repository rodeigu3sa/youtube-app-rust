import SwiftUI
import WebKit
import AVFoundation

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

/// Springs dos tokens Rust (response/damping provados; a
/// conversão duration/bounce liquid-rust está declarada no núcleo).
func springIlha() -> Animation {
    .spring(response: jaci_token(Int32(TOKEN_SPRING_ILHA_RESPOSTA)),
            dampingFraction: jaci_token(Int32(TOKEN_SPRING_ILHA_AMORTECIMENTO)))
}
func springPlayer() -> Animation {
    .spring(response: jaci_token(Int32(TOKEN_SPRING_PLAYER_RESPOSTA)),
            dampingFraction: jaci_token(Int32(TOKEN_SPRING_PLAYER_AMORTECIMENTO)))
}

/// Springs liquid-rust da ilha: duration/bounce dos tokens
/// expandir/colapsar convertidos no núcleo (aproximação
/// declarada em vidro.rs). Aba/player seguem nos springs
/// response/damping provados acima, sem misturar modelos.
func springLiquidIlha(recolhida: Bool) -> Animation {
    .spring(
        response: jaci_spring_resposta(jaci_token(
            recolhida ? Int32(TOKEN_LIQUID_SPRING_COLAPSAR_DURACAO)
                : Int32(TOKEN_LIQUID_SPRING_EXPANDIR_DURACAO))),
        dampingFraction: jaci_spring_amortecimento(jaci_token(
            recolhida ? Int32(TOKEN_LIQUID_SPRING_COLAPSAR_BOUNCE)
                : Int32(TOKEN_LIQUID_SPRING_EXPANDIR_BOUNCE))))
}

/// Ponte pra UI nativa alcançar as webviews e mostrar falha.
/// Dona das webviews vivas (abas + player) e do estado de chrome.
final class PonteWeb: ObservableObject {
    static let compartilhada = PonteWeb()

    @Published var abaAtiva: AbaApp = .inicio
    @Published var estadoPlayer: EstadoPlayer = .oculto
    @Published var ilhaRecolhida = false
    /// Avatar real da conta (ilha oficial), colhido pelo JS.
    @Published var avatarURL: URL?
    @Published var erroCarga: String?
    /// Chave dona do erro (retry recarrega ESTA webview, não outra).
    @Published var erroCargaChave: String?
    @Published private(set) var chavesCriadas: Set<String> = []
    @Published private(set) var snapshots: [String: UIImage] = [:]
    /// Abas renascendo do despejo: snapshot cobre até o didFinish.
    @Published private(set) var renascendo: Set<String> = []
    /// Arrasto do player expandido (barra nativa ou gesto no vídeo
    /// via ponte JS): offset + trava de toque atrás.
    @Published var deslocamentoArrastoPlayer: CGFloat = 0
    @Published var arrastandoPlayer = false
    /// Geração do player: abrir/fechar invalida PiP assíncrono
    /// pendente (resultado velho não minimiza/some vídeo novo).
    private(set) var geracaoPlayer = 0
    /// PiP entrou pela nossa rota: só então sair do PiP volta mini
    /// (fechar o player não ressuscita como mini no evento tardio).
    var pipAtivo = false
    /// Music tocava antes do vídeo: volta a tocar ao fechar
    /// (exceto se a aba ativa virou Shorts — áudio duplo não).
    private var musicTocavaAntesDoVideo = false
    /// Geração por chave dos snapshots assíncronos: captura velha
    /// não cobre renascimento novo nem ressuscita após didFinish.
    private var geracaoSnapshot: [String: Int] = [:]

    private var webs: [String: WKWebView] = [:]
    private var coordenadores: [String: Coordenador] = [:]
    private var regraBloqueio: WKContentRuleList?
    private var compilandoRegra = false
    private var preaqueceu = false
    /// Teto de abas vivas (Hyper/Conselho: SPA pesada, jetsam):
    /// player é papel separado; aba despejada guarda URL+scroll
    /// +snapshot e renasce restaurando, sem skeleton de aba nova.
    // Tetos/proteção/vítima do LRU: tokens + decisão no Rust
    // (despejarSePreciso abaixo).
    private var ordemUso: [String] = []
    private var estadoSalvo: [String: (url: URL, rolagem: CGFloat)] = [:]
    /// Origem registrada de cada webview (de onde foi aberta).
    private(set) var origens: [String: String] = [:]
    var recarregouAposCrash: Set<String> = []
    /// Chaves que travaram 2x sem didFinish depois: fora de foco
    /// não alerta por cima de outra aba, mas ao focar a aba o
    /// erroCarga com retry aparece (Home morta não fica muda).
    /// Limpa no didFinish (retry que carregou) ou no despejo
    /// (webview destruída renasce carregando do zero).
    var travouDuasVezes: Set<String> = []

    static let chavePlayer = "player"

    /// Webview em foco (download/diag/login): player aberto manda.
    var web: WKWebView? {
        estadoPlayer != .oculto ? webs[Self.chavePlayer] : webs[abaAtiva.rawValue]
    }
    var webAbaAtiva: WKWebView? { webs[abaAtiva.rawValue] }
    var webPlayer: WKWebView? { webs[Self.chavePlayer] }
    var playerCriado: Bool { webs[Self.chavePlayer] != nil }

    /// Webview existente SEM criar e SEM registrar uso: timer/diag
    /// consultam sem recriar a Home nem bagunçar o LRU.
    func webExistente(_ chave: String) -> WKWebView? { webs[chave] }

    // MARK: - Criação preguiçosa (cache vivo)

    func webView(para chave: String) -> WKWebView {
        if let existente = webs[chave] {
            registrarUso(chave)
            return existente
        }
        despejarSePreciso(paraCriar: chave)

        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)

        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.allowsPictureInPictureMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.websiteDataStore = .default() // login + cache HTTP em disco

        let coordenador = Coordenador(chave: chave, ponte: self)
        coordenadores[chave] = coordenador
        for nome in ["jaciVideo", "jaciShorts", "jaciMinimizar",
                     "jaciAba", "jaciArrastar", "jaciPipSaiu", "jaciAvatar"] {
            config.userContentController.add(coordenador, name: nome)
        }
        if let regraBloqueio {
            config.userContentController.add(regraBloqueio)
        }

        config.userContentController.addUserScript(WKUserScript(
            source: "window.__jaciApp = true;",
            injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .page))

        // Config especificada pelo Rust (tokens) pro JS consumir:
        // gesto/vidro iguais nos dois lados, sem número duplicado.
        // transparenciaJS é o alpha CSS .72 do vidro JS (token
        // próprio), não o slider .5 do glassEffect nativo.
        let configJS = "window.__jaciConfig={"
            + "transparenciaJS:\(jaci_token(Int32(TOKEN_VIDRO_ALPHA_JS))),"
            + "vidroAltura:\(jaci_token(Int32(TOKEN_VIDRO_ALTURA_ILHA))),"
            + "vidroRaio:\(jaci_token(Int32(TOKEN_VIDRO_RAIO_ILHA))),"
            + "vidroBlur:\(jaci_token(Int32(TOKEN_VIDRO_BLUR_FALLBACK))),"
            + "vidroSaturate:\(jaci_token(Int32(TOKEN_VIDRO_SATURATE_FALLBACK))),"
            + "gestoDyMinimo:\(jaci_token(Int32(TOKEN_GESTO_JS_DY_MINIMO))),"
            + "gestoRazaoVertical:\(jaci_token(Int32(TOKEN_GESTO_JS_RAZAO_VERTICAL))),"
            + "gestoScrollTopo:\(jaci_token(Int32(TOKEN_GESTO_JS_SCROLL_TOPO))),"
            + "gestoLimiarDy:\(jaci_token(Int32(TOKEN_GESTO_LIMIAR_DY)))};"
        config.userContentController.addUserScript(WKUserScript(
            source: configJS,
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
        origens[chave] = abaAtiva.rawValue // aberta a partir da aba ativa
        if estadoSalvo[chave] != nil || snapshots[chave] != nil {
            renascendo.insert(chave) // snapshot cobre até didFinish
        }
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

    /// Despeja abas inativas (LRU) até caber no orçamento: teto de
    /// abas, teto de webviews (player conta) e, ao abrir vídeo,
    /// despeja pra no máx. 1 aba inativa além da ativa/início
    /// (dentro do teto de 2: player + ativa + início + 1 = 4 webs).
    /// Início NUNCA é
    /// despejada (Home viva é o ponto do cache), nem a ativa, nem
    /// o player, nem a chave que está nascendo.
    private func despejarSePreciso(paraCriar chaveNova: String) {
        func codigo(_ chave: String) -> Int32 {
            if chave == Self.chavePlayer { return 4 }
            return AbaApp(rawValue: chave)?.codigo ?? -1
        }
        func inativasAlemProtegidas() -> Int {
            webs.keys.filter {
                AbaApp(rawValue: $0) != nil && $0 != abaAtiva.rawValue
                    && $0 != AbaApp.inicio.rawValue
            }.count
        }
        // Decisão (teto/proteção/vítima) no núcleo Rust; aqui só
        // o efeito: snapshot, salvar estado e liberar a webview.
        while jaci_cache_precisa_despejar(
            Int32(webs.keys.filter { AbaApp(rawValue: $0) != nil }.count),
            Int32(webs.count),
            AbaApp(rawValue: chaveNova) != nil ? 1 : 0,
            chaveNova == Self.chavePlayer ? 1 : 0,
            Int32(inativasAlemProtegidas())) == 1 {
            var ordem = ordemUso.map(codigo)
            let vitimaCodigo = ordem.withUnsafeMutableBufferPointer { buffer in
                jaci_cache_vitima(buffer.baseAddress, buffer.count,
                                  abaAtiva.codigo, codigo(chaveNova))
            }
            guard let abaVitima = AbaApp.de(codigo: vitimaCodigo),
                  let web = webs[abaVitima.rawValue] else { return }
            let vitima = abaVitima.rawValue
            capturarSnapshot(vitima)
            if let url = web.url {
                estadoSalvo[vitima] = (url, web.scrollView.contentOffset.y)
            }
            web.stopLoading()
            web.setAllMediaPlaybackSuspended(true, completionHandler: nil)
            webs.removeValue(forKey: vitima)
            coordenadores.removeValue(forKey: vitima)
            chavesCriadas.remove(vitima)
            // Webview destruída renasce do zero: marca de crash
            // da encarnação anterior não alerta na nova.
            recarregouAposCrash.remove(vitima)
            travouDuasVezes.remove(vitima)
            ordemUso.removeAll { $0 == vitima }
        }
    }

    /// Scroll salvo da aba despejada, consumido UMA vez: restaurar
    /// de novo num didFinish seguinte puxaria a aba pra trás.
    func consumirRolagemSalva(_ chave: String) -> CGFloat? {
        guard let salvo = estadoSalvo[chave] else { return nil }
        estadoSalvo[chave] = (salvo.url, 0)
        return salvo.rolagem
    }

    /// URL salva da aba despejada (Home renasce onde estava).
    func urlSalva(_ chave: String) -> URL? { estadoSalvo[chave]?.url }

    /// Aba renascida terminou: snapshot sai e o estado limpa.
    func terminouRenascimento(_ chave: String) {
        renascendo.remove(chave)
        snapshots.removeValue(forKey: chave)
        // Invalida captura assíncrona pendente desta chave.
        geracaoSnapshot[chave] = (geracaoSnapshot[chave] ?? 0) + 1
    }

    /// Content blocker do núcleo Rust compilado uma vez e reusado
    /// em todas as webviews; primeira carga da Home espera a lista
    /// (teto 8 s), abas seguintes já nascem com ela.
    private func prepararBloqueioEcarregar(
        _ web: WKWebView, pacote: AtualizadorOTA.Pacote
    ) {
        func carregarInicial() {
            if web.url == nil {
                let destino = urlSalva(AbaApp.inicio.rawValue)
                    ?? URL(string: AbaApp.inicio.urlInicial)
                if let destino { web.load(URLRequest(url: destino)) }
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
            compilandoRegra = false // falha não trava a próxima tentativa
            carregarInicial()
            return
        }
        let json = String(
            data: Data(bytes: ponteiro, count: tamanhoRegras), encoding: .utf8) ?? "[]"
        jaci_liberar_texto(ponteiro, tamanhoRegras)
        let identificador = "jaci-bloqueio-"
            + textoDoNucleo { jaci_hash_hex(json, $0) }.prefix(16)
        guard let loja = WKContentRuleListStore.default() else {
            compilandoRegra = false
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
            self?.compilandoRegra = false // sucesso ou falha: destrava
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
        DispatchQueue.main.asyncAfter(
            deadline: .now() + jaci_token(Int32(TOKEN_CONTENT_BLOCKER_ESPERA_S))) { carregarUmaVez() }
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
                deadline: .now() + jaci_token(Int32(TOKEN_PREAQUECER_STAGGER_S)) * Double(indice + 1)
            ) { [weak self] in
                _ = self?.webView(para: aba.rawValue)
            }
        }
    }

    // MARK: - Troca de aba / player

    func capturarSnapshot(_ chave: String) {
        guard let web = webs[chave], web.bounds.width > 0 else { return }
        let geracao = (geracaoSnapshot[chave] ?? 0) + 1
        geracaoSnapshot[chave] = geracao
        // Teto de largura do snapshot (token Rust): capa de
        // renascimento não precisa de tela cheia @3x na memória.
        let config = WKSnapshotConfiguration()
        config.snapshotWidth = NSNumber(
            value: Double(min(web.bounds.width,
                              CGFloat(jaci_token(Int32(TOKEN_SNAPSHOT_LARGURA_MAXIMA))))))
        config.afterScreenUpdates = false
        web.takeSnapshot(with: config) { [weak self] imagem, _ in
            guard let self, self.geracaoSnapshot[chave] == geracao else { return }
            if let imagem { self.snapshots[chave] = imagem }
        }
    }

    /// Alerta de 2º crash com retry (botão recarrega a webview
    /// dona da chave): em foco na hora, fora de foco só ao focar.
    func mostrarErroTravouDuasVezes(_ chave: String) {
        erroCargaChave = chave
        erroCarga = "A página travou duas vezes. Toque em tentar de novo."
    }

    func trocarAba(_ aba: AbaApp) {
        if aba == abaAtiva {
            ilhaRecolhida = false
            // Aba atual morta (2º crash, alerta já fechado uma
            // vez): toque nela reabre o retry, não rola pro topo
            // de uma página que não existe mais.
            if travouDuasVezes.contains(aba.rawValue) {
                mostrarErroTravouDuasVezes(aba.rawValue)
                return
            }
            // Toque na aba atual volta ao topo, como o oficial.
            webAbaAtiva?.evaluateJavaScript(
                "window.scrollTo({top:0,behavior:'smooth'})", completionHandler: nil)
            return
        }
        capturarSnapshot(abaAtiva.rawValue)
        let saindo = abaAtiva
        let destino = webView(para: aba.rawValue)
        registrarUso(aba.rawValue)
        // Aba que sai suspende mídia (Shorts não toca atrás), exceto
        // Music com player oculto: música continua ao sair da aba —
        // mas nunca junto com Shorts (áudio duplo): destino Shorts
        // suspende a Music mesmo vindo de outra aba.
        // Com player aberto, destino NÃO dessuspende (áudio é do vídeo).
        if !(saindo == .music && estadoPlayer == .oculto && aba != .shorts) {
            webAbaAtiva?.setAllMediaPlaybackSuspended(true, completionHandler: nil)
        }
        if aba == .shorts {
            webs[AbaApp.music.rawValue]?
                .setAllMediaPlaybackSuspended(true, completionHandler: nil)
        }
        if estadoPlayer == .oculto {
            destino.setAllMediaPlaybackSuspended(false, completionHandler: nil)
        }
        withAnimation(springIlha()) {
            abaAtiva = aba
            ilhaRecolhida = false
        }
        // Focou aba que travou 2x fora de foco (ex.: Home
        // enquanto outra aba estava em foco): agora sim o
        // erroCarga com retry, em vez de página morta muda.
        if travouDuasVezes.contains(aba.rawValue) {
            mostrarErroTravouDuasVezes(aba.rawValue)
        }
    }

    func abrirVideo(_ url: URL) {
        try? AVAudioSession.sharedInstance().setActive(true)
        geracaoPlayer += 1
        pipAtivo = false
        arrastandoPlayer = false
        deslocamentoArrastoPlayer = 0
        let geracao = geracaoPlayer
        let player = webView(para: Self.chavePlayer)
        // Music tocando: captura SÓ na transição oculto->expandido
        // (relacionado com player expandido/mini já pausou a Music
        // na 1ª abertura; capturar de novo lia pausado e apagava
        // o "tocava"). Callback acumula com OR, nunca apaga. Se
        // fechar antes do callback, ele retoma na hora em vez de
        // ser descartado pela geração. Outras abas suspendem
        // direto: só o vídeo toca.
        let transicaoDeOculto = estadoPlayer == .oculto
        if transicaoDeOculto { musicTocavaAntesDoVideo = false }
        if let music = webs[AbaApp.music.rawValue] {
            if transicaoDeOculto {
                music.evaluateJavaScript(
                    "(()=>{const v=document.querySelector('video');"
                    + "const tocava=!!(v&&!v.paused&&!v.ended);"
                    + "document.querySelectorAll('video').forEach(x=>x.pause());"
                    + "return tocava})()") { [weak self] valor, _ in
                    guard let self else { return }
                    let tocava = (valor as? Bool) == true
                    if geracao == self.geracaoPlayer
                        || self.estadoPlayer != .oculto {
                        // Ainda neste vídeo (expandido/mini) ou já
                        // reabriu outro: guarda pra fechar depois.
                        self.musicTocavaAntesDoVideo =
                            self.musicTocavaAntesDoVideo || tocava
                        music.setAllMediaPlaybackSuspended(
                            true, completionHandler: nil)
                    } else if tocava {
                        // Fechou antes do callback: não perde a
                        // retomada, ela acontece agora.
                        self.musicTocavaAntesDoVideo = true
                        self.retomarMusicSeTocava()
                    }
                }
            } else {
                music.setAllMediaPlaybackSuspended(true, completionHandler: nil)
            }
        }
        for (chave, web) in webs
        where chave != Self.chavePlayer && chave != AbaApp.music.rawValue {
            web.setAllMediaPlaybackSuspended(true, completionHandler: nil)
        }
        player.setAllMediaPlaybackSuspended(false, completionHandler: nil)
        player.evaluateJavaScript(
            "(()=>{try{if(document.pictureInPictureElement)document.exitPictureInPicture();"
            + "const v=window.__jaciVideoPrincipal?window.__jaciVideoPrincipal():document.querySelector('video');"
            + "if(v&&v.webkitPresentationMode==='picture-in-picture')v.webkitSetPresentationMode('inline')}catch(e){}})()",
            completionHandler: nil)
        if player.url?.absoluteString != url.absoluteString {
            // Relacionado dentro do player: SPA, sem recarregar a
            // página; primeira abertura carrega de verdade.
            // Host com ponto na fronteira e Music fora (regra Rust):
            // fakeyoutube.com/music não contam como já-no-player.
            let jaNoPlayer = jaci_host_youtube(player.url?.host ?? "", 0) == 1
                && player.url?.path == "/watch"
            if jaNoPlayer {
                // Clique sintético marcado: o interceptador JS
                // ignora, senão relacionado reabre em loop na ponte.
                let js = "(()=>{const a=document.createElement('a');a.href=\(url.absoluteString.debugDescription);a.dataset.jaciSintetico='1';a.style.display='none';document.body.appendChild(a);a.click();a.remove();return true})()"
                player.evaluateJavaScript(js) { _, _ in
                    DispatchQueue.main.asyncAfter(
                        deadline: .now() + jaci_token(Int32(TOKEN_FALLBACK_SPA_S))) {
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
        withAnimation(springPlayer()) {
            estadoPlayer = .expandido
            ilhaRecolhida = false
        }
    }

    func minimizarPlayer() {
        guard estadoPlayer == .expandido else { return }
        arrastandoPlayer = false
        deslocamentoArrastoPlayer = 0
        ilhaRecolhida = false
        webPlayer?.evaluateJavaScript(
            "window.__jaciMini&&window.__jaciMini(true)", completionHandler: nil)
        withAnimation(springPlayer()) {
            estadoPlayer = .mini
        }
    }

    func expandirPlayer() {
        guard estadoPlayer == .mini else { return }
        arrastandoPlayer = false
        deslocamentoArrastoPlayer = 0
        // Expandir sai do PiP se ele estiver ativo.
        webPlayer?.evaluateJavaScript(
            "(()=>{try{if(document.pictureInPictureElement)document.exitPictureInPicture();"
            + "const v=window.__jaciVideoPrincipal?window.__jaciVideoPrincipal():document.querySelector('video');"
            + "if(v&&v.webkitPresentationMode==='picture-in-picture')v.webkitSetPresentationMode('inline')}catch(e){}})()",
            completionHandler: nil)
        webPlayer?.evaluateJavaScript(
            "window.__jaciMini&&window.__jaciMini(false)", completionHandler: nil)
        withAnimation(springPlayer()) {
            estadoPlayer = .expandido
        }
    }

    /// Music que tocava antes do vídeo volta a tocar — exceto com
    /// Shorts em foco (áudio duplo não; aí fica pausada e a marca
    /// limpa igual). Usado ao fechar e no callback tardio da
    /// captura quando o fechamento veio antes dele.
    private func retomarMusicSeTocava() {
        guard musicTocavaAntesDoVideo else { return }
        musicTocavaAntesDoVideo = false
        guard abaAtiva != .shorts,
              let music = webs[AbaApp.music.rawValue] else { return }
        music.setAllMediaPlaybackSuspended(false, completionHandler: nil)
        music.evaluateJavaScript(
            "(()=>{const v=document.querySelector('video');if(v)v.play()})()",
            completionHandler: nil)
    }

    func fecharPlayer() {
        webPlayer?.evaluateJavaScript(
            "(()=>{document.querySelectorAll('video').forEach(v=>v.pause());"
            + "window.__jaciMini&&window.__jaciMini(false)})()",
            completionHandler: nil)
        webPlayer?.setAllMediaPlaybackSuspended(true, completionHandler: nil)
        geracaoPlayer += 1 // PiP pendente não manda mais
        pipAtivo = false
        ilhaRecolhida = false
        // Aba ativa volta a poder tocar (Music/Shorts).
        webAbaAtiva?.setAllMediaPlaybackSuspended(false, completionHandler: nil)
        retomarMusicSeTocava()
        deslocamentoArrastoPlayer = 0
        arrastandoPlayer = false
        withAnimation(springIlha()) {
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
                try? AVAudioSession.sharedInstance().setActive(true)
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
        let passo = deslocamento - ultimoDeslocamento
        ultimoDeslocamento = deslocamento
        // Inversão de direção reseta o acumulado: descer muito e
        // subir um pouco já conta como subir, sem pagar a dívida.
        if (passo > 0 && deltaAcumulado < 0) || (passo < 0 && deltaAcumulado > 0) {
            deltaAcumulado = passo
        } else {
            deltaAcumulado += passo
        }
        let recolhe = jaci_ilha_recolhe(
            Double(deslocamento), Double(deltaAcumulado),
            ponte.ilhaRecolhida ? 1 : 0) == 1
        if recolhe != ponte.ilhaRecolhida {
            deltaAcumulado = 0
            withAnimation(springLiquidIlha(recolhida: recolhe)) {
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
        // Só main frame https de host youtube.com manda na casca:
        // iframe de anúncio/embed não abre vídeo nem minimiza nada.
        guard message.frameInfo.isMainFrame,
              message.frameInfo.request.url?.scheme == "https",
              let host = message.frameInfo.request.url?.host,
              jaci_host_youtube(host, 1) == 1
        else { return }
        // Destino da ponte: só https de host YouTube de verdade.
        func destino(_ corpo: Any?, permitirMusic: Bool) -> URL? {
            guard let texto = corpo as? String, let url = URL(string: texto),
                  url.scheme == "https",
                  jaci_host_youtube(url.host ?? "", permitirMusic ? 1 : 0) == 1
            else { return nil }
            return url
        }
        switch message.name {
        case "jaciVideo":
            if let url = destino(message.body, permitirMusic: false),
               url.path == "/watch" || url.path.hasPrefix("/watch/") {
                ponte.abrirVideo(url)
            }
        case "jaciShorts":
            if let url = destino(message.body, permitirMusic: false),
               url.path.hasPrefix("/shorts/") {
                let shorts = ponte.webView(para: AbaApp.shorts.rawValue)
                if shorts.url?.absoluteString != url.absoluteString {
                    shorts.load(URLRequest(url: url))
                }
                if ponte.abaAtiva != .shorts { ponte.trocarAba(.shorts) }
            }
        case "jaciAba":
            // Só Music/Você pela ponte (vídeo/Shorts têm canais
            // próprios; início não é sequestrado por clique JS).
            guard let url = destino(message.body, permitirMusic: true) else { return }
            let codigo = jaci_aba_url(url.host ?? "", url.path)
            guard codigo == 2 || codigo == 3,
                  let aba = AbaApp.de(codigo: codigo) else { return }
            if ponte.estadoPlayer == .expandido { ponte.minimizarPlayer() }
            if aba.rawValue == chave {
                // Clique na própria aba navega (ou topo se já está
                // lá) — nunca clique morto, Você incluso.
                let web = ponte.webView(para: aba.rawValue)
                if web.url?.absoluteString != url.absoluteString {
                    web.load(URLRequest(url: url))
                } else {
                    web.evaluateJavaScript(
                        "window.scrollTo({top:0,behavior:'smooth'})",
                        completionHandler: nil)
                }
                if ponte.abaAtiva != aba { ponte.trocarAba(aba) }
            } else {
                let web = ponte.webView(para: aba.rawValue)
                if web.url?.absoluteString != url.absoluteString {
                    web.load(URLRequest(url: url))
                }
                ponte.trocarAba(aba)
            }
        case "jaciMinimizar":
            if chave == PonteWeb.chavePlayer { ponte.minimizarPlayer() }
        case "jaciArrastar":
            // Gesto no vídeo segue o dedo: dy clampado vira offset
            // nativo; fim decide no Rust (limiar), cancelado volta.
            guard chave == PonteWeb.chavePlayer,
                  ponte.estadoPlayer == .expandido,
                  let corpo = message.body as? [String: Any] else { return }
            let dyBruto = (corpo["dy"] as? NSNumber)?.doubleValue ?? 0
            let dy = jaci_clamp_eixo(dyBruto, 0, 2_000)
            let fim = (corpo["fim"] as? NSNumber)?.boolValue ?? false
            let cancelado = (corpo["cancelado"] as? NSNumber)?.boolValue ?? false
            if fim {
                ponte.arrastandoPlayer = false
                if jaci_gesto_minimiza(dy, 0, cancelado ? 1 : 0) == 1 {
                    ponte.deslocamentoArrastoPlayer = 0
                    ponte.minimizarPlayer()
                } else {
                    withAnimation(springIlha()) {
                        ponte.deslocamentoArrastoPlayer = 0
                    }
                }
            } else {
                ponte.arrastandoPlayer = true
                ponte.deslocamentoArrastoPlayer = CGFloat(dy)
            }
        case "jaciPipSaiu":
            // Saiu do PiP que nós abrimos: volta como mini, nunca
            // some — e player fechado não ressuscita (pipAtivo).
            if chave == PonteWeb.chavePlayer, ponte.estadoPlayer == .oculto,
               ponte.pipAtivo {
                ponte.pipAtivo = false
                ponte.estadoPlayer = .mini
                ponte.webPlayer?.evaluateJavaScript(
                    "window.__jaciMini&&window.__jaciMini(true)",
                    completionHandler: nil)
            }
        case "jaciAvatar":
            // Vazio = logout: avatar da conta antiga some da ilha.
            if (message.body as? String) == "" {
                ponte.avatarURL = nil
                return
            }
            // Só foto de conta Google https; nada de URL arbitrária.
            if let texto = message.body as? String,
               let url = URL(string: texto), url.scheme == "https",
               let h = url.host,
               h == "googleusercontent.com" || h.hasSuffix(".googleusercontent.com")
                    || h == "yt3.ggpht.com" || h.hasSuffix(".ggpht.com"),
               ponte.avatarURL != url {
                ponte.avatarURL = url
            }
        default:
            break
        }
    }

    /// Hosts que ficam dentro do app (regra Rust): youtube,
    /// googlevideo, login Google (accounts/consent/myaccount),
    /// reCAPTCHA e youtu.be. google.com genérico sai.
    static func dentroDoApp(_ url: URL) -> Bool {
        jaci_dentro_do_app(url.host ?? "", url.path) == 1
    }

    /// youtu.be/<id> vira vídeo do overlay (dentro do app, sem
    /// navegar a aba pra página de redirect).
    static func videoDeYoutuBe(_ url: URL) -> URL? {
        guard url.host == "youtu.be" else { return nil }
        let id = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard (6...20).contains(id.count),
              id.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }),
              var componentes = URLComponents(
                string: "https://m.youtube.com/watch") else { return nil }
        componentes.queryItems = [URLQueryItem(name: "v", value: id)]
        return componentes.url
    }

    /// Esquema externo permitido abrir fora: https/tel/mailto.
    static func abrirExterno(_ url: URL) {
        guard let esquema = url.scheme?.lowercased(),
              ["https", "tel", "mailto"].contains(esquema) else { return }
        UIApplication.shared.open(url)
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction,
                 windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = navigationAction.request.url, let ponte {
            if let video = Self.videoDeYoutuBe(url) {
                ponte.abrirVideo(video)
            } else if Self.dentroDoApp(url) {
                // Janela nova aplica a mesma rota: vídeo vira
                // overlay, Shorts/Music/Você vão pra aba própria.
                // Código 0 só reroteia pra início na rota início
                // EXATA; canal/busca/inscrições/outra ficam na
                // webview atual (não sequestram a aba início).
                let codigo = jaci_aba_url(url.host ?? "", url.path)
                let rotaInicioExata = jaci_rota_url(url.host ?? "", url.path) == 0
                if codigo == 4 {
                    ponte.abrirVideo(url)
                } else if let aba = AbaApp.de(codigo: codigo),
                          codigo != 0 || rotaInicioExata,
                          aba.rawValue != chave, chave != PonteWeb.chavePlayer {
                    let web = ponte.webView(para: aba.rawValue)
                    if web.url?.absoluteString != url.absoluteString {
                        web.load(URLRequest(url: url))
                    }
                    ponte.trocarAba(aba)
                } else {
                    webView.load(navigationAction.request)
                }
            } else {
                Self.abrirExterno(url)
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
        // Esquema não-web (tel/mailto/app externo): só https/tel/
        // mailto abrem fora; o resto é cancelado sem abrir nada.
        if let esquema = url.scheme?.lowercased(),
           !["http", "https", "about", "data", "blob", "javascript"].contains(esquema) {
            Self.abrirExterno(url)
            decisionHandler(.cancel)
            return
        }
        let origem = webView.url?.absoluteString ?? "https://m.youtube.com/"
        if jaci_deve_bloquear_url(url.absoluteString, origem) == 1 {
            decisionHandler(.cancel)
            return
        }
        // Vídeo/Shorts/Music/Você tocados numa aba abrem no
        // overlay/aba certa, nunca navegam a aba por baixo (Home
        // preservada). Cobre o toque que a interceptação JS não pegou.
        if navigationAction.navigationType == .linkActivated,
           chave != PonteWeb.chavePlayer, let ponte {
            if let video = Self.videoDeYoutuBe(url) {
                decisionHandler(.cancel)
                ponte.abrirVideo(video)
                return
            }
            let abaDestino = jaci_aba_url(url.host ?? "", url.path)
            if abaDestino == 4 {
                decisionHandler(.cancel)
                ponte.abrirVideo(url)
                return
            }
            // Início exato vindo de outra aba volta pra aba
            // início; código 0 de canal/busca fica onde está.
            if abaDestino == 0, chave != AbaApp.inicio.rawValue,
               jaci_rota_url(url.host ?? "", url.path) == 0 {
                decisionHandler(.cancel)
                let web = ponte.webView(para: AbaApp.inicio.rawValue)
                if web.url?.absoluteString != url.absoluteString {
                    web.load(URLRequest(url: url))
                }
                ponte.trocarAba(.inicio)
                return
            }
            if let aba = AbaApp.de(codigo: abaDestino),
               aba != .inicio, aba.rawValue != chave {
                decisionHandler(.cancel)
                let web = ponte.webView(para: aba.rawValue)
                if web.url?.absoluteString != url.absoluteString {
                    web.load(URLRequest(url: url))
                }
                ponte.trocarAba(aba)
                return
            }
        }
        if navigationAction.navigationType == .linkActivated, !Self.dentroDoApp(url) {
            Self.abrirExterno(url)
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }

    /// Erro que não é erro pro usuário: cancelado (troca de rota)
    /// e frame-load-interrupted (WebKit 102, navegação substituída).
    private func erroIgnoravel(_ error: Error) -> Bool {
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain, ns.code == NSURLErrorCancelled { return true }
        if ns.domain == "WebKitErrorDomain", ns.code == 102 { return true }
        return false
    }

    /// Só a superfície em foco (aba ativa ou player aberto) mostra
    /// erro; aba escondida falhando não interrompe quem assiste.
    private var emFoco: Bool {
        guard let ponte else { return false }
        return chave == ponte.abaAtiva.rawValue
            || (chave == PonteWeb.chavePlayer && ponte.estadoPlayer != .oculto)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
                 withError error: Error) {
        if erroIgnoravel(error) { return }
        // Snapshot de renascimento sai também na falha: não cobre
        // a página de erro pra sempre.
        ponte?.terminouRenascimento(chave)
        if chave == AbaApp.inicio.rawValue {
            AtualizadorOTA.registrarFalha("Home falhou ao carregar")
        }
        guard emFoco, let ponte else { return }
        ponte.erroCargaChave = chave
        ponte.erroCarga =
            "Não carregou (\((error as NSError).localizedDescription)). Confira a conexão e tente de novo."
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!,
                 withError error: Error) {
        if erroIgnoravel(error) { return }
        // Snapshot de renascimento sai também na falha: não cobre
        // a página de erro pra sempre.
        ponte?.terminouRenascimento(chave)
        if chave == AbaApp.inicio.rawValue {
            AtualizadorOTA.registrarFalha("Home falhou ao carregar")
        }
        guard emFoco, let ponte else { return }
        ponte.erroCargaChave = chave
        ponte.erroCarga =
            "A página falhou ao carregar (\((error as NSError).localizedDescription))."
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        ponte?.terminouRenascimento(chave)
        // Crash só conta (OTA/reload/alerta) em foco ou na Home:
        // aba escondida pré-aquecida morrendo não interrompe nem
        // bloqueia pacote OTA.
        guard emFoco || chave == AbaApp.inicio.rawValue, let ponte else { return }
        AtualizadorOTA.registrarFalha("processo web terminou")
        if ponte.recarregouAposCrash.contains(chave) {
            // Teto: 2º crash NUNCA recarrega sozinho, nem a Home
            // fora de foco (antes removia a marca e recarregava,
            // crash->reload em loop sem teto). Marca
            // travouDuasVezes: em foco alerta com retry já; fora
            // de foco não interrompe outra aba, mas o alerta
            // aparece ao focar a aba (trocarAba) — Home morta
            // nunca fica muda. As marcas limpam no didFinish
            // (retry que carregou de verdade) ou no despejo.
            ponte.travouDuasVezes.insert(chave)
            if emFoco {
                ponte.mostrarErroTravouDuasVezes(chave)
            }
        } else {
            ponte.recarregouAposCrash.insert(chave)
            webView.reload()
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard let ponte else { return }
        ponte.recarregouAposCrash.remove(chave)
        ponte.travouDuasVezes.remove(chave)
        if ponte.erroCargaChave == chave {
            ponte.erroCarga = nil
            ponte.erroCargaChave = nil
        }
        ponte.terminouRenascimento(chave)
        if chave == AbaApp.inicio.rawValue {
            ponte.preaquecerAbas()
        }
        ponte.capturarSnapshot(chave)
        if let rolagem = ponte.consumirRolagemSalva(chave), rolagem > 0 {
            webView.scrollView.setContentOffset(
                CGPoint(x: 0, y: rolagem), animated: false)
            webView.evaluateJavaScript(
                "window.scrollTo(0,\(Int(rolagem)))", completionHandler: nil)
        }
        // Saúde OTA só na Home (aba início, rota /) com layout E
        // diag do player respondendo: outra aba/player/Music
        // terminando não confirma nem condena o pacote.
        guard chave == AbaApp.inicio.rawValue,
              jaci_host_youtube(webView.url?.host ?? "", 0) == 1,
              webView.url?.path == "/" || webView.url?.path == ""
        else { return }
        webView.evaluateJavaScript(
            "(()=>{try{return !!(window.__jaciLayout&&window.__jaciDiag)}catch(e){return false}})()"
        ) { valor, _ in
            if (valor as? Bool) == true {
                AtualizadorOTA.confirmarSaudavel()
            } else {
                AtualizadorOTA.registrarFalha("script não respondeu após carregar")
            }
        }
    }
}
