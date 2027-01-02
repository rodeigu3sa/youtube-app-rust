import Foundation
import CryptoKit

/// Atualização sem recompilar/reinstalar: ao abrir, baixa o pacote
/// OTA do repositório do Anderson (scripts + filtros), verifica a
/// assinatura Ed25519 no núcleo Rust e o hash de cada arquivo, e só
/// então troca. Vale na próxima abertura. Sem assinatura válida,
/// nada muda — continua o pacote embutido.
enum AtualizadorOTA {
    static var pasta: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ota", isDirectory: true)
    }

    /// Script salvo pelo OTA, se houver (senão a casca usa o embutido).
    static func scriptSalvo(_ nome: String) -> String? {
        let atual = try? String(contentsOf: pasta.appendingPathComponent(nome), encoding: .utf8)
        if let atual, atual.count > 200 { return atual }
        // Rollback real: .anterior lido se atual sumiu/corrompeu.
        return try? String(contentsOf: pasta.appendingPathComponent(nome + ".anterior"), encoding: .utf8)
    }

    static func versaoInstalada() -> Int { Int((try? String(contentsOf: pasta.appendingPathComponent("versao.txt"), encoding: .utf8)) ?? "0") ?? 0 }
    static func verificar() {
        Task.detached(priority: .background) {
            let base = String(cString: jaci_url_ota())
            guard let urlManifesto = URL(string: base + "manifest.json"),
                  let urlAssinatura = URL(string: base + "manifest.sig"),
                  let (dadosManifesto, _) = try? await URLSession.shared.data(for: URLRequest(url:urlManifesto,cachePolicy:.reloadIgnoringLocalCacheData)),
                  let (dadosAssinatura, _) = try? await URLSession.shared.data(for: URLRequest(url:urlAssinatura,cachePolicy:.reloadIgnoringLocalCacheData)),
                  let manifesto = String(data: dadosManifesto, encoding: .utf8),
                  let assinatura = String(data: dadosAssinatura, encoding: .utf8),
                  jaci_ota_valido(manifesto, assinatura) == 1,
                  let json = try? JSONSerialization.jsonObject(with: dadosManifesto) as? [String: Any],
                  let arquivos = json["arquivos"] as? [[String: String]]
            else { return }

            // Só versão maior que a instalada (sem downgrade/replay).
            let versaoNova = (json["versao"] as? NSNumber)?.intValue ?? 0
            let arquivoVersao = pasta.appendingPathComponent("versao.txt")
            let versaoAtual = Int(
                (try? String(contentsOf: arquivoVersao, encoding: .utf8)) ?? "0") ?? 0
            guard versaoNova > versaoAtual else { return }

            // Baixa e confere TUDO antes de trocar qualquer arquivo.
            let permitidos: Set<String> = ["script-layout.js", "script-player.js", "filtros.txt"]
            var prontos: [(String, Data)] = []
            for arquivo in arquivos {
                guard let nome = arquivo["nome"], permitidos.contains(nome),
                      let esperado = arquivo["sha256"],
                      let url = URL(string: base + nome),
                      let (dados, _) = try? await URLSession.shared.data(for: URLRequest(url:url,cachePolicy:.reloadIgnoringLocalCacheData))
                else { return }
                guard !dados.isEmpty, dados.count <= 2_000_000 else { return }
                let hash = SHA256.hash(data: dados)
                    .map { String(format: "%02x", $0) }.joined()
                guard hash == esperado else { return } // adulterado: aborta tudo
                prontos.append((nome, dados))
            }
            try? FileManager.default.createDirectory(
                at: pasta, withIntermediateDirectories: true)
            var escreveuTudo = true
            for (nome, dados) in prontos {
                let destino = pasta.appendingPathComponent(nome)
                if let anterior = try? Data(contentsOf: destino) {
                    try? anterior.write(
                        to: pasta.appendingPathComponent(nome + ".anterior"), options: .atomic)
                }
                if (try? dados.write(to: destino, options: .atomic)) == nil {
                    escreveuTudo = false
                }
            }
            if escreveuTudo {
                try? String(versaoNova).write(
                    to: arquivoVersao, atomically: true, encoding: .utf8)
            }
        }
    }
}
