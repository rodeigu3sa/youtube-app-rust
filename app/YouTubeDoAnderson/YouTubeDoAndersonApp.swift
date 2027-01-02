import SwiftUI

@main
struct YouTubeDoAndersonApp: App {
    @StateObject private var downloads = GerenciadorDownloads()
    @State private var urlAtual = ""
    @State private var logado: Bool? = nil
    @State private var mostrandoBusca = false
    @State private var termoBusca = ""
    @State private var inicioCarga = Date()
    @State private var primeiraCarga = true
    @State private var minimizado = false
    @State private var ultimasRotas: [String: String] = [:]
    @State private var avisoLogin = false
    private let relogio = Timer.publish(every: 0.8, on: .main, in: .common).autoconnect()
    init() { AtualizadorOTA.verificar() }
    var caminho: String { URL(string: urlAtual)?.path ?? "" }
    var emVideo: Bool { caminho.hasPrefix("/watch") }
    var emShorts: Bool { caminho.hasPrefix("/shorts") }
    func ir(_ u: String) {
        guard let web = PonteWeb.compartilhada.web, let url = URL(string: u) else { return }
        if web.url?.absoluteString == u { return } // SPA: não recarrega mesma rota
        minimizado = false
        if url.host == "youtube.com" || url.host?.hasSuffix(".youtube.com") == true, url.host != "music.youtube.com",
           web.url?.host == "youtube.com" || web.url?.host?.hasSuffix(".youtube.com") == true, web.url?.host != "music.youtube.com" {
            let js = "(()=>{const a=document.createElement('a');a.href=\(u.debugDescription);a.style.display='none';document.body.appendChild(a);a.click();a.remove();return true})()"
            web.evaluateJavaScript(js) { v, _ in if (v as? Bool) != true { web.load(URLRequest(url: url)) } }
        } else { web.load(URLRequest(url: url)) }
    }
    func pip() {
        PonteWeb.compartilhada.web?.evaluateJavaScript("(()=>{const v=document.querySelector('video');if(!v)return false;try{if(v.webkitSupportsPresentationMode&&v.webkitSupportsPresentationMode('picture-in-picture')){v.webkitSetPresentationMode('picture-in-picture');return true}if(v.requestPictureInPicture){v.requestPictureInPicture();return true}}catch(e){}return false})()") { v, _ in
            if (v as? Bool) != true { minimizado = true } // fallback mini-player nativo
        }
    }
    @ViewBuilder func aba(_ t: String, _ i: String, _ u: String) -> some View {
        Button { ir(u) } label: { VStack(spacing: 1) { Image(systemName: i).font(.system(size: 20)); Text(t).font(.system(size: 10, weight: .medium)) }.frame(maxWidth: .infinity, minHeight: 44) }
    }
    @ViewBuilder func chip(_ t: String, _ u: String) -> some View {
        Button { ir(u) } label: { Text(t).foregroundStyle(.primary).font(.subheadline.weight(.medium)).padding(.horizontal, 14).frame(height: 36).vidroCapsula() }
    }
    var body: some Scene {
        WindowGroup {
            VStack(spacing: 0) {
                if !emVideo && !emShorts {
                    HStack(spacing: 14) {
                        Button { ir("https://m.youtube.com/") } label: { HStack(spacing: 5) { Image(systemName: "play.rectangle.fill").foregroundStyle(.red).font(.title2); Text("YouTube").font(.headline) } }
                        Spacer()
                        Button { ir("https://music.youtube.com/") } label: { Label("Music", systemImage: "music.note").font(.subheadline.bold()) }
                        if logado == false { Menu { Button("Tentar dentro do app") { ir("https://accounts.google.com/ServiceLogin?service=youtube&continue=https%3A%2F%2Fm.youtube.com%2F") }; Button("Abrir no Safari") { if let u = URL(string: "https://m.youtube.com/") { UIApplication.shared.open(u) } }; Button("Por que pode falhar?") { avisoLogin = true } } label: { Text("Entrar").font(.subheadline.bold()).padding(.horizontal, 12).frame(height: 32).overlay(Capsule().stroke(.secondary)) } }
                        Button { mostrandoBusca = true } label: { Image(systemName: "magnifyingglass") }
                        Button { ir("https://m.youtube.com/feed/notifications") } label: { Image(systemName: "bell") }
                    }.foregroundStyle(.primary).padding(.horizontal, 16).padding(.vertical, 8)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            chip("Início", "https://m.youtube.com/")
                            chip("Inscrições", "https://m.youtube.com/feed/subscriptions")
                            chip("Música", "https://music.youtube.com/")
                            chip("Ao vivo", "https://m.youtube.com/results?search_query=ao+vivo&sp=EgJAAQ%253D%253D")
                            chip("Podcasts", "https://m.youtube.com/podcasts")
                            chip("Mais", "https://m.youtube.com/feed/trending")
                        }.padding(.horizontal, 12)
                    }.frame(height: 44)
                }
                ZStack {
                    TelaYouTube().frame(height: minimizado ? 240 : nil)
                    if primeiraCarga {
                        VStack(alignment: .leading, spacing: 14) {
                            RoundedRectangle(cornerRadius: 0).fill(.gray.opacity(0.25)).frame(height: 220)
                            ForEach(0..<3, id: \.self) { _ in VStack(alignment: .leading, spacing: 8) { RoundedRectangle(cornerRadius: 6).fill(.gray.opacity(0.25)).frame(height: 18); RoundedRectangle(cornerRadius: 6).fill(.gray.opacity(0.18)).frame(width: 180, height: 14) }.padding(.horizontal, 16) }
                            Spacer()
                        }.background(Color(.systemBackground)).allowsHitTesting(false)
                    }
                    if downloads.progresso != nil {
                        ProgressView("Baixando…", value: downloads.progresso ?? 0).padding()
                            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
                    }
                }
                if minimizado {
                    HStack(spacing: 16) {
                        Button { PonteWeb.compartilhada.web?.evaluateJavaScript("(()=>{const v=document.querySelector('video');if(v){v.paused?v.play():v.pause()}})()") } label: { Image(systemName: "playpause.fill") }
                        Text("Mini-player").font(.caption.bold()); Spacer()
                        Button("Expandir") { minimizado = false }
                    }.padding(.horizontal, 16).frame(height: 44)
                }
                if emVideo || emShorts {
                    HStack(spacing: 12) {
                        if emVideo { Button { pip() } label: { Label("Minimizar (PiP)", systemImage: "pip.enter").font(.caption.bold()) } }
                        Spacer()
                        Button { if let web = PonteWeb.compartilhada.web { downloads.pedirOpcoes(da: web) } } label: { Label("Download", systemImage: "arrow.down.circle.fill").font(.caption.bold()) }
                    }.padding(.horizontal, 16).frame(height: 40)
                }
                HStack {
                    aba("Início", "house.fill", "https://m.youtube.com/")
                    aba("Shorts", "bolt.fill", "https://m.youtube.com/shorts")
                    aba("Music", "music.note", "https://music.youtube.com/")
                    aba("Você", "person.crop.circle", "https://m.youtube.com/feed/you")
                }.padding(5).frame(height: jaci_vidro(1))
                .vidroCapsula(escuro: emShorts)
                .foregroundStyle(emShorts ? .white : .primary)
                .overlay(Capsule().stroke(.white.opacity(jaci_vidro(3)))).shadow(radius: jaci_vidro(4), y: jaci_vidro(5))
                .padding(.horizontal, 24).padding(.vertical, 8)
            }
            .background(emShorts ? Color.black : Color(.systemBackground))
            .onReceive(relogio) { _ in
                let web = PonteWeb.compartilhada.web
                urlAtual = web?.url?.absoluteString ?? ""
                if !urlAtual.isEmpty { ultimasRotas[caminho] = urlAtual }
                web?.configuration.websiteDataStore.httpCookieStore.getAllCookies { cookies in
                    let tem = cookies.contains { ($0.domain.hasSuffix("youtube.com") || $0.domain.hasSuffix("google.com")) && ["SAPISID", "__Secure-3PAPISID", "SID"].contains($0.name) }
                    if tem { logado = true }
                }
                if (web?.estimatedProgress ?? 0) > 0.85 || Date().timeIntervalSince(inicioCarga) > 6 { primeiraCarga = false }
                web?.evaluateJavaScript("(()=>{try{var v=window.ytcfg&&(ytcfg.get?ytcfg.get('LOGGED_IN'):(ytcfg.data_&&ytcfg.data_.LOGGED_IN));return typeof v==='boolean'?v:null}catch(e){return null}})()") { v, _ in if let b = v as? Bool { logado = b } }
            }
            .alert("Login Google", isPresented: $avisoLogin) { Button("OK", role: .cancel) {} } message: { Text("Google pode bloquear login em WKWebView (disallowed_useragent). ASWebAuthenticationSession não compartilha cookies com o app, então não fingimos essa rota. Tente dentro do app; se bloquear, use sem login ou Safari.") }
            .alert("Buscar", isPresented: $mostrandoBusca) { TextField("Pesquisar no YouTube", text: $termoBusca); Button("Buscar") { let q = termoBusca.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""; ir("https://m.youtube.com/results?search_query=" + q) }; Button("Cancelar", role: .cancel) {} }
            .sheet(isPresented: $downloads.mostrandoFolha) { FolhaQualidade(gerenciador: downloads, titulo: downloads.tituloAtual) }
            .sheet(item: $downloads.arquivoPronto) { arquivo in
                ShareLink(item: arquivo) { Label("Salvar / compartilhar", systemImage: "square.and.arrow.up").padding() }.presentationDetents([.medium])
            }
            .alert("Download", isPresented: .constant(downloads.aviso != nil)) {
                Button("OK") { downloads.aviso = nil }
            } message: { Text(downloads.aviso ?? "") }
        }
    }
}
extension URL: @retroactive Identifiable { public var id: String { absoluteString } }

extension View {
    /// Liquid Glass real do sistema no iOS 26/27; material antes disso.
    /// Tokens (raio/transparência/borda/sombra) vêm do núcleo Rust.
    @ViewBuilder func vidroCapsula(escuro: Bool = false) -> some View {
        if escuro { background(Color.black, in: Capsule()) }
        else if #available(iOS 26.0, *) { glassEffect(.regular, in: Capsule()) }
        else { background(.ultraThinMaterial, in: Capsule()) }
    }
}
