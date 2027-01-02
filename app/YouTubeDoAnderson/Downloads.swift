import SwiftUI
import WebKit
import AVFoundation

/// UI/UX nativa de download: botão flutuante, folha de qualidade,
/// progresso e compartilhamento — tudo SwiftUI. A regra (quais
/// formatos, ordem, nome) vem do núcleo Rust; aqui só desenho/toque,
/// URLSession e Arquivos.
struct OpcaoDownload: Decodable, Identifiable {
    let itag: Int
    let rotulo: String
    let url: String
    let soAudio: Bool
    let tamanhoBytes: Int64
    let urlAudio: String?
    var id: Int { itag }
    var tamanhoTexto: String {
        tamanhoBytes > 0
            ? ByteCountFormatter.string(fromByteCount: tamanhoBytes, countStyle: .file)
            : ""
    }
}

@MainActor
final class GerenciadorDownloads: ObservableObject {
    @Published var opcoes: [OpcaoDownload] = []
    @Published var tituloAtual = "video"
    private var observacao: NSKeyValueObservation?
    @Published var mostrandoFolha = false
    @Published var progresso: Double?
    @Published var arquivoPronto: URL?
    @Published var aviso: String?

    func pedirOpcoes(da web: WKWebView) {
        web.evaluateJavaScript("document.title.replace(/ - YouTube$/, '')") { [weak self] valor, _ in
            if let titulo = valor as? String, !titulo.isEmpty {
                Task { @MainActor in self?.tituloAtual = titulo }
            }
        }
        let js = "JSON.stringify(window.__jaciResposta || window.ytInitialPlayerResponse || {})"
        web.evaluateJavaScript(js) { [weak self] resultado, _ in
            guard let self, let resposta = resultado as? String else { return }
            var tamanho = 0
            guard let ponteiro = jaci_download_opcoes(resposta, &tamanho), tamanho > 0 else {
                self.aviso = "Sem opções de download neste vídeo."
                return
            }
            let json = Data(bytes: ponteiro, count: tamanho)
            jaci_liberar_texto(ponteiro, tamanho)
            self.opcoes = (try? JSONDecoder().decode([OpcaoDownload].self, from: json)) ?? []
            if self.opcoes.isEmpty {
                self.tentarInnerTube(da: web)
            } else {
                self.mostrandoFolha = true
            }
        }
    }

    func tentarInnerTube(da web: WKWebView) {
        let caminho = web.url?.path ?? ""
        let id = URLComponents(url:web.url ?? URL(string:"https://m.youtube.com")!,resolvingAgainstBaseURL:false)?.queryItems?.first(where:{$0.name=="v"})?.value ?? (caminho.hasPrefix("/shorts/") ? String(caminho.dropFirst(8)) : nil)
        guard let id, !id.isEmpty else { aviso="Download indisponível: abra o vídeo e tente de novo."; return }
        let clientes: [[String:Any]] = [
          ["clientName":"VISION_OS","clientVersion":"1.0","deviceMake":"Apple","deviceModel":"RealityDevice14,1","hl":"pt","gl":"BR"],
          ["clientName":"ANDROID_VR","clientVersion":"1.60.19","androidSdkVersion":32,"deviceMake":"Oculus","deviceModel":"Quest 3","hl":"pt","gl":"BR"],
          ["clientName":"IOS","clientVersion":"19.45.4","deviceMake":"Apple","deviceModel":"iPhone16,2","hl":"pt","gl":"BR"],
          ["clientName":"ANDROID","clientVersion":"19.09.37","androidSdkVersion":30,"hl":"pt","gl":"BR"],
          ["clientName":"TVHTML5_SIMPLY_EMBEDDED_PLAYER","clientVersion":"2.0","hl":"pt","gl":"BR"],
          ["clientName":"WEB_EMBEDDED_PLAYER","clientVersion":"1.20240101.00.00","hl":"pt","gl":"BR"]]
        func tentar(_ i:Int){
          if i>=clientes.count { Task{@MainActor in self.aviso="Download bloqueado pelo YouTube (SABR/cipher/PO token) em 6 clientes. Sem URL direta — nem áudio liberou."}; return }
          var req=URLRequest(url:URL(string:"https://www.youtube.com/youtubei/v1/player?prettyPrint=false")!)
          req.httpMethod="POST"; req.setValue("application/json",forHTTPHeaderField:"Content-Type")
          req.httpBody=try? JSONSerialization.data(withJSONObject:["context":["client":clientes[i]],"videoId":id,"playbackContext":["contentPlaybackContext":["html5Preference":"HTML5_PREF_WANTS"]],"racyCheckOk":true,"contentCheckOk":true])
          URLSession.shared.dataTask(with:req){ [weak self] dados,_,_ in
            guard let self, let dados, let texto=String(data:dados,encoding:.utf8) else { tentar(i+1); return }
            var tam=0; guard let ptr=jaci_download_opcoes(texto,&tam),tam>0 else { tentar(i+1); return }
            let json=Data(bytes:ptr,count:tam); jaci_liberar_texto(ptr,tam)
            let ops=(try? JSONDecoder().decode([OpcaoDownload].self,from:json)) ?? []
            if ops.isEmpty { tentar(i+1) } else { Task{@MainActor in self.opcoes=ops; self.mostrandoFolha=true} }
          }.resume()
        }
        tentar(0)
    }

