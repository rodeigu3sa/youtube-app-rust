import SwiftUI
import WebKit
import AVFoundation

/// UI/UX nativa de download: botão flutuante, folha de qualidade,
/// progresso e compartilhamento — tudo SwiftUI. A regra (quais
/// formatos, ordem, nome, motivo) vem do núcleo Rust; aqui só
/// desenho/toque, URLSession e Arquivos.
///
/// Auditoria 02/01/2027: mux só H.264+AAC (regra no Rust), duração
/// mínima das trilhas (B9), preferredTransform copiado (B10),
/// progresso real (B14), HTTP checado (B15), nunca sobrescreve
/// download anterior (B16), nome/motivo do Rust (B17/B18),
/// resposta conferida por videoId (B20), um download por vez (B63).
///
/// P0 02/01/2027: URLComponents sem force-unwrap, geração amarrada
/// ao videoId (opção de outro vídeo não baixa), redirect final e
/// conteúdo conferidos (HTML de erro não vira .mp4), cancelar e
/// timeout de verdade, mux pela interseção dos timeRanges com o
/// erro real do export, cleanup de temporários via defer, move
/// com retry sem sobrescrever e checagem de espaço livre.
struct OpcaoDownload: Decodable, Identifiable {
    let itag: Int
    let rotulo: String
    let url: String
    let mime: String?
    let altura: Int?
    let extensao: String?
    let soAudio: Bool
    let tamanhoBytes: Int64
    let urlAudio: String?
    let audioPadrao: Bool?
    let nomeTrilha: String?
    let idiomaTrilha: String?
    var id: String { "\(itag)-\(altura ?? 0)-\(tamanhoBytes)-\(url.hashValue)" }
    var extensaoFinal: String { extensao ?? (soAudio ? "m4a" : "mp4") }
    var tamanhoTexto: String {
        tamanhoBytes > 0
            ? ByteCountFormatter.string(fromByteCount: tamanhoBytes, countStyle: .file)
            : ""
    }
}

/// Texto do núcleo Rust (copia e libera na fronteira).
func textoDoNucleo(_ gerar: (UnsafeMutablePointer<Int>) -> UnsafeMutablePointer<UInt8>?) -> String {
    var tamanho = 0
    guard let ponteiro = gerar(&tamanho) else { return "" }
    guard tamanho > 0 else { jaci_liberar_texto(ponteiro, tamanho); return "" }
    let texto = String(data: Data(bytes: ponteiro, count: tamanho), encoding: .utf8) ?? ""
    jaci_liberar_texto(ponteiro, tamanho)
    return texto
}

@MainActor
final class GerenciadorDownloads: ObservableObject {
    @Published var opcoes: [OpcaoDownload] = []
    @Published var tituloAtual = "video"
    @Published var mostrandoFolha = false
    @Published var progresso: Double?
    @Published var arquivoPronto: URL?
    @Published var aviso: String?
    /// Erro de validação visível DENTRO da folha de qualidade
    /// (aviso atrás da folha aberta era clique morto).
    @Published var erroValidacao: String?
    private var ultimoMotivo = ""
    @Published private(set) var buscandoOpcoes = false
    private var geracaoProgresso = 0
    /// Geração das opções + vídeo dono delas: resposta/atraso de
    /// outro vídeo (transição SPA) é descartado, não baixado.
    private var geracaoOpcoes = 0
    private var videoIdOpcoes: String?
    private var tarefasAtivas: [URLSessionDownloadTask] = []
    private var tarefaAtual: Task<Void, Never>?
    private var exportacaoAtual: AVAssetExportSession?
    private var canceladoPeloUsuario = false
    private var temporarios: Set<URL> = []
    var ocupado: Bool { progresso != nil }

