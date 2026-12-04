import Foundation
import OrigamiCore

/// Le moule du papetier : la forme dans laquelle on coule la pâte. Pour une application sans
/// Dockerfile, `Mould` écrit un Dockerfile à partir de sa fibre (image de base, installation des
/// dépendances, commande de développement). Ce texte est rangé dans la configuration du projet
/// (`spec.build.dockerfileInline`) et ajouté au contexte au moment de construire : le dossier
/// importé n'est jamais modifié.
enum Mould {
    /// Nom sous lequel le Dockerfile généré est envoyé avec le contexte.
    static let dockerfileName = "Dockerfile.origami"

    static func dockerfile(for fiber: Fiber) -> String {
        var lines = [
            "# Dockerfile généré par Origami pour \(fiber.folder) (\(fiber.framework.map { "\($0), " } ?? "")\(fiber.language.rawValue)).",
            "# Le dépôt n'en contient pas : ce texte vit dans la configuration du projet, pas dans le dépôt.",
            "FROM \(fiber.image)",
        ]
        let packages = Array(NSOrderedSet(array: fiber.systemPackages)) as? [String] ?? fiber.systemPackages
        if !packages.isEmpty {
            lines.append("RUN apt-get update && apt-get install -y --no-install-recommends \(packages.joined(separator: " ")) && rm -rf /var/lib/apt/lists/*")
        }
        lines += fiber.prelude
        lines.append("WORKDIR /app")
        if let install = fiber.install, let reinstall = fiber.reinstall {
            // Dossiers et fichier ajoutés par Origami à la construction (`Pulp`, module OrigamiEngine).
            lines += [
                "# Dépendances de la branche de référence (main) : une couche commune à toutes les branches.",
                "COPY .origami/pulp/base/ ./",
                "RUN \(install)",
                "# Dépendances de cette branche : seuls les paquets qui diffèrent de la référence.",
                "COPY .origami/pulp/branch/ ./",
                "RUN while IFS= read -r f; do rm -f -- \"$f\"; done < .origami-pulp-stale && rm -f .origami-pulp-stale && \(reinstall)",
            ]
        }
        lines.append("COPY . .")
        lines += fiber.setup.map { "RUN \($0)" }
        let relative = fiber.relativeFolder
        if relative != "." { lines.append("WORKDIR /app/\(relative)") }
        if !fiber.env.isEmpty {
            lines.append("ENV " + fiber.env.sorted { $0.key < $1.key }.map { "\($0.key)=\(quoted($0.value))" }.joined(separator: " "))
        }
        if let port = fiber.port { lines.append("EXPOSE \(port)") }
        if !fiber.command.isEmpty { lines.append("CMD " + jsonArray(fiber.command)) }
        return lines.joined(separator: "\n") + "\n"
    }

    static func quoted(_ value: String) -> String {
        value.contains(where: { $0.isWhitespace || $0 == "\"" }) ? "\"" + value.replacingOccurrences(of: "\"", with: "\\\"") + "\"" : value
    }

    static func jsonArray(_ words: [String]) -> String {
        "[" + words.map { "\"" + $0.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\"" }
            .joined(separator: ", ") + "]"
    }

    /// Service construit avec un Dockerfile généré : recette, port, variables d'exemple et
    /// services attendus par les dépendances.
    static func blank(for fiber: Fiber, stock: PaperStock, ledger: SecretLedger, report: inout PrecreaseReport) throws -> Blank {
        var fiber = fiber
        var blank = Blank(name: fiber.name, repository: stock.name, source: fiber.manifest,
                          scope: "\(stock.name):\(fiber.folder)#\(fiber.name)", folder: fiber.folder)
        blank.rewritesLocalhost = true
        let values = try ExampleEnvironment.apply(stock: stock, folder: fiber.folder, into: &blank, ledger: ledger,
                                                  preferred: Set(fiber.kits.keys), report: &report)
        // Une variable PORT de l'exemple l'emporte sur le port par défaut du framework.
        if fiber.defaultPort, let port = values?["PORT"].flatMap(Int.init), (1...65535).contains(port), port != fiber.port {
            fiber.port = port
            fiber.env["PORT"] = String(port)
            fiber.evidence.append("port \(port) lu dans \(blank.exampleFile ?? ".env.example")")
        }
        blank.fiber = fiber
        blank.build = Blank.Build(context: fiber.context, dockerfile: dockerfileName, inline: dockerfile(for: fiber))
        if let port = fiber.port { blank.ports = ["\(port):\(port)/tcp"] }
        ExampleEnvironment.linkDependencies(fiber, into: &blank, report: &report)
        let stack = [fiber.framework, fiber.language.rawValue, fiber.packageManager].compactMap { $0 }.joined(separator: ", ")
        report.inferred.append("\(stock.name)/\(fiber.folder) : \(stack) reconnu, Dockerfile généré (\(fiber.image))")
        for note in fiber.notes { report.warnings.append("\(stock.name)/\(note)") }
        return blank
    }
}
