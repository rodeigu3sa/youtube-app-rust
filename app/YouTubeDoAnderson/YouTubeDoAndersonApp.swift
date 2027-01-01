import SwiftUI

@main
struct YouTubeDoAndersonApp: App {
    @StateObject private var downloads = GerenciadorDownloads()

    init() { AtualizadorOTA.verificar() }

    var body: some Scene {
        WindowGroup {
            ZStack(alignment: .bottomTrailing) {
                TelaYouTube().ignoresSafeArea()

                // Botão nativo de download (vidro, como a barra do app).
                Button {
                    if let web = PonteWeb.compartilhada.web {
                        downloads.pedirOpcoes(da: web)
                    }
                } label: {
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.system(size: 30))
                        .symbolRenderingMode(.hierarchical)
                }
                .padding(.trailing, 18)
                .padding(.bottom, 96)

                if downloads.progresso != nil {
                    ProgressView("Baixando…")
                        .padding()
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .sheet(isPresented: $downloads.mostrandoFolha) {
                FolhaQualidade(gerenciador: downloads, titulo: "video")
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