    /// Sessão com timeout de travamento (30 s sem dados) e teto
    /// total, em vez do padrão que espera quase pra sempre.
    private lazy var sessao: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = jaci_token(Int32(TOKEN_TIMEOUT_DOWNLOAD_PEDIDO_S))
        config.timeoutIntervalForResource = jaci_token(Int32(TOKEN_TIMEOUT_DOWNLOAD_RECURSO_S))
        config.waitsForConnectivity = false
        return URLSession(configuration: config)
    }()

    private static func urlConfiavel(_ texto: String) -> URL? {
        guard let url = URL(string: texto), url.scheme == "https",
              url.port == nil || url.port == 443,
              url.host == "googlevideo.com" || url.host?.hasSuffix(".googlevideo.com") == true
        else { return nil }
        return url
    }

    /// videoId da URL (/watch?v= ou /shorts/<id>), validado.
    static func idVideo(de url: URL?) -> String? {
        guard let url,
              let componentes = URLComponents(url: url, resolvingAgainstBaseURL: false)
        else { return nil }
        var candidato = componentes.queryItems?
            .first(where: { $0.name == "v" })?.value
        if candidato == nil {
            let partes = componentes.path.split(separator: "/")
            if partes.count >= 2, partes[0] == "shorts" {
                candidato = String(partes[1])
            }
        }
        guard let id = candidato, (6...20).contains(id.count),
              id.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" })
        else { return nil }
        return id
    }

    /// Destino sem sobrescrever (B16): "nome.mp4", "nome (2).mp4"…
    private static func destinoLivre(nomeBase: String, extensao: String) -> URL {
        let pasta = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        var candidato = pasta.appendingPathComponent(nomeBase).appendingPathExtension(extensao)
        var numero = 2
        while FileManager.default.fileExists(atPath: candidato.path) {
            candidato = pasta.appendingPathComponent("\(nomeBase) (\(numero))")
                .appendingPathExtension(extensao)
            numero += 1
        }
        return candidato
    }

    /// Move pro destino livre com retry: se outro arquivo ocupou o
    /// nome entre checar e mover, recalcula em vez de falhar ou
    /// sobrescrever.
    private func moverParaDestinoLivre(
        _ temporario: URL, nomeBase: String, extensao: String
    ) throws -> URL {
        var ultimoErro: Error?
        for _ in 0..<5 {
            let destino = Self.destinoLivre(nomeBase: nomeBase, extensao: extensao)
            do {
                try FileManager.default.moveItem(at: temporario, to: destino)
                temporarios.remove(temporario)
                return destino
            } catch {
                ultimoErro = error
                if !FileManager.default.fileExists(atPath: destino.path) { throw error }
            }
        }
        throw ultimoErro ?? NSError(domain: "download", code: 4, userInfo: [
            NSLocalizedDescriptionKey: "não achei nome livre pro arquivo"])
    }

    /// Espaço livre antes de baixar/exportar: falha clara em vez
    /// de arquivo truncado no meio.
    private func garantirEspaco(para bytes: Int64) throws {
        guard bytes > 0 else { return }
        let pasta = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let livre = (try? pasta.resourceValues(
            forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage ?? 0
        let margem = Int64(jaci_token(Int32(TOKEN_DOWNLOAD_MARGEM_ESPACO)))
        guard livre > min(bytes, Int64.max / 2) + margem else {
            throw NSError(domain: "download", code: 5, userInfo: [
                NSLocalizedDescriptionKey:
                    "espaço insuficiente: precisa de "
                    + ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
                    + ", livre "
                    + ByteCountFormatter.string(fromByteCount: livre, countStyle: .file)])
        }
    }

    private func limparTemporarios() {
        for url in temporarios { try? FileManager.default.removeItem(at: url) }
        temporarios.removeAll()
    }

    private func nomeBase(titulo: String, soAudio: Bool) -> String {
        let completo = textoDoNucleo { jaci_nome_arquivo(titulo, soAudio ? 1 : 0, $0) }
        let base = (completo as NSString).deletingPathExtension
        return base.isEmpty ? "video" : base
    }

    /// Cancela download/export em andamento (botão na UI).
    func cancelarDownload() {
        canceladoPeloUsuario = true
        tarefasAtivas.forEach { $0.cancel() }
        exportacaoAtual?.cancelExport()
        tarefaAtual?.cancel()
    }

    func pedirOpcoes(da web: WKWebView) {
        guard !ocupado, !buscandoOpcoes else { aviso = "Já tem um download em andamento."; return }
        // Erro de validação da folha anterior não reaparece na
        // próxima abertura de opções.
        erroValidacao = nil
        buscandoOpcoes = true
        geracaoOpcoes += 1
        let geracao = geracaoOpcoes
        let videoIdInicio = Self.idVideo(de: web.url)
        // Título + resposta conferidos contra o vídeo da URL (B20):
        // resposta de outro vídeo (transição SPA) é descartada.
        let js = """
        (()=>{const r=window.__jaciResposta||window.ytInitialPlayerResponse||{};
        const idUrl=new URLSearchParams(location.search).get('v')||
          (location.pathname.match(/^\\/shorts\\/([^/?#]+)/)||[])[1]||'';
        const idResp=(r.videoDetails&&r.videoDetails.videoId)||'';
        const chave=(window.ytcfg&&(ytcfg.get?ytcfg.get('INNERTUBE_API_KEY'):(ytcfg.data_&&ytcfg.data_.INNERTUBE_API_KEY)))||'';
        return JSON.stringify({chave:chave,idUrl:idUrl,titulo:document.title.replace(/ - YouTube$/,''),
          confere:!!idResp&&!!idUrl&&idResp===idUrl,resposta:r});})()
        """
        web.evaluateJavaScript(js) { [weak self, weak web] resultado, _ in
            guard let self else { return }
            // Geração/videoId: se navegou pra outro vídeo enquanto
            // lia, esta resposta não vale mais.
            guard geracao == self.geracaoOpcoes,
                  Self.idVideo(de: web?.url) == videoIdInicio else {
                self.buscandoOpcoes = false
                return
            }
            guard let texto = resultado as? String,
                  let dados = texto.data(using: .utf8),
                  let pacote = try? JSONSerialization.jsonObject(with: dados) as? [String: Any]
            else { self.buscandoOpcoes = false; self.aviso = "Não consegui ler o vídeo atual. Tente de novo."; return }
            if let titulo = pacote["titulo"] as? String, !titulo.isEmpty {
                self.tituloAtual = titulo
            }
            // Exige os dois ids presentes e iguais: sem id da URL
            // ou divergente, não baixa no escuro.
            let idUrl = pacote["idUrl"] as? String
            guard let videoIdInicio, idUrl == videoIdInicio else {
                self.buscandoOpcoes = false
                self.aviso = "Não consegui confirmar o vídeo atual. Abra o vídeo e tente de novo."
                return
            }
            self.videoIdOpcoes = videoIdInicio
            let confere = (pacote["confere"] as? Bool) ?? false
            let resposta = confere ? (pacote["resposta"] as? [String: Any] ?? [:]) : [:]
            let respostaTexto = (try? JSONSerialization.data(withJSONObject: resposta))
                .flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
            self.ultimoMotivo = textoDoNucleo { jaci_motivo_sem_opcoes(respostaTexto, $0) }
            let json = textoDoNucleo { jaci_download_opcoes(respostaTexto, $0) }
            self.opcoes = (try? JSONDecoder().decode(
                [OpcaoDownload].self, from: Data(json.utf8))) ?? []
            if self.opcoes.isEmpty, let web {
                self.tentarInnerTube(
                    da: web, chave: pacote["chave"] as? String ?? "",
                    geracao: geracao, videoId: self.videoIdOpcoes)
            } else if self.opcoes.isEmpty {
                self.buscandoOpcoes = false
                self.aviso = "Não consegui ler o vídeo atual. Tente de novo."
            } else {
                self.buscandoOpcoes = false
                self.mostrandoFolha = true
            }
        }
    }

    func tentarInnerTube(da web: WKWebView, chave: String = "",
                         geracao: Int, videoId: String?) {
        guard let id = videoId ?? Self.idVideo(de: web.url) else {
            buscandoOpcoes = false
            aviso = "Download indisponível: abra o vídeo e tente de novo."
            return
        }
        // Cadeia sem cipher/PO (fontes novas 02/01/2027): VISIONOS
        // 1.02/RealityDevice17,1 lidera (yt-dlp/pytube); versão 1.0
        // antiga serve poucos formatos. IOS/TV/ANDROID saíram da
        // cadeia (SABR-only ou 403 sem PO); ANDROID_VR por último.
        let clientes: [[String: Any]] = [
            ["clientName": "VISIONOS", "clientVersion": "1.02", "deviceMake": "Apple",
             "deviceModel": "RealityDevice17,1", "osName": "visionOS",
             "osVersion": "26.5.23O471", "hl": "pt", "gl": "BR"],
            ["clientName": "WEB_EMBEDDED_PLAYER", "clientVersion": "1.20240101.00.00",
             "hl": "pt", "gl": "BR"],
            ["clientName": "ANDROID_VR", "clientVersion": "1.65.10", "androidSdkVersion": 32,
             "deviceMake": "Oculus", "deviceModel": "Quest 3", "hl": "pt", "gl": "BR"]]
        func tentar(_ i: Int) {
            // Geração/videoId ainda são os mesmos? Senão abandona.
            guard geracao == geracaoOpcoes,
                  Self.idVideo(de: web.url) == id else {
                buscandoOpcoes = false
                return
            }
            if i >= clientes.count {
                buscandoOpcoes = false
                let motivo = ultimoMotivo.isEmpty ? "sem URL direta" : ultimoMotivo
                aviso = "Download bloqueado neste vídeo: \(motivo). "
                    + "A rota de download não usa seu login do app, então vídeo "
                    + "com restrição de idade/login pode falhar mesmo logado."
                return
            }
            var componentes = URLComponents()
            componentes.scheme = "https"
            componentes.host = "www.youtube.com"
            componentes.path = "/youtubei/v1/player"
            componentes.queryItems = [URLQueryItem(name: "prettyPrint", value: "false")]
            guard let url = componentes.url else { tentar(i + 1); return }
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.timeoutInterval = jaci_token(Int32(TOKEN_TIMEOUT_DOWNLOAD_INNERTUBE_S))
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            // Chave em header, não na URL (não vaza em log/diag).
            if !chave.isEmpty {
                req.setValue(chave, forHTTPHeaderField: "X-Goog-Api-Key")
            }
            // Headers concordando com o cliente declarado: identidade
            // contraditória recebe resposta pior (fontes 02/01/2027).
            // X-YouTube-Client-Name é o ID numérico (VISIONOS=101,
            // ANDROID_VR=28 nas fontes), não o nome do cliente.
            let idsCliente = ["VISIONOS": "101", "ANDROID_VR": "28"]
            if let nome = clientes[i]["clientName"] as? String,
               let versao = clientes[i]["clientVersion"] as? String {
                if let idCliente = idsCliente[nome] {
                    req.setValue(idCliente, forHTTPHeaderField: "X-YouTube-Client-Name")
                }
                req.setValue(versao, forHTTPHeaderField: "X-YouTube-Client-Version")
            }
            req.setValue("https://www.youtube.com", forHTTPHeaderField: "Origin")
            if i == 0 {
                req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15",
                             forHTTPHeaderField: "User-Agent")
            }
            req.httpBody = try? JSONSerialization.data(withJSONObject: [
                "context": ["client": clientes[i]], "videoId": id,
                "playbackContext": ["contentPlaybackContext": ["html5Preference": "HTML5_PREF_WANTS"]],
                "racyCheckOk": true, "contentCheckOk": true])
            URLSession.shared.dataTask(with: req) { [weak self, weak web] dados, resposta, _ in
                let http = resposta as? HTTPURLResponse
                // Redirect final fora do YouTube ou não-JSON: recusa.
                let hostFinal = http?.url?.host ?? ""
                let finalOk = http?.url?.scheme == "https"
                    && (hostFinal == "youtube.com" || hostFinal.hasSuffix(".youtube.com"))
                    && (http?.mimeType == nil || http?.mimeType == "application/json")
                guard let self, let dados, finalOk,
                      http?.statusCode == 200,
                      let texto = String(data: dados, encoding: .utf8) else {
                    Task { @MainActor in tentar(i + 1) }
                    return
                }
                Task { @MainActor in
                    guard geracao == self.geracaoOpcoes,
                          Self.idVideo(de: web?.url) == id else {
                        self.buscandoOpcoes = false
                        return
                    }
                    // Resposta InnerTube só vale se é DESTE vídeo:
                    // videoId divergente/ausente tenta o próximo cliente.
                    let objeto = try? JSONSerialization.jsonObject(with: dados)
                    let detalhes = (objeto as? [String: Any])?["videoDetails"]
                        as? [String: Any]
                    guard detalhes?["videoId"] as? String == id else {
                        tentar(i + 1)
                        return
                    }
                    let motivo = textoDoNucleo { jaci_motivo_sem_opcoes(texto, $0) }
                    if !motivo.isEmpty { self.ultimoMotivo = motivo }
                    let json = textoDoNucleo { jaci_download_opcoes(texto, $0) }
                    let ops = (try? JSONDecoder().decode(
                        [OpcaoDownload].self, from: Data(json.utf8))) ?? []
                    if ops.isEmpty { tentar(i + 1) }
                    else {
                        self.buscandoOpcoes = false
                        self.opcoes = ops
                        self.videoIdOpcoes = id
                        self.mostrandoFolha = true
                    }
                }
            }.resume()
        }
        tentar(0)
    }

    /// Confere o conteúdo baixado: HTML/JSON de erro não é mídia;
    /// mp4/m4a tem que ter caixa ftyp, webm tem que ser EBML.
    nonisolated private static func conteudoValido(_ arquivo: URL, extensao: String) -> Bool {
        guard let leitor = try? FileHandle(forReadingFrom: arquivo) else { return false }
        let dados = leitor.readData(ofLength: 16)
        guard dados.count >= 8 else { return false }
        let bytes = [UInt8](dados)
        if bytes[0] == UInt8(ascii: "<") || bytes[0] == UInt8(ascii: "{") { return false }
        switch extensao.lowercased() {
        case "mp4", "m4a", "mov":
            return String(bytes: bytes[4..<8], encoding: .ascii) == "ftyp"
        case "webm":
            return Array(bytes[0..<4]) == [0x1A, 0x45, 0xDF, 0xA3]
        case "mp3":
            return String(bytes: bytes[0..<3], encoding: .ascii) == "ID3"
                || bytes[0] == 0xFF
        default:
            return true
        }
    }

    /// Baixa um arquivo com progresso real, HTTP/redirect/conteúdo
    /// checados (B14/B15). Devolve cópia estável registrada pra
    /// cleanup (o temporário do sistema some no fim da completion).
    private func baixarArquivo(
        _ url: URL, extensao: String, aoProgredir: @escaping (Double) -> Void
    ) async throws -> URL {
        var pedido = URLRequest(url: url)
        pedido.timeoutInterval = jaci_token(Int32(TOKEN_TIMEOUT_DOWNLOAD_PEDIDO_S))
        // Caixa local desta tarefa (vídeo e áudio em paralelo não
        // se misturam): a completion roda fora da MainActor e só
        // toca FileManager + a continuação guardada aqui.
        final class Caixa: @unchecked Sendable {
            var continuacao: CheckedContinuation<URL, Error>?
        }
        let caixa = Caixa()
        let tarefa = sessao.downloadTask(with: pedido) { temporario, resposta, erro in
            Self.concluirDownload(
                caixa.continuacao, temporario: temporario,
                resposta: resposta, erro: erro, extensao: extensao)
        }
        let observacao = tarefa.progress.observe(\.fractionCompleted) { progresso, _ in
            aoProgredir(progresso.fractionCompleted)
        }
        tarefasAtivas.append(tarefa)
        defer {
            observacao.invalidate()
            tarefasAtivas.removeAll { $0 === tarefa }
        }
        let copia: URL = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuacao in
                caixa.continuacao = continuacao
                tarefa.resume()
            }
        } onCancel: {
            tarefa.cancel()
        }
        temporarios.insert(copia)
        if Task.isCancelled || canceladoPeloUsuario {
            try? FileManager.default.removeItem(at: copia)
            temporarios.remove(copia)
            throw CancellationError()
        }
        return copia
    }

    /// Validação final do download (fora da MainActor): status,
    /// redirect final no googlevideo, mime de mídia, tamanho
    /// completo e assinatura do conteúdo antes de entregar.
    nonisolated private static func concluirDownload(
        _ continuacao: CheckedContinuation<URL, Error>?,
        temporario: URL?, resposta: URLResponse?, erro: Error?, extensao: String
    ) {
        guard let continuacao else { return }
        if let erro {
            continuacao.resume(throwing: erro)
            return
        }
        let http = resposta as? HTTPURLResponse
        let status = http?.statusCode ?? 0
        guard (200..<300).contains(status), let temporario else {
            continuacao.resume(throwing: NSError(
                domain: "download", code: status,
                userInfo: [NSLocalizedDescriptionKey:
                    "servidor respondeu \(status) (SABR/PO pode ter barrado)"]))
            return
        }
        let hostFinal = http?.url?.host ?? ""
        guard http?.url?.scheme == "https",
              hostFinal == "googlevideo.com" || hostFinal.hasSuffix(".googlevideo.com"),
              http?.mimeType != "text/html", http?.mimeType != "application/json"
        else {
            continuacao.resume(throwing: NSError(domain: "download", code: 7, userInfo: [
                NSLocalizedDescriptionKey:
                    "resposta final não é mídia do googlevideo (redirect/erro)"]))
            return
        }
        let copia = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
        do {
            try FileManager.default.copyItem(at: temporario, to: copia)
            let tamanho = (try? copia.resourceValues(forKeys: [.fileSizeKey]))?
                .fileSize ?? 0
            let esperado = http?.expectedContentLength ?? -1
            guard tamanho > 0, esperado <= 0 || Int64(tamanho) == esperado else {
                try? FileManager.default.removeItem(at: copia)
                continuacao.resume(throwing: NSError(domain: "download", code: 8,
                    userInfo: [NSLocalizedDescriptionKey: "download incompleto"]))
                return
            }
            guard conteudoValido(copia, extensao: extensao) else {
                try? FileManager.default.removeItem(at: copia)
                continuacao.resume(throwing: NSError(domain: "download", code: 9,
                    userInfo: [NSLocalizedDescriptionKey:
                        "conteúdo baixado não é a mídia esperada"]))
                return
            }
            continuacao.resume(returning: copia)
        } catch {
            continuacao.resume(throwing: error)
        }
    }

    private func finalizarSucesso(_ destino: URL, geracao: Int) {
        guard geracao == geracaoProgresso else { return }
        geracaoProgresso += 1
        progresso = nil
        tarefaAtual = nil
        exportacaoAtual = nil
        arquivoPronto = destino
    }

    private func finalizarErro(_ erro: Error, geracao: Int, prefixo: String) {
        guard geracao == geracaoProgresso else { return }
        geracaoProgresso += 1
        progresso = nil
        tarefaAtual = nil
        exportacaoAtual = nil
        let ns = erro as NSError
        if canceladoPeloUsuario || erro is CancellationError
            || (ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled) {
            aviso = "Download cancelado."
        } else if ns.domain == NSURLErrorDomain, ns.code == NSURLErrorTimedOut {
            aviso = "\(prefixo): tempo esgotado (rede travou). Tente de novo."
        } else {
            aviso = "\(prefixo): \(erro.localizedDescription)"
        }
        canceladoPeloUsuario = false
    }

    func baixarEMuxar(_ opcao: OpcaoDownload, audio: String, titulo: String) {
        guard let uv = Self.urlConfiavel(opcao.url), let ua = Self.urlConfiavel(audio) else {
            aviso = "URL de download não confiável."
            return
        }
        arquivoPronto = nil
        aviso = nil
        erroValidacao = nil
        geracaoProgresso += 1; let geracao = geracaoProgresso
        progresso = 0
        canceladoPeloUsuario = false
        tarefaAtual = Task {
            do {
                let destino = try await self.muxar(
                    video: uv, audio: ua, opcao: opcao, titulo: titulo,
                    geracao: geracao)
                self.finalizarSucesso(destino, geracao: geracao)
            } catch {
                self.finalizarErro(error, geracao: geracao,
                                   prefixo: "Download adaptativo falhou")
            }
        }
    }

    private func muxar(
        video uv: URL, audio ua: URL, opcao: OpcaoDownload, titulo: String,
        geracao: Int
    ) async throws -> URL {
        defer { limparTemporarios() }
        // Vídeo + áudio (estimado) + saída do mux têm que caber.
        try garantirEspaco(para: min(opcao.tamanhoBytes, Int64.max / 4) * 2)
        // Progresso real combinado: vídeo 0–45%, áudio 0–45%, mux 90–100%.
        final class Fracoes { var video = 0.0; var audio = 0.0 }
        let f = Fracoes()
        func avancar() {
            guard geracao == geracaoProgresso, progresso != nil else { return }
            progresso = (f.video + f.audio) * jaci_token(Int32(TOKEN_DOWNLOAD_PROGRESSO_PESO))
        }
        let tarefaVideo = Task {
            try await baixarArquivo(uv, extensao: "mp4") { fracao in
                Task { @MainActor in f.video = fracao; avancar() }
            }
        }
        let tarefaAudio = Task {
            try await baixarArquivo(ua, extensao: "m4a") { fracao in
                Task { @MainActor in f.audio = fracao; avancar() }
            }
        }
        let fv: URL
        let fa: URL
        do {
            fv = try await tarefaVideo.value
            fa = try await tarefaAudio.value
        } catch {
            tarefaVideo.cancel()
            tarefaAudio.cancel()
            // Espera o outro lado assentar pra não vazar temporário.
            _ = try? await tarefaVideo.value
            _ = try? await tarefaAudio.value
            throw error
        }
        if Task.isCancelled || canceladoPeloUsuario { throw CancellationError() }
        let tamanhoVideo = (try? fv.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        let tamanhoAudio = (try? fa.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        try garantirEspaco(para: Int64(tamanhoVideo + tamanhoAudio))

        let comp = AVMutableComposition()
        let av = AVURLAsset(url: fv)
        let aa = AVURLAsset(url: fa)
        guard let tv = try await av.loadTracks(withMediaType: .video).first,
              let ta = try await aa.loadTracks(withMediaType: .audio).first,
              let cv = comp.addMutableTrack(
                withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
              let ca = comp.addMutableTrack(
                withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw NSError(domain: "mux", code: 1,
                             userInfo: [NSLocalizedDescriptionKey: "trilha não legível"]) }
        // Interseção dos timeRanges reais das trilhas (não a menor
        // duração dos assets, que pode passar do fim da trilha) e
        // rotação do vídeo original preservada (B9/B10).
        let faixaVideo = try await tv.load(.timeRange)
        let faixaAudio = try await ta.load(.timeRange)
        // Swift importa o 2º parâmetro C com rótulo: otherRange:.
        let intersecao = CMTimeRangeGetIntersection(faixaVideo, otherRange: faixaAudio)
        guard intersecao.duration.isValid, intersecao.duration.isNumeric,
              intersecao.duration.seconds > jaci_token(Int32(TOKEN_MUX_INTERSECAO_MINIMA_S)) else {
            throw NSError(domain: "mux", code: 6, userInfo: [
                NSLocalizedDescriptionKey:
                    "trilhas sem trecho comum aproveitável; tente áudio ou 360p progressivo"])
        }
        cv.preferredTransform = try await tv.load(.preferredTransform)
        try cv.insertTimeRange(intersecao, of: tv, at: .zero)
        try ca.insertTimeRange(intersecao, of: ta, at: .zero)
        // Exporta pra temporário; só vira destino no sucesso,
        // sem apagar download anterior (B16).
        let temporario = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString).appendingPathExtension("mp4")
        temporarios.insert(temporario)
        guard let exp = AVAssetExportSession(
            asset: comp, presetName: AVAssetExportPresetPassthrough) else {
            throw NSError(domain: "mux", code: 2, userInfo: [
                NSLocalizedDescriptionKey: "exportação indisponível neste aparelho"])
        }
        exp.outputURL = temporario
        exp.outputFileType = .mp4
        if Task.isCancelled || canceladoPeloUsuario { throw CancellationError() }
        exportacaoAtual = exp
        // AVAssetExportSession.progress é Float: acompanha por
        // polling curto, com teto de 10 min (timeout do mux).
        final class EstadoExport { var estourouTempo = false }
        let estado = EstadoExport()
        let vigia = Task { @MainActor in
            let limite = Date().addingTimeInterval(jaci_token(Int32(TOKEN_TIMEOUT_MUX_S)))
            // .unknown (antes de começar) continua vigiando.
            while exp.status == .exporting || exp.status == .waiting
                || exp.status == .unknown {
                // Cancelar na janela do mux: mesmo se o toque
                // caiu antes de exportacaoAtual existir, a vigia
                // cancela o export em andamento.
                if canceladoPeloUsuario || Task.isCancelled {
                    exp.cancelExport()
                    break
                }
                if Date() > limite {
                    estado.estourouTempo = true
                    exp.cancelExport()
                    break
                }
                if geracao == geracaoProgresso, progresso != nil {
                    progresso = jaci_token(Int32(TOKEN_DOWNLOAD_PROGRESSO_MUX_INICIO))
                        + Double(exp.progress)
                        * (1 - jaci_token(Int32(TOKEN_DOWNLOAD_PROGRESSO_MUX_INICIO)))
                }
                try? await Task.sleep(nanoseconds: UInt64(
                        jaci_token(Int32(TOKEN_MUX_POLLING_MS)) * 1_000_000))
            }
        }
        await exp.export()
        vigia.cancel()
        exportacaoAtual = nil
        if estado.estourouTempo {
            throw NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut, userInfo: [
                NSLocalizedDescriptionKey: "mux passou de 10 minutos"])
        }
        if Task.isCancelled || canceladoPeloUsuario { throw CancellationError() }
        guard exp.status == .completed else {
            // Erro real do export, não genérico.
            if let erroExport = exp.error { throw erroExport }
            throw NSError(domain: "mux", code: 3, userInfo: [
                NSLocalizedDescriptionKey:
                    "mux falhou (status \(exp.status.rawValue)); tente áudio ou 360p progressivo"])
        }
        return try moverParaDestinoLivre(
            temporario, nomeBase: nomeBase(titulo: titulo, soAudio: false),
            extensao: "mp4")
    }

    func baixar(_ opcao: OpcaoDownload, titulo: String) {
        // Valida TUDO antes de fechar a folha: erro aparece
        // dentro da folha (erroValidacao), não atrás dela.
        guard !ocupado else {
            erroValidacao = "Já tem um download em andamento."
            return
        }
        // Opções são de um vídeo: se a página já é outro, não baixa
        // o vídeo errado com o título certo.
        if let dono = videoIdOpcoes,
           Self.idVideo(de: PonteWeb.compartilhada.web?.url) != dono {
            erroValidacao =
                "O vídeo mudou desde que as opções abriram. Toque em Download de novo."
            return
        }
        guard Self.urlConfiavel(opcao.url) != nil else {
            erroValidacao = "URL de download não confiável."
            return
        }
        if let ua = opcao.urlAudio, !ua.isEmpty {
            guard Self.urlConfiavel(ua) != nil else {
                erroValidacao = "URL de download não confiável."
                return
            }
            // Download válido: arquivo/aviso velhos saem da fila.
            arquivoPronto = nil
            aviso = nil
            erroValidacao = nil
            mostrandoFolha = false
            baixarEMuxar(opcao, audio: ua, titulo: titulo)
            return
        }
        guard let url = Self.urlConfiavel(opcao.url) else {
            erroValidacao = "URL de download não confiável."
            return
        }
        arquivoPronto = nil
        aviso = nil
        erroValidacao = nil
        mostrandoFolha = false
        geracaoProgresso += 1; let geracao = geracaoProgresso
        progresso = 0
        canceladoPeloUsuario = false
        tarefaAtual = Task {
            do {
                let destino = try await self.baixarSimples(
                    opcao: opcao, url: url, titulo: titulo, geracao: geracao)
                self.finalizarSucesso(destino, geracao: geracao)
            } catch {
                self.finalizarErro(error, geracao: geracao, prefixo: "Download falhou")
            }
        }
    }

    private func baixarSimples(
        opcao: OpcaoDownload, url: URL, titulo: String, geracao: Int
    ) async throws -> URL {
        defer { limparTemporarios() }
        try garantirEspaco(para: opcao.tamanhoBytes)
        let temporario = try await baixarArquivo(url, extensao: opcao.extensaoFinal) { f in
            Task { @MainActor in
                if geracao == self.geracaoProgresso, self.progresso != nil {
                    self.progresso = f
                }
            }
        }
        if Task.isCancelled || canceladoPeloUsuario { throw CancellationError() }
        return try moverParaDestinoLivre(
            temporario, nomeBase: nomeBase(titulo: titulo, soAudio: opcao.soAudio),
            extensao: opcao.extensaoFinal)
    }
}

