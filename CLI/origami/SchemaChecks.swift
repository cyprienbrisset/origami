import Foundation
import OrigamiBranching
import OrigamiCore
import OrigamiDomain
import OrigamiEngine
import OrigamiPress

/// Vérification informative `schema` d'une demande de fusion (PRD §23.2, D3) : schémas des bases
/// Postgres des deux branches en marche. Elle ne bloque jamais la fusion.
enum SchemaCheck {
    /// Diff de schéma d'une demande ouverte ; nil si la cible n'a aucune base Postgres. Les services
    /// viennent de la configuration cible (admise) ; les valeurs secrètes du projet sont retirées de
    /// tous les textes, et rien n'est montré si elles ne peuvent pas être lues.
    static func diagram(_ origamist: Origamist, _ sheet: Sheet, _ request: InterlockRequest) async -> SchemaDiagram? {
        guard request.status == .open, let (source, target) = try? origamist.flaps(of: request), let source, let target,
              let targetPattern = try? origamist.pattern(at: target.name, in: sheet),
              let sourcePattern = try? origamist.pattern(at: source.name, in: sheet) else { return nil }
        let (services, skipped) = SchemaDiagrammer.services(target: targetPattern, source: sourcePattern)
        guard !services.isEmpty || !skipped.isEmpty else { return nil }
        guard let secrets = try? Trial.secretValues(project: sheet.name, patterns: [targetPattern, sourcePattern], secrets: KeychainSecretStore()) else {
            return SchemaDiagram(entries: (services.map(\.name) + skipped.map(\.service)).sorted()
                .map { .init(service: $0, comparison: .notCompared("secrets illisibles : rien n'est montré")) })
        }
        let compared: SchemaDiagram
        if !FileManager.default.fileExists(atPath: EngineLocator.socketPath) {
            compared = SchemaDiagram(entries: services.map { .init(service: $0.name, comparison: .notCompared("moteur arrêté")) })
        } else {
            compared = await SchemaDiagrammer(engine: DockerEngine(socketPath: EngineLocator.socketPath))
                .diagram(sheetID: sheet.id, services: services, source: source.id, target: target.id)
        }
        return SchemaDiagram(entries: (compared.entries + skipped).sorted { $0.service < $1.service }).scrubbed(secrets)
    }

    static func check(_ diagram: SchemaDiagram) -> RequestCheck {
        let compared = diagram.entries.filter { if case .compared = $0.comparison { true } else { false } }
        let status: RequestCheck.Status = diagram.entries.contains(where: \.differs) ? .info : (compared.isEmpty ? .pending : .passed)
        return RequestCheck(id: "schema", title: "Schéma des bases", status: status, detail: diagram.summary)
    }

    static func json(_ diagram: SchemaDiagram) -> JSONValue {
        .array(diagram.entries.map { entry in
            switch entry.comparison {
            case .compared(let added, let removed):
                .object(["service": .string(entry.service), "compared": .bool(true),
                         "added": .array(added.map(JSONValue.string)), "removed": .array(removed.map(JSONValue.string))])
            case .notCompared(let reason):
                .object(["service": .string(entry.service), "compared": .bool(false), "reason": .string(reason)])
            }
        })
    }

    /// Ajoute la vérification et le diff de schéma au détail JSON d'une demande.
    static func decorate(_ detail: JSONValue, with diagram: SchemaDiagram?) -> JSONValue {
        guard var object = detail.objectValue else { return detail }
        object["schema"] = diagram.map(json) ?? .null
        if let diagram, let checks = object["checks"]?.arrayValue {
            let check = self.check(diagram)
            object["checks"] = .array(checks + [.object(["id": .string(check.id), "title": .string(check.title),
                                                        "status": .string(check.status.rawValue), "detail": .string(check.detail)])])
        }
        return .object(object)
    }
}