    func baixarEMuxar(_ opcao: OpcaoDownload, audio: String, titulo: String) {
        guard let uv = URL(string: opcao.url), let ua = URL(string: audio),
              [uv, ua].allSatisfy({ $0.scheme == "https" && ($0.host == "googlevideo.com" || $0.host?.hasSuffix(".googlevideo.com") == true) }) else { aviso = "URL de download não confiável."; return }
        progresso = 0
        Task {
            do {
                let (fv, _) = try await URLSession.shared.download(from: uv)
                let (fa, _) = try await URLSession.shared.download(from: ua)
                let comp = AVMutableComposition()
                let av = AVURLAsset(url: fv); let aa = AVURLAsset(url: fa)
                guard let tv = try await av.loadTracks(withMediaType: .video).first,
                      let ta = try await aa.loadTracks(withMediaType: .audio).first,
                      let cv = comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
                      let ca = comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else { throw NSError(domain: "mux", code: 1) }
                let dur = try await av.load(.duration)
                try cv.insertTimeRange(CMTimeRange(start: .zero, duration: dur), of: tv, at: .zero)
                try ca.insertTimeRange(CMTimeRange(start: .zero, duration: dur), of: ta, at: .zero)
                let nome = (titulo.isEmpty ? "video" : titulo).components(separatedBy: CharacterSet(charactersIn: "/\\:")).joined(separator: "-")
                let destino = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent(nome).appendingPathExtension("mp4")
                try? FileManager.default.removeItem(at: destino)
                guard let exp = AVAssetExportSession(asset: comp, presetName: AVAssetExportPresetPassthrough) else { throw NSError(domain: "mux", code: 2) }
                exp.outputURL = destino; exp.outputFileType = .mp4
                await exp.export()
                progresso = nil
                if exp.status == .completed { arquivoPronto = destino } else { aviso = "Mux falhou; tente áudio ou 360p progressivo." }
            } catch { progresso = nil; aviso = "Download adaptativo falhou (SABR/PO pode ter barrado)." }
        }
    }
    func baixar(_ opcao: OpcaoDownload, titulo: String) {
        mostrandoFolha = false
        if let ua = opcao.urlAudio, !ua.isEmpty { baixarEMuxar(opcao, audio: ua, titulo: titulo); return }
        guard let url = URL(string: opcao.url), url.scheme == "https",
              url.host == "googlevideo.com" || url.host?.hasSuffix(".googlevideo.com") == true else {
            aviso = "URL de download não confiável."
            return
        }
        progresso = 0
        let tarefa = URLSession.shared.downloadTask(with: url) { [weak self] temporario, resposta, erro in
            // Copia JÁ: o iOS pode apagar o temporário ao fim deste bloco.
            let copia = temporario.flatMap { origem -> URL? in
                let destino = FileManager.default.temporaryDirectory
                    .appendingPathComponent(UUID().uuidString)
                return (try? FileManager.default.copyItem(at: origem, to: destino)) != nil
                    ? destino : nil
            }
            Task { @MainActor in
                guard let self else { return }
                self.progresso = nil
                let status = (resposta as? HTTPURLResponse)?.statusCode ?? 0
                guard erro == nil, (200..<300).contains(status), let temporario = copia else {
                    self.aviso = "Download falhou. Tenta de novo."
                    return
                }
                let nome = titulo.isEmpty ? "video" : titulo
                    .components(separatedBy: CharacterSet(charactersIn: "/\\:"))
                    .joined(separator: "-")
                let destino = FileManager.default
                    .urls(for: .documentDirectory, in: .userDomainMask)[0]
                    .appendingPathComponent(nome)
                    .appendingPathExtension(opcao.soAudio ? "m4a" : "mp4")
                try? FileManager.default.removeItem(at: destino)
                do {
                    try FileManager.default.moveItem(at: temporario, to: destino)
                    self.arquivoPronto = destino
                } catch {
                    self.aviso = "Não consegui salvar o arquivo."
                }
            }
        }
        observacao = tarefa.progress.observe(\.fractionCompleted) { [weak self] progresso, _ in
            Task { @MainActor in self?.progresso = progresso.fractionCompleted }
        }
        tarefa.resume()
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
