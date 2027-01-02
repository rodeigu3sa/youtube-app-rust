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
    var id: Int { itag }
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
    guard let ponteiro = gerar(&tamanho), tamanho > 0 else { return "" }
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
    private var observacoes: [NSKeyValueObservation] = []
    private var ultimoMotivo = ""
    var ocupado: Bool { progresso != nil }

    private static func urlConfiavel(_ texto: String) -> URL? {
        guard let url = URL(string: texto), url.scheme == "https",
              url.host == "googlevideo.com" || url.host?.hasSuffix(".googlevideo.com") == true
        else { return nil }
        return url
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

    private func nomeBase(titulo: String, soAudio: Bool) -> String {
        let completo = textoDoNucleo { jaci_nome_arquivo(titulo, soAudio ? 1 : 0, $0) }
        let base = (completo as NSString).deletingPathExtension
        return base.isEmpty ? "video" : base
    }

    func pedirOpcoes(da web: WKWebView) {
        guard !ocupado else { aviso = "Já tem um download em andamento."; return }
        arquivoPronto = nil
        // Título + resposta conferidos contra o vídeo da URL (B20):
        // resposta de outro vídeo (transição SPA) é descartada.
        let js = """
        (()=>{const r=window.__jaciResposta||window.ytInitialPlayerResponse||{};
        const idUrl=new URLSearchParams(location.search).get('v')||
          (location.pathname.match(/^\\/shorts\\/([^/?#]+)/)||[])[1]||'';
        const idResp=(r.videoDetails&&r.videoDetails.videoId)||'';
        return JSON.stringify({titulo:document.title.replace(/ - YouTube$/,''),
          confere:!idResp||!idUrl||idResp===idUrl,resposta:r});})()
        """
        web.evaluateJavaScript(js) { [weak self] resultado, _ in
            guard let self, let texto = resultado as? String,
                  let dados = texto.data(using: .utf8),
                  let pacote = try? JSONSerialization.jsonObject(with: dados) as? [String: Any]
            else { self?.aviso = "Não consegui ler o vídeo atual. Tente de novo."; return }
            if let titulo = pacote["titulo"] as? String, !titulo.isEmpty {
                self.tituloAtual = titulo
            }
            let confere = (pacote["confere"] as? Bool) ?? false
            let resposta = confere ? (pacote["resposta"] as? [String: Any] ?? [:]) : [:]
            let respostaTexto = (try? JSONSerialization.data(withJSONObject: resposta))
                .flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
            self.ultimoMotivo = textoDoNucleo { jaci_motivo_sem_opcoes(respostaTexto, $0) }
            let json = textoDoNucleo { jaci_download_opcoes(respostaTexto, $0) }
            self.opcoes = (try? JSONDecoder().decode(
                [OpcaoDownload].self, from: Data(json.utf8))) ?? []
            if self.opcoes.isEmpty {
                self.tentarInnerTube(da: web)
            } else {
                self.mostrandoFolha = true
            }
        }
    }

    func tentarInnerTube(da web: WKWebView) {
        let caminho = web.url?.path ?? ""
        let id = URLComponents(url: web.url ?? URL(string: "https://m.youtube.com")!,
                               resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == "v" })?.value
            ?? (caminho.hasPrefix("/shorts/") ? String(caminho.dropFirst(8)) : nil)
        guard let id, !id.isEmpty else {
            aviso = "Download indisponível: abra o vídeo e tente de novo."
            return
        }
        // Cadeia sem cipher/PO primeiro (fontes 02/01/2027):
        // visionos → web_embedded → android_vr → demais.
        let clientes: [[String: Any]] = [
            ["clientName": "VISION_OS", "clientVersion": "1.0", "deviceMake": "Apple",
             "deviceModel": "RealityDevice14,1", "hl": "pt", "gl": "BR"],
            ["clientName": "WEB_EMBEDDED_PLAYER", "clientVersion": "1.20240101.00.00",
             "hl": "pt", "gl": "BR"],
            ["clientName": "ANDROID_VR", "clientVersion": "1.60.19", "androidSdkVersion": 32,
             "deviceMake": "Oculus", "deviceModel": "Quest 3", "hl": "pt", "gl": "BR"],
            ["clientName": "TVHTML5_SIMPLY_EMBEDDED_PLAYER", "clientVersion": "2.0",
             "hl": "pt", "gl": "BR"],
            ["clientName": "IOS", "clientVersion": "19.45.4", "deviceMake": "Apple",
             "deviceModel": "iPhone16,2", "hl": "pt", "gl": "BR"],
            ["clientName": "ANDROID", "clientVersion": "19.09.37", "androidSdkVersion": 30,
             "hl": "pt", "gl": "BR"]]
        func tentar(_ i: Int) {
            if i >= clientes.count {
                Task { @MainActor in
                    let motivo = self.ultimoMotivo.isEmpty ? "sem URL direta" : self.ultimoMotivo
                    self.aviso = "Download bloqueado neste vídeo: \(motivo). "
                        + "A rota de download não usa seu login do app, então vídeo "
                        + "com restrição de idade/login pode falhar mesmo logado."
                }
                return
            }
            var req = URLRequest(url: URL(string: "https://www.youtube.com/youtubei/v1/player?prettyPrint=false")!)
            req.httpMethod = "POST"
            req.timeoutInterval = 15 // B19: sem esperar pra sempre
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try? JSONSerialization.data(withJSONObject: [
                "context": ["client": clientes[i]], "videoId": id,
                "playbackContext": ["contentPlaybackContext": ["html5Preference": "HTML5_PREF_WANTS"]],
                "racyCheckOk": true, "contentCheckOk": true])
            URLSession.shared.dataTask(with: req) { [weak self] dados, resposta, _ in
                guard let self, let dados,
                      (resposta as? HTTPURLResponse)?.statusCode == 200,
                      let texto = String(data: dados, encoding: .utf8) else {
                    tentar(i + 1); return
                }
                Task { @MainActor in
                    let motivo = textoDoNucleo { jaci_motivo_sem_opcoes(texto, $0) }
                    if !motivo.isEmpty { self.ultimoMotivo = motivo }
                    let json = textoDoNucleo { jaci_download_opcoes(texto, $0) }
                    let ops = (try? JSONDecoder().decode(
                        [OpcaoDownload].self, from: Data(json.utf8))) ?? []
                    if ops.isEmpty { tentar(i + 1) }
                    else { self.opcoes = ops; self.mostrandoFolha = true }
                }
            }.resume()
        }
        tentar(0)
    }

    /// Baixa um arquivo com progresso real e HTTP checado (B14/B15).
    /// Devolve cópia estável (o temporário do sistema some no fim).
    private func baixarArquivo(_ url: URL, aoProgredir: @escaping (Double) -> Void) async throws -> URL {
        try await withCheckedThrowingContinuation { continuacao in
            let tarefa = URLSession.shared.downloadTask(with: url) { temporario, resposta, erro in
                let status = (resposta as? HTTPURLResponse)?.statusCode ?? 0
                guard erro == nil, (200..<300).contains(status), let temporario else {
                    continuacao.resume(throwing: NSError(
                        domain: "download", code: status,
                        userInfo: [NSLocalizedDescriptionKey:
                            "servidor respondeu \(status) (SABR/PO pode ter barrado)"]))
                    return
                }
                let copia = FileManager.default.temporaryDirectory
                    .appendingPathComponent(UUID().uuidString)
                do {
                    try FileManager.default.copyItem(at: temporario, to: copia)
                    continuacao.resume(returning: copia)
                } catch {
                    continuacao.resume(throwing: error)
                }
            }
            let obs = tarefa.progress.observe(\.fractionCompleted) { progresso, _ in
                aoProgredir(progresso.fractionCompleted)
            }
            observacoes.append(obs)
            tarefa.resume()
        }
    }

    func baixarEMuxar(_ opcao: OpcaoDownload, audio: String, titulo: String) {
        guard let uv = Self.urlConfiavel(opcao.url), let ua = Self.urlConfiavel(audio) else {
            aviso = "URL de download não confiável."
            return
        }
        progresso = 0
        arquivoPronto = nil
        // Progresso real combinado: vídeo 0–45%, áudio 0–45%, mux 90–100%.
        final class Fracoes { var video = 0.0; var audio = 0.0 }
        let fracoes = Fracoes()
        Task {
            do {
                async let arquivoVideo = baixarArquivo(uv) { f in
                    Task { @MainActor in
                        fracoes.video = f
                        self.progresso = (fracoes.video + fracoes.audio) * 0.45
                    }
                }
                async let arquivoAudio = baixarArquivo(ua) { f in
                    Task { @MainActor in
                        fracoes.audio = f
                        self.progresso = (fracoes.video + fracoes.audio) * 0.45
                    }
                }
                let (fv, fa) = try await (arquivoVideo, arquivoAudio)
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
                // Duração = menor das duas trilhas (B9) e rotação
                // do vídeo original preservada (B10).
                let durVideo = try await av.load(.duration)
                let durAudio = try await aa.load(.duration)
                let dur = CMTimeMinimum(durVideo, durAudio)
                cv.preferredTransform = try await tv.load(.preferredTransform)
                try cv.insertTimeRange(CMTimeRange(start: .zero, duration: dur), of: tv, at: .zero)
                try ca.insertTimeRange(CMTimeRange(start: .zero, duration: dur), of: ta, at: .zero)
                // Exporta pra temporário; só vira destino no sucesso,
                // sem apagar download anterior (B16).
                let temporario = FileManager.default.temporaryDirectory
                    .appendingPathComponent(UUID().uuidString).appendingPathExtension("mp4")
                guard let exp = AVAssetExportSession(
                    asset: comp, presetName: AVAssetExportPresetPassthrough) else {
                    throw NSError(domain: "mux", code: 2)
                }
                exp.outputURL = temporario
                exp.outputFileType = .mp4
                // AVAssetExportSession.progress é Float: acompanha
                // por polling curto enquanto exporta.
                let vigia = Task { @MainActor in
                    while exp.status == .exporting || exp.status == .waiting {
                        self.progresso = 0.9 + Double(exp.progress) * 0.1
                        try? await Task.sleep(nanoseconds: 200_000_000)
                    }
                }
                await exp.export()
                vigia.cancel()
                guard exp.status == .completed else {
                    try? FileManager.default.removeItem(at: temporario)
                    throw NSError(domain: "mux", code: 3,
                                  userInfo: [NSLocalizedDescriptionKey:
                                      "mux falhou; tente áudio ou 360p progressivo"])
                }
                let destino = Self.destinoLivre(
                    nomeBase: nomeBase(titulo: titulo, soAudio: false), extensao: "mp4")
                try FileManager.default.moveItem(at: temporario, to: destino)
                progresso = nil
                observacoes.removeAll()
                arquivoPronto = destino
            } catch {
                progresso = nil
                observacoes.removeAll()
                aviso = "Download adaptativo falhou: \(error.localizedDescription)"
            }
        }
    }

    func baixar(_ opcao: OpcaoDownload, titulo: String) {
        mostrandoFolha = false
        guard !ocupado else { aviso = "Já tem um download em andamento."; return }
        if let ua = opcao.urlAudio, !ua.isEmpty {
            baixarEMuxar(opcao, audio: ua, titulo: titulo)
            return
        }
        guard let url = Self.urlConfiavel(opcao.url) else {
            aviso = "URL de download não confiável."
            return
        }
        progresso = 0
        arquivoPronto = nil
        Task {
            do {
                let temporario = try await baixarArquivo(url) { f in
                    Task { @MainActor in self.progresso = f }
                }
                let destino = Self.destinoLivre(
                    nomeBase: nomeBase(titulo: titulo, soAudio: opcao.soAudio),
                    extensao: opcao.extensaoFinal)
                try FileManager.default.moveItem(at: temporario, to: destino)
                progresso = nil
                observacoes.removeAll()
                arquivoPronto = destino
            } catch {
                progresso = nil
                observacoes.removeAll()
                aviso = "Download falhou: \(error.localizedDescription)"
            }
        }
    }
}

struct FolhaQualidade: View {
    @ObservedObject var gerenciador: GerenciadorDownloads
    let titulo: String

    var body: some View {
        NavigationStack {
            List(gerenciador.opcoes) { opcao in
                Button {
                    gerenciador.baixar(opcao, titulo: titulo)
                } label: {
                    HStack {
                        Image(systemName: opcao.soAudio ? "music.note" : "film")
                        Text(opcao.rotulo)
                        Spacer()
                        Text(opcao.tamanhoTexto).foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("Baixar")
            .navigationBarTitleDisplayMode(.inline)
        }
        .presentationDetents([.medium, .large])
    }
}
