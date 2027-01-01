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
                self.aviso = "Este vídeo não expôs URL direta de download."
            } else {
                self.mostrandoFolha = true
            }
        }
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
