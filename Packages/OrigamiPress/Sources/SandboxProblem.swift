import Foundation
import OrigamiCore
import OrigamiDomain
import OrigamiEngine

/// Ce qui empêche un bac à sable de démarrer, sous une forme exploitable par un script ou une IA :
/// une catégorie stable (`kind`), un message, des détails (noms, jamais de valeur secrète) et les
/// commandes qui règlent le problème (`fix`).
public struct SandboxProblem: Error, LocalizedError, Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        /// Secrets référencés absents du trousseau.
        case missingSecrets
        /// Le trousseau refuse les secrets du projet à ce programme.
        case accessDenied
        /// Référence Git introuvable (branche non poussée, tag absent…).
        case refNotFound
        /// Dossier de `--service` refusé.
        case invalidFolder
        /// Service inconnu ou non construit (`--service`, `--only`, `exec`, `http`).
        case invalidService
        /// Option ou paramètre invalide.
        case invalidOption
        /// Configuration illisible (port en conflit, `spec.build` invalide…).
        case invalidConfiguration
        /// Construction d'une image en échec.
        case buildFailed
        /// Un service s'est arrêté en erreur au démarrage.
        case startFailed
        /// Les services ne tournent pas tous au bout du délai.
        case timeout
        /// Bac à sable introuvable.
        case sandboxNotFound
        /// Moteur absent ou en erreur.
        case engine
    }

    public let kind: Kind
    public let message: String
    public var details: [String]
    public var fix: [String]

    public init(_ kind: Kind, _ message: String, details: [String] = [], fix: [String] = []) {
        self.kind = kind
        self.message = message
        self.details = details
        self.fix = fix
    }

    /// Le même problème, valeurs secrètes retirées du message et des détails.
    public func scrubbed(_ values: Set<String>) -> SandboxProblem {
        SandboxProblem(kind, Trial.scrub(message, values: values), details: details.map { Trial.scrub($0, values: values) }, fix: fix)
    }

    public var errorDescription: String? {
        fix.isEmpty ? message : message + " Pour corriger : " + fix.joined(separator: " ; ")
    }

    /// Classe une erreur de création en problème, avec les commandes à proposer.
    /// - Parameters:
    ///   - project: nom du projet (pour `-p`) ;
    ///   - ref: référence demandée pour le bac à sable ;
    ///   - pattern: configuration, pour retrouver les services construits depuis une référence.
    public static func classify(_ error: Error, project: String, ref: String, pattern: CreasePattern? = nil) -> SandboxProblem {
        let target = "origami sandbox up \(ref) -p \(project)"
        switch error {
        case let problem as SandboxProblem:
            return problem
        case let missing as MissingSecrets:
            return SandboxProblem(
                .missingSecrets, "Secrets à renseigner avant de démarrer : \(missing.names.joined(separator: ", ")).",
                details: missing.names,
                fix: missing.names.map { "origami secret set \($0) -p \(project)" } + [
                    "origami secret import <fichier .env> -p \(project)",
                    "\(target) --dev-secrets (valeurs jetables, propres au bac à sable)",
                    "\(target) --secrets-from <fichier .env> (valeurs d'une stack existante, pour ce bac à sable seulement)",
                ])
        case let denied as SecretAccessDenied:
            return SandboxProblem(
                .accessDenied, denied.localizedDescription, details: [denied.project],
                fix: ["la commande origami de l'app : menu Origami › Installer la commande origami…, puis relancer",
                      "/Applications/Origami.app/Contents/Helpers/origami sandbox up \(ref) -p \(project)",
                      "\(target) --dev-secrets (secrets générés, le trousseau refusé est ignoré)"])
        case let override as SourceOverrideError:
            let kind: Kind = switch override.kind {
            case .invalidFolder: .invalidFolder
            case .refNotFound: .refNotFound
            case .invalidService: .invalidService
            }
            return SandboxProblem(kind, override.message, fix: override.fix)
        case let failure as BuildFailure:
            return SandboxProblem(.buildFailed, failure.localizedDescription, details: [failure.service],
                                  fix: ["origami build \(ref) -p \(project) (constructions seules, journal complet)"])
        case OrigamiError.notFound(let what) where what.hasPrefix("référence "):
            // « référence feature/x dans api » : branche absente du dépôt distant et du dépôt local.
            let body = what.dropFirst("référence ".count)
            let parts = body.components(separatedBy: " dans ")
            let missingRef = parts.first ?? String(body)
            let repository = parts.count > 1 ? String(parts[1].split(separator: " ").first ?? "") : "?"
            let services = (pattern?.facets ?? []).filter { facet in
                guard facet.kind == .container, let recipe = (try? BuildRecipe(spec: facet.spec)) ?? nil else { return false }
                return recipe.ref == missingRef
            }.map(\.name).sorted()
            let service = services.first ?? "<service>"
            return SandboxProblem(
                .refNotFound, "Référence \(missingRef) introuvable dans le dépôt \(repository), ni en local ni sur origin.",
                details: [missingRef] + services,
                fix: ["git push -u origin \(missingRef) (dans le dépôt \(repository))",
                      "\(target) --service \(service)=<ref locale non poussée>",
                      "\(target) --service \(service)=<dossier du worktree>"])
        case OrigamiError.invalidManifest(let detail):
            return SandboxProblem(.invalidConfiguration, "Configuration invalide : \(detail)")
        case let error as BuildContextError:
            return SandboxProblem(.invalidConfiguration, error.localizedDescription)
        case let error as EngineError:
            return SandboxProblem(.engine, error.localizedDescription,
                                  fix: ["origami engine status", "lancer l'application Origami ou origami-engine run"])
        default:
            return SandboxProblem(.startFailed, error.localizedDescription)
        }
    }
}

/// Construction d'une image en échec, avec le service concerné.
public struct BuildFailure: Error, LocalizedError, Equatable, Sendable {
    public let service: String
    public let message: String

    public init(service: String, message: String) {
        self.service = service
        self.message = message
    }

    public var errorDescription: String? { "Construction de l'image de \(service) en échec : \(message)" }
}
