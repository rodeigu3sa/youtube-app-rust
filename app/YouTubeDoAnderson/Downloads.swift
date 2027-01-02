import SwiftUI
import WebKit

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
        guard let url = web.url, let id = URLComponents(url:url,resolvingAgainstBaseURL:false)?.queryItems?.first(where:{$0.name=="v"})?.value else { aviso="Download indisponível: abra o vídeo e tente de novo."; return }
        var req = URLRequest(url: URL(string:"https://www.youtube.com/youtubei/v1/player?prettyPrint=false")!)
        req.httpMethod="POST"; req.setValue("application/json",forHTTPHeaderField:"Content-Type")
        req.setValue("com.google.android.youtube/19.09.37 (Linux; U; Android 11) gzip",forHTTPHeaderField:"User-Agent")
        req.httpBody = try? JSONSerialization.data(withJSONObject:["context":["client":["clientName":"ANDROID_VR","clientVersion":"1.60.19","androidSdkVersion":32,"deviceMake":"Oculus","deviceModel":"Quest 3","hl":"pt","gl":"BR"]],"videoId":id,"playbackContext":["contentPlaybackContext":["html5Preference":"HTML5_PREF_WANTS"]],"racyCheckOk":true,"contentCheckOk":true])
        URLSession.shared.dataTask(with:req){ [weak self] dados,_,_ in
            guard let self, let dados, let texto=String(data:dados,encoding:.utf8) else { Task{@MainActor in self?.aviso="Download bloqueado pelo YouTube (SABR/cipher)."}; return }
            var tam=0
            guard let ptr=jaci_download_opcoes(texto,&tam),tam>0 else { Task{@MainActor in self.aviso="Download bloqueado pelo YouTube (SABR/cipher)."}; return }
            let json=Data(bytes:ptr,count:tam); jaci_liberar_texto(ptr,tam)
            let ops=(try? JSONDecoder().decode([OpcaoDownload].self,from:json)) ?? []
            Task{@MainActor in if ops.isEmpty{self.aviso="Download bloqueado pelo YouTube (SABR/cipher/PO token). Sem URL direta."}else{self.opcoes=ops;self.mostrandoFolha=true}}
        }.resume()
    }
    func baixar(_ opcao: OpcaoDownload, titulo: String) {
        mostrandoFolha = false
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
