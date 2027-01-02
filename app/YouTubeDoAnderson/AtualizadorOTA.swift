import Foundation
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
///
/// P0 02/01/2027: reparo julgado pelo pacoteCompleto da pasta da
/// versão (legado completo não mascara pasta quebrada), instalação
/// em pasta tmp + rename + poda das versões velhas, status legível
/// no diagnóstico e circuit-breaker: abertura/script falhando sem
/// confirmação de saúde bloqueia a versão e a próxima abertura
/// volta pra anterior/embutida (script já injetado nesta sessão
/// não sai; o rollback vale na abertura seguinte).
enum AtualizadorOTA {
    /// Versão dos scripts embutidos (fonte única no núcleo Rust).
    static let versaoEmbutida = Int(jaci_versao_embutida())
    static let permitidos: Set<String> = ["script-layout.js", "script-player.js", "filtros.txt"]
    /// Limites do breaker vêm dos tokens Rust (decisão também).
    private static var limiteAberturasSemSaude: Int {
        Int(jaci_token(TOKEN_OTA_BREAKER_ABERTURAS))
    }
    private static var limiteFalhas: Int { Int(jaci_token(TOKEN_OTA_BREAKER_FALHAS)) }

    static var pasta: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ota", isDirectory: true)
    }

    private static func lerInteiro(_ nome: String) -> Int {
        Int((try? String(contentsOf: pasta.appendingPathComponent(nome), encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? "0") ?? 0
    }

    @discardableResult
    private static func escrever(_ texto: String, em nome: String) -> Bool {
        try? FileManager.default.createDirectory(
            at: pasta, withIntermediateDirectories: true)
        return (try? texto.write(
            to: pasta.appendingPathComponent(nome),
            atomically: true, encoding: .utf8)) != nil
    }

    static func versaoInstalada() -> Int { lerInteiro("versao.txt") }
    private static func versaoAnterior() -> Int { lerInteiro("anterior.txt") }
    /// Conjunto de versões bloqueadas pelo circuit-breaker (arquivo
    /// guarda lista separada por vírgula; formato antigo de um só
    /// número continua lendo).
    static func versoesBloqueadas() -> Set<Int> {
        let texto = (try? String(
            contentsOf: pasta.appendingPathComponent("bloqueada.txt"),
            encoding: .utf8)) ?? ""
        return Set(texto.split(separator: ",").compactMap {
            Int($0.trimmingCharacters(in: .whitespacesAndNewlines))
        }.filter { $0 > 0 })
    }
    /// Maior versão bloqueada (0 = nenhuma), pro diagnóstico.
    static func versaoBloqueada() -> Int { versoesBloqueadas().max() ?? 0 }
    static func estaBloqueada(_ versao: Int) -> Bool {
        versoesBloqueadas().contains(versao)
    }

    /// Último evento do OTA pro diagnóstico (sem URL/token).
    static func statusDiag() -> String {
        let texto = (try? String(
            contentsOf: pasta.appendingPathComponent("status.txt"), encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return texto.isEmpty ? "sem evento ainda" : String(texto.prefix(200))
    }

    private static func definirStatus(_ texto: String) { escrever(texto, em: "status.txt") }

    /// Tamanho mínimo sã por arquivo (filtros legítimo pode ser
    /// pequeno; script não) — limiar por arquivo, não 200 genérico.
    private static func minimo(_ nome: String) -> Int {
        nome == "filtros.txt" ? Int(jaci_token(TOKEN_OTA_MINIMO_FILTROS))
            : Int(jaci_token(TOKEN_OTA_MINIMO_SCRIPT))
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

    /// Tudo-ou-nada por pasta: só devolve pacote com os 3 arquivos
    /// íntegros na MESMA pasta; nunca mistura versões/legado.
    private static func pacoteCompleto(_ dir: URL, versao: Int) -> Pacote? {
        guard let layout = ler(dir.appendingPathComponent("script-layout.js"),
                               nome: "script-layout.js"),
              let player = ler(dir.appendingPathComponent("script-player.js"),
                               nome: "script-player.js"),
              let filtros = ler(dir.appendingPathComponent("filtros.txt"),
                                nome: "filtros.txt")
        else { return nil }
        // Hash revalidado a cada abertura quando há manifesto
        // guardado junto do pacote (instalação nova grava
        // manifest.json/.sig na pasta vN): assinatura confere no
        // Rust e cada arquivo bate com o SHA-256 do manifesto.
        // Pacote legado sem manifesto segue como antes.
        let urlManifesto = dir.appendingPathComponent("manifest.json")
        if FileManager.default.fileExists(atPath: urlManifesto.path) {
            guard let manifesto = try? String(contentsOf: urlManifesto, encoding: .utf8),
                  let assinatura = try? String(
                      contentsOf: dir.appendingPathComponent("manifest.sig"),
                      encoding: .utf8),
                  jaci_ota_valido(manifesto, assinatura) == 1,
                  let dados = manifesto.data(using: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: dados)
                      as? [String: Any],
                  (json["versao"] as? NSNumber)?.intValue == versao,
                  let arquivos = json["arquivos"] as? [[String: String]],
                  arquivos.count == permitidos.count,
                  Set(arquivos.compactMap { $0["nome"] }) == permitidos
            else { return nil }
            let conteudos = ["script-layout.js": layout,
                             "script-player.js": player,
                             "filtros.txt": filtros]
            for arquivo in arquivos {
                guard let nome = arquivo["nome"],
                      let esperado = arquivo["sha256"],
                      let conteudo = conteudos[nome],
                      textoDoNucleo({ jaci_hash_hex(conteudo, $0) }) == esperado
                else { return nil }
            }
        }
        return Pacote(layout: layout, player: player, filtros: filtros, versao: versao)
    }

    private static func pacoteEmbutido() -> Pacote {
        Pacote(layout: nil, player: nil, filtros: nil, versao: versaoEmbutida)
    }

    /// Pacote em uso nesta sessão (cache da abertura): snapshot e
    /// diagnóstico mostram o que está rodando, não o que acabou de
    /// baixar pra próxima abertura.
    private static var pacoteCache: Pacote?

    static func snapshot() -> Pacote {
        if let pacoteCache { return pacoteCache }
        return snapshotDoDisco()
    }

    private static func snapshotDoDisco() -> Pacote {
        let versao = versaoInstalada()
        let anteriorVersao = versaoAnterior()
        // Completude/hash é IO da casca; a escolha é regra Rust.
        let instalada = versao >= versaoEmbutida
            ? pacoteCompleto(
                pasta.appendingPathComponent("v\(versao)", isDirectory: true),
                versao: versao) : nil
        let anterior = anteriorVersao >= versaoEmbutida
            ? pacoteCompleto(
                pasta.appendingPathComponent("v\(anteriorVersao)", isDirectory: true),
                versao: anteriorVersao) : nil
        let legado = versao >= versaoEmbutida
            ? pacoteCompleto(pasta, versao: versao) : nil
        switch jaci_ota_escolher_pacote(
            Int32(versao), Int32(anteriorVersao), Int32(versaoEmbutida),
            estaBloqueada(versao) ? 1 : 0, instalada != nil ? 1 : 0,
            estaBloqueada(anteriorVersao) ? 1 : 0, anterior != nil ? 1 : 0,
            legado != nil ? 1 : 0) {
        case 1: return instalada ?? pacoteEmbutido()
        case 2: return anterior ?? pacoteEmbutido()
        case 3: return legado ?? pacoteEmbutido()
        default: return pacoteEmbutido()
        }
    }

    // MARK: - Circuit-breaker de abertura/script

    private static var aberturaRegistrada = false
    private static var versaoEmUso: Int?
    private static var emUsoVeioDoOTA = false
    private static var confirmadoNestaAbertura = false

    /// Pacote desta abertura, contando a tentativa: se as últimas
    /// aberturas com OTA nunca confirmaram saúde (crash, script
    /// quebrado, página que não termina), bloqueia a versão e já
    /// devolve anterior/embutido nesta abertura.
    static func pacoteParaAbertura() -> Pacote {
        // Cache da sessão inteira: toda webview nasce com o MESMO
        // pacote, mesmo se um OTA novo baixar no meio.
        if let pacoteCache { return pacoteCache }
        if aberturaRegistrada { return snapshot() }
        aberturaRegistrada = true
        podar(manter: [versaoInstalada(), versaoAnterior()])
        var pacote = snapshotDoDisco()
        versaoEmUso = pacote.versao
        emUsoVeioDoOTA = pacote.layout != nil
        guard emUsoVeioDoOTA else { pacoteCache = pacote; return pacote }
        let tentativas = (lerInteiro("tentativas-versao.txt") == pacote.versao
            ? lerInteiro("tentativas.txt") : 0) + 1
        escrever(String(pacote.versao), em: "tentativas-versao.txt")
        escrever(String(tentativas), em: "tentativas.txt")
        // Bloqueia DEPOIS de 3 aberturas sem saúde: a 3ª ainda usa.
        if jaci_ota_breaker_bloqueia(Int32(tentativas), 0) == 1 {
            bloquear(pacote.versao,
                     motivo: "\(tentativas) aberturas sem confirmação de saúde")
            pacote = snapshotDoDisco()
            versaoEmUso = pacote.versao
            emUsoVeioDoOTA = pacote.layout != nil
        }
        pacoteCache = pacote
        return pacote
    }

    /// Página terminou e o script respondeu: zera os contadores.
    static func confirmarSaudavel() {
        guard emUsoVeioDoOTA, !confirmadoNestaAbertura else { return }
        confirmadoNestaAbertura = true
        escrever("0", em: "tentativas.txt")
        escrever("0", em: "falhas.txt")
        // Não apaga status de atualização/verificação desta abertura.
        let atual = statusDiag()
        if atual.hasPrefix("rollback") || atual.hasPrefix("falha") {
            definirStatus("ok: v\(versaoEmUso ?? versaoEmbutida) em uso, saúde confirmada")
        }
    }

    /// Script ausente/quebrado ou processo web morreu com OTA em
    /// uso e sem saúde confirmada. Duas falhas seguidas bloqueiam
    /// a versão; a próxima abertura volta pra anterior/embutida.
    static func registrarFalha(_ motivo: String) {
        guard emUsoVeioDoOTA, !confirmadoNestaAbertura,
              let versao = versaoEmUso, !estaBloqueada(versao) else { return }
        let falhas = (lerInteiro("falhas-versao.txt") == versao
            ? lerInteiro("falhas.txt") : 0) + 1
        escrever(String(versao), em: "falhas-versao.txt")
        escrever(String(falhas), em: "falhas.txt")
        if jaci_ota_breaker_bloqueia(0, Int32(falhas)) == 1 {
            bloquear(versao, motivo: motivo)
        } else {
            definirStatus("falha \(falhas)/\(limiteFalhas) na v\(versao): \(motivo)")
        }
    }

    private static func bloquear(_ versao: Int, motivo: String) {
        var bloqueadas = versoesBloqueadas()
        bloqueadas.insert(versao)
        escrever(bloqueadas.sorted().map(String.init).joined(separator: ","),
                 em: "bloqueada.txt")
        escrever("0", em: "tentativas.txt")
        escrever("0", em: "falhas.txt")
        definirStatus(
            "rollback: v\(versao) bloqueada (\(motivo)); "
            + "próxima abertura usa anterior/embutida v\(versaoEmbutida)")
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

    /// Instalado mas a pasta da versão está incompleta/corrompida:
    /// a mesma versão pode (e deve) ser rebaixada — reparo (B37).
    /// Julgado pelo pacoteCompleto da pasta vN: legado completo ou
    /// anterior íntegra NÃO mascaram a pasta quebrada. Versão
    /// bloqueada pelo circuit-breaker não se repara (espera nova).
    static var precisaReparo: Bool {
        let versao = versaoInstalada()
        guard versao >= versaoEmbutida, !estaBloqueada(versao) else { return false }
        return pacoteCompleto(
            pasta.appendingPathComponent("v\(versao)", isDirectory: true),
            versao: versao) == nil
    }

    /// Remove tmp/lixo de instalações interrompidas e pastas de
    /// versões que não são a atual nem a anterior.
    private static func podar(manter: [Int]) {
        let fm = FileManager.default
        guard let itens = try? fm.contentsOfDirectory(
            at: pasta, includingPropertiesForKeys: nil) else { return }
        for item in itens {
            let nome = item.lastPathComponent
            if nome.hasPrefix("tmp-") || nome.hasPrefix("lixo-") {
                try? fm.removeItem(at: item)
            } else if nome.hasPrefix("v"), let numero = Int(nome.dropFirst()),
                      !manter.contains(numero) {
                try? fm.removeItem(at: item)
            }
        }
    }

    private static func baixar(_ url: URL) async -> Data? {
        var pedido = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        pedido.timeoutInterval = jaci_token(TOKEN_TIMEOUT_OTA_BAIXAR_S)
        guard let (dados, resposta) = try? await URLSession.shared.data(for: pedido),
              let http = resposta as? HTTPURLResponse, http.statusCode == 200,
              // Redirect final tem que ficar no mesmo host https e
              // não pode ser página HTML de erro/captive portal.
              http.url?.scheme == "https", http.url?.host == url.host,
              http.mimeType != "text/html",
              dados.count <= Int(jaci_token(TOKEN_OTA_TETO_BYTES)) else { return nil }
        return dados
    }

    private static var verificando = false
    private static let travaVerificar = NSLock()

    static func verificar() {
        // Trava: uma verificação por vez, chamada repetida ignora.
        travaVerificar.lock()
        if verificando { travaVerificar.unlock(); return }
        verificando = true
        travaVerificar.unlock()
        Task.detached(priority: .background) {
            defer {
                travaVerificar.lock()
                verificando = false
                travaVerificar.unlock()
            }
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
            else {
                definirStatus("verificação falhou: manifesto/assinatura inválidos ou rede")
                return
            }

            // Manifesto completo e sem duplicar (B39): exatamente os 3.
            let nomes = arquivos.compactMap { $0["nome"] }
            guard arquivos.count == permitidos.count, Set(nomes) == permitidos else {
                definirStatus("verificação falhou: manifesto incompleto/duplicado")
                return
            }

            // Sem downgrade; mesma versão só pra reparar (B37);
            // versão bloqueada pelo circuit-breaker não volta.
            // Versão do manifesto: inteiro de verdade (não 17.5,
            // não true) dentro de faixa sã.
            guard let numeroVersao = json["versao"] as? NSNumber,
                  !["c", "d", "f"].contains(String(cString: numeroVersao.objCType)),
                  (1...Int(jaci_token(TOKEN_OTA_VERSAO_MAXIMA))).contains(numeroVersao.intValue)
            else {
                definirStatus("verificação falhou: versão do manifesto inválida")
                return
            }
            let versaoNova = numeroVersao.intValue
            let versaoAtual = versaoInstalada()
            if estaBloqueada(versaoNova), versaoNova >= versaoEmbutida {
                definirStatus(
                    "v\(versaoNova) bloqueada pelo circuit-breaker; aguardando versão nova")
                return
            }
            // Instalar/reparar/recusar é decisão do núcleo Rust.
            guard jaci_ota_decisao(
                Int32(versaoNova), Int32(versaoAtual), Int32(versaoEmbutida),
                estaBloqueada(versaoNova) ? 1 : 0,
                precisaReparo ? 1 : 0) != 0
            else { return }

            // Baixa e confere TUDO antes de trocar qualquer arquivo.
            var prontos: [(String, Data)] = []
            for arquivo in arquivos {
                guard let nome = arquivo["nome"], permitidos.contains(nome),
                      let esperado = arquivo["sha256"],
                      let url = URL(string: base + nome),
                      let dados = await baixar(url)
                else {
                    definirStatus("atualização v\(versaoNova) abortada: download falhou")
                    return
                }
                guard dados.count > minimo(nome), dados.count <= Int(jaci_token(TOKEN_OTA_TETO_BYTES)) else {
                    definirStatus("atualização v\(versaoNova) abortada: tamanho inválido")
                    return
                }
                let hash = textoDoNucleo {
                    jaci_hash_hex(String(data: dados, encoding: .utf8) ?? "", $0)
                }
                guard hash == esperado else {
                    definirStatus("atualização v\(versaoNova) abortada: hash diverge")
                    return // adulterado: aborta tudo
                }
                prontos.append((nome, dados))
            }

            // Instalação tmp + rename (B40 reforçado): escreve e
            // confere o pacoteCompleto numa pasta temporária, só
            // então renomeia pra vN e vira o ponteiro por último.
            // Crash no meio = tmp órfão (podado depois), versão
            // antiga intacta.
            let fm = FileManager.default
            let destino = pasta.appendingPathComponent("v\(versaoNova)", isDirectory: true)
            let temporaria = pasta.appendingPathComponent(
                "tmp-v\(versaoNova)-\(UUID().uuidString)", isDirectory: true)
            do {
                try fm.createDirectory(at: temporaria, withIntermediateDirectories: true)
                for (nome, dados) in prontos {
                    try dados.write(
                        to: temporaria.appendingPathComponent(nome), options: .atomic)
                }
                // Manifesto+assinatura guardados com o pacote pra
                // revalidar hash/assinatura a cada abertura.
                try dadosManifesto.write(
                    to: temporaria.appendingPathComponent("manifest.json"),
                    options: .atomic)
                try dadosAssinatura.write(
                    to: temporaria.appendingPathComponent("manifest.sig"),
                    options: .atomic)
                guard pacoteCompleto(temporaria, versao: versaoNova) != nil else {
                    throw NSError(domain: "ota", code: 1, userInfo: [
                        NSLocalizedDescriptionKey: "pacote temporário incompleto"])
                }
                var lixo: URL?
                if fm.fileExists(atPath: destino.path) {
                    // Reparo da mesma versão: afasta a pasta quebrada
                    // e só apaga depois do rename dar certo.
                    let afastada = pasta.appendingPathComponent(
                        "lixo-v\(versaoNova)-\(UUID().uuidString)", isDirectory: true)
                    try fm.moveItem(at: destino, to: afastada)
                    lixo = afastada
                }
                do {
                    try fm.moveItem(at: temporaria, to: destino)
                } catch {
                    if let lixo { try? fm.moveItem(at: lixo, to: destino) }
                    throw error
                }
                if let lixo { try? fm.removeItem(at: lixo) }
                if versaoAtual >= versaoEmbutida, versaoNova != versaoAtual,
                   !estaBloqueada(versaoAtual) {
                    // Escrita do anterior checada: sem ela o
                    // rollback ficaria sem destino; aborta antes
                    // de virar o ponteiro.
                    guard escrever(String(versaoAtual), em: "anterior.txt") else {
                        throw NSError(domain: "ota", code: 3, userInfo: [
                            NSLocalizedDescriptionKey:
                                "versão anterior não gravou"])
                    }
                }
                guard escrever(String(versaoNova), em: "versao.txt") else {
                    throw NSError(domain: "ota", code: 2, userInfo: [
                        NSLocalizedDescriptionKey: "ponteiro de versão não gravou"])
                }
                // Versão nova começa com contadores limpos; a
                // bloqueada antiga continua bloqueada.
                escrever("0", em: "tentativas.txt")
                escrever("0", em: "falhas.txt")
                podar(manter: [versaoNova, versaoAnterior()])
                definirStatus(
                    "atualizado para v\(versaoNova); vale na próxima abertura")
            } catch {
                try? fm.removeItem(at: temporaria)
                definirStatus(
                    "falha ao instalar v\(versaoNova): \(error.localizedDescription)")
                return // ponteiro não virou: segue a versão anterior/embutida
            }
        }
    }
}
