import Foundation
import CryptoKit
#if canImport(UIKit)
import UIKit
#endif

/// Atualização sem recompilar/reinstalar: ao abrir, baixa o pacote
/// OTA do repositório do Anderson (scripts + filtros), verifica a
/// assinatura Ed25519 no núcleo Rust e o hash de cada arquivo, e só
/// então troca. Vale na próxima abertura. Sem assinatura válida,
/// nada muda — continua o pacote embutido.
///
/// Auditoria 02/01/2027: versão instalada corrompida se repara
/// (B37), `.anterior` tem versão e piso do embutido (B38), manifesto
/// incompleto/duplicado é recusado (B39), troca atômica por pasta
/// versionada + ponteiro por último (B40), HTTP checado (B44).
enum AtualizadorOTA {
    /// Versão dos scripts embutidos neste binário (= OTA v14).
    static let versaoEmbutida = 14
    static let permitidos: Set<String> = ["script-layout.js", "script-player.js", "filtros.txt"]

    static var pasta: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ota", isDirectory: true)
    }

    private static func lerInteiro(_ nome: String) -> Int {
        Int((try? String(contentsOf: pasta.appendingPathComponent(nome), encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? "0") ?? 0
    }

    static func versaoInstalada() -> Int { lerInteiro("versao.txt") }
    private static func versaoAnterior() -> Int { lerInteiro("anterior.txt") }

    /// Tamanho mínimo sã por arquivo (filtros legítimo pode ser
    /// pequeno; script não) — limiar por arquivo, não 200 genérico.
    private static func minimo(_ nome: String) -> Int {
        nome == "filtros.txt" ? 50 : 1_000
    }

    private static func ler(_ url: URL, nome: String) -> String? {
        guard let texto = try? String(contentsOf: url, encoding: .utf8),
              texto.count > minimo(nome) else { return nil }
        return texto
    }

    /// Snapshot único dos 3 arquivos (B42): a sessão nunca mistura
    /// layout de uma versão com player de outra.
    struct Pacote {
        var layout: String?
        var player: String?
        var filtros: String?
        var versao: Int
    }

    static func snapshot() -> Pacote {
        let versao = versaoInstalada()
        // OTA mais velho que o embutido não rebaixa o app (B38).
        guard versao >= versaoEmbutida else {
            return Pacote(layout: nil, player: nil, filtros: nil, versao: versaoEmbutida)
        }
        let atual = pasta.appendingPathComponent("v\(versao)", isDirectory: true)
        let anteriorVersao = versaoAnterior()
        let anterior = anteriorVersao >= versaoEmbutida
            ? pasta.appendingPathComponent("v\(anteriorVersao)", isDirectory: true) : nil
        // Tudo-ou-nada por pasta: nunca mistura arquivo da versão
        // atual com anterior/legado (snapshot de verdade, B42).
        func pacoteCompleto(_ dir: URL) -> Pacote? {
            guard let layout = ler(dir.appendingPathComponent("script-layout.js"),
                                   nome: "script-layout.js"),
                  let player = ler(dir.appendingPathComponent("script-player.js"),
                                   nome: "script-player.js"),
                  let filtros = ler(dir.appendingPathComponent("filtros.txt"),
                                    nome: "filtros.txt")
            else { return nil }
            return Pacote(layout: layout, player: player, filtros: filtros, versao: versao)
        }
        if let completo = pacoteCompleto(atual) { return completo }
        if let anterior, var completo = pacoteCompleto(anterior) {
            completo.versao = anteriorVersao
            return completo
        }
        // Legado pré-B40 (arquivos soltos), só completo.
        if let completo = pacoteCompleto(pasta) { return completo }
        return Pacote(layout: nil, player: nil, filtros: nil, versao: versaoEmbutida)
    }

    /// Script salvo pelo OTA, se houver (senão a casca usa o embutido).
    static func scriptSalvo(_ nome: String) -> String? {
        let pacote = snapshot()
        switch nome {
        case "script-layout.js": return pacote.layout
        case "script-player.js": return pacote.player
        default: return pacote.filtros
        }
    }

    /// Instalado mas faltando/corrompido em algum arquivo: a mesma
    /// versão pode (e deve) ser rebaixada — reparo (B37).
    static var precisaReparo: Bool {
        let versao = versaoInstalada()
        guard versao >= versaoEmbutida else { return false }
        let atual = pasta.appendingPathComponent("v\(versao)", isDirectory: true)
        return permitidos.contains { nome in
            ler(atual.appendingPathComponent(nome), nome: nome) == nil
                && ler(pasta.appendingPathComponent(nome), nome: nome) == nil
        }
    }

    private static func baixar(_ url: URL) async -> Data? {
        var pedido = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        pedido.timeoutInterval = 20
        guard let (dados, resposta) = try? await URLSession.shared.data(for: pedido),
              (resposta as? HTTPURLResponse)?.statusCode == 200,
              dados.count <= 2_000_000 else { return nil }
        return dados
    }

    static func verificar() {
        Task.detached(priority: .background) {
            #if canImport(UIKit)
            let tarefa = await MainActor.run { () -> UIBackgroundTaskIdentifier in
                var id: UIBackgroundTaskIdentifier = .invalid
                id = UIApplication.shared.beginBackgroundTask(withName: "ota-jaci") {
                    // Expiração: encerra em vez de o sistema matar o app.
                    UIApplication.shared.endBackgroundTask(id)
                }
                return id
            }
            defer {
                Task { @MainActor in UIApplication.shared.endBackgroundTask(tarefa) }
            }
            #endif
            let base = String(cString: jaci_url_ota())
            guard let urlManifesto = URL(string: base + "manifest.json"),
                  let urlAssinatura = URL(string: base + "manifest.sig"),
                  let dadosManifesto = await baixar(urlManifesto),
                  let dadosAssinatura = await baixar(urlAssinatura),
                  let manifesto = String(data: dadosManifesto, encoding: .utf8),
                  let assinatura = String(data: dadosAssinatura, encoding: .utf8),
                  jaci_ota_valido(manifesto, assinatura) == 1,
                  let json = try? JSONSerialization.jsonObject(with: dadosManifesto) as? [String: Any],
                  let arquivos = json["arquivos"] as? [[String: String]]
            else { return }

            // Manifesto completo e sem duplicar (B39): exatamente os 3.
            let nomes = arquivos.compactMap { $0["nome"] }
            guard arquivos.count == permitidos.count, Set(nomes) == permitidos else { return }

            // Sem downgrade; mesma versão só pra reparar (B37).
            let versaoNova = (json["versao"] as? NSNumber)?.intValue ?? 0
            let versaoAtual = versaoInstalada()
            guard versaoNova >= versaoEmbutida,
                  versaoNova > versaoAtual || (versaoNova == versaoAtual && precisaReparo)
            else { return }

            // Baixa e confere TUDO antes de trocar qualquer arquivo.
            var prontos: [(String, Data)] = []
            for arquivo in arquivos {
                guard let nome = arquivo["nome"], permitidos.contains(nome),
                      let esperado = arquivo["sha256"],
                      let url = URL(string: base + nome),
                      let dados = await baixar(url)
                else { return }
                guard dados.count > minimo(nome), dados.count <= 2_000_000 else { return }
                let hash = SHA256.hash(data: dados)
                    .map { String(format: "%02x", $0) }.joined()
                guard hash == esperado else { return } // adulterado: aborta tudo
                prontos.append((nome, dados))
            }

            // Troca atômica (B40): escreve na pasta da versão nova e
            // só no fim vira o ponteiro versao.txt. Crash no meio =
            // versão antiga intacta.
            let destino = pasta.appendingPathComponent("v\(versaoNova)", isDirectory: true)
            do {
                try FileManager.default.createDirectory(
                    at: destino, withIntermediateDirectories: true)
                for (nome, dados) in prontos {
                    try dados.write(to: destino.appendingPathComponent(nome), options: .atomic)
                }
                if versaoAtual >= versaoEmbutida, versaoNova != versaoAtual {
                    try String(versaoAtual).write(
                        to: pasta.appendingPathComponent("anterior.txt"),
                        atomically: true, encoding: .utf8)
                }
                try String(versaoNova).write(
                    to: pasta.appendingPathComponent("versao.txt"),
                    atomically: true, encoding: .utf8)
            } catch {
                return // ponteiro não virou: segue a versão anterior/embutida
            }
        }
    }
}