struct FolhaQualidade: View {
    @ObservedObject var gerenciador: GerenciadorDownloads
    let titulo: String

    var body: some View {
        NavigationStack {
            List {
                if let erro = gerenciador.erroValidacao {
                    Text(erro).foregroundStyle(.red)
                        .accessibilityLabel("Erro: \(erro)")
                }
                ForEach(gerenciador.opcoes) { opcao in
                Button {
                    gerenciador.baixar(opcao, titulo: titulo)
                } label: {
                    HStack {
                        Image(systemName: opcao.soAudio ? "music.note" : "film")
                        VStack(alignment: .leading) {
                            Text(opcao.rotulo)
                            if let idioma = opcao.idiomaTrilha, !idioma.isEmpty {
                                Text(opcao.nomeTrilha?.isEmpty == false
                                    ? "\(opcao.nomeTrilha ?? "") · \(idioma)"
                                    : idioma)
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        Text(opcao.tamanhoTexto).foregroundStyle(.secondary)
                    }.frame(minHeight: 44)
                }
                .accessibilityLabel(
                    "Baixar \(opcao.rotulo)\(opcao.tamanhoTexto.isEmpty ? "" : ", \(opcao.tamanhoTexto)")")
                }
            }
            .navigationTitle(titulo)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancelar") {
                        gerenciador.erroValidacao = nil
                        gerenciador.mostrandoFolha = false
                    }
                    .frame(minHeight: 44)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
