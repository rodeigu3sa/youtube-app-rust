import SwiftUI

@main
struct YouTubeDoAndersonApp: App {
    @StateObject private var downloads = GerenciadorDownloads()
    @State private var urlAtual = ""
    private let relogio = Timer.publish(every: 0.8, on: .main, in: .common).autoconnect()

    init() { AtualizadorOTA.verificar() }

    var body: some Scene {
        WindowGroup {
            ZStack(alignment: .bottomTrailing) {
                TelaYouTube().ignoresSafeArea()

                // Voltar nativo só fora do YouTube principal / Music.
                if !urlAtual.contains("m.youtube.com") || urlAtual.contains("music.youtube.com") {
                Button {
                    PonteWeb.compartilhada.web?.goBack()
                } label: {
                    Image(systemName: "chevron.left.circle.fill")
                        .font(.system(size: 22))
                        .symbolRenderingMode(.hierarchical)
                }
                .frame(width: 44, height: 44)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(.leading, 18)
                .padding(.top, 54)
                }

                if urlAtual.contains("/watch") || urlAtual.contains("/shorts") {
                Button {
                    if let web = PonteWeb.compartilhada.web {
                        downloads.pedirOpcoes(da: web)
                    }
                } label: {
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.system(size: 22))
                        .symbolRenderingMode(.hierarchical)
                }
                .padding(.trailing, 18)
                .padding(.bottom, 96)
                .frame(width: 44, height: 44)
                }

                if downloads.progresso != nil {
                    ProgressView("Baixando…", value: downloads.progresso ?? 0)
                        .padding()
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .onReceive(relogio) { _ in urlAtual = PonteWeb.compartilhada.web?.url?.absoluteString ?? "" }
            .sheet(isPresented: $downloads.mostrandoFolha) {
                FolhaQualidade(gerenciador: downloads, titulo: downloads.tituloAtual)
            }
            .sheet(item: $downloads.arquivoPronto) { arquivo in
                ShareLink(item: arquivo) {
                    Label("Salvar / compartilhar", systemImage: "square.and.arrow.up")
                        .padding()
                }
                .presentationDetents([.medium])
            }
            .alert("Download", isPresented: .constant(downloads.aviso != nil)) {
                Button("OK") { downloads.aviso = nil }
            } message: {
                Text(downloads.aviso ?? "")
            }
        }
    }
}

extension URL: @retroactive Identifiable {
    public var id: String { absoluteString }
}
