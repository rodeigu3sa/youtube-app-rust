import SwiftUI

@main
struct YouTubeDoAndersonApp: App {
    @StateObject private var downloads = GerenciadorDownloads()
    @State private var urlAtual = ""
    private let relogio = Timer.publish(every: 0.8, on: .main, in: .common).autoconnect()

    init() { AtualizadorOTA.verificar() }
    func ir(_ u:String){ if let url=URL(string:u){ PonteWeb.compartilhada.web?.load(URLRequest(url:url)) } }
    @ViewBuilder func aba(_ t:String,_ i:String,_ u:String)->some View{ Button{ir(u)}label:{VStack(spacing:1){Image(systemName:i).font(.system(size:20));Text(t).font(.system(size:10,weight:.medium))}.frame(maxWidth:.infinity,minHeight:44)}.foregroundStyle(.primary) }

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


                // Chrome NATIVO (ilha + topo): não depende de script/OTA.
                VStack(spacing:0){
                  HStack(spacing:14){
                    Button{ir("https://m.youtube.com/")}label:{HStack(spacing:5){Image(systemName:"play.rectangle.fill").foregroundStyle(.red).font(.title2);Text("YouTube").font(.headline).foregroundStyle(.primary)}}
                    Spacer()
                    Button{ir("https://music.youtube.com/")}label:{Label("Music",systemImage:"music.note").font(.subheadline.bold())}
                    Button{ir("https://accounts.google.com/ServiceLogin?service=youtube&continue=https%3A%2F%2Fm.youtube.com%2F")}label:{Text("Entrar").font(.subheadline.bold()).padding(.horizontal,12).frame(height:32).overlay(Capsule().stroke(.secondary))}
                    Button{ir("https://m.youtube.com/feed/notifications")}label:{Image(systemName:"bell")}
                  }.padding(.horizontal,16).padding(.top,54).padding(.bottom,8).background(.ultraThinMaterial)
                  Spacer()
                  if urlAtual.contains("/watch") {
                    Button{ir("https://m.youtube.com/")}label:{Label("Minimizar vídeo",systemImage:"chevron.down").font(.subheadline.bold()).padding(.horizontal,16).frame(height:44).background(.ultraThinMaterial,in:Capsule())}.padding(.bottom,8)
                  }
                  HStack{
                    aba("Início","house.fill","https://m.youtube.com/")
                    aba("Shorts","bolt.fill","https://m.youtube.com/shorts")
                    aba("Music","music.note","https://music.youtube.com/")
                    aba("Você","person.crop.circle","https://m.youtube.com/feed/you")
                  }.padding(5).frame(height:62).background(.ultraThinMaterial,in:Capsule()).overlay(Capsule().stroke(.white.opacity(0.35))).shadow(radius:12,y:4).padding(.horizontal,24).padding(.bottom,14)
                }
                Text("OTA \(AtualizadorOTA.versaoInstalada()) · chrome nativo").font(.caption2).foregroundStyle(.secondary).frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topTrailing).padding(.top,100).padding(.trailing,8)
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
