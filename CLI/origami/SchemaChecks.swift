import Foundation
import OrigamiBranching
import OrigamiCore
import OrigamiDomain
import OrigamiEngine
import OrigamiPress

/// Vérification informative `schema` d'une demande de fusion (PRD §23.2, D3) : schémas des bases
/// Postgres des deux branches en marche. Elle ne bloque jamais la fusion.
enum SchemaCheck {
    /// Diff de schéma d'une demande ouverte ; nil si la configuration n'a aucune base Postgres.
    static func diagram(_ origamist: Origamist, _ sheet: Sheet, _ request: InterlockRequest) async -> SchemaDiagram? {
        guard request.status == .open, let (source, target) = try? origamist.flaps(of: request), let source, let target else { return nil }
        var services: [UUID: String] = [:]
        for name in [target.name, source.name] {
            for facet in (try? origamist.pattern(at: name, in: sheet).facets) ?? [] where facet.kind == .container {
                if let image = facet.spec.objectValue?["image"]?.stringValue, Datastore(image: image) == .postgres {
                    services[facet.id] = facet.name
                }
            }
        }
        guard !services.isEmpty else { return nil }
        let list = services.map { SchemaDiagrammer.Service(facetID: $0.key, name: $0.value) }
        guard FileManager.default.fileExists(atPath: EngineLocator.socketPath) else {
            return SchemaDiagram(entries: list.sorted { $0.name < $1.name }.map { .init(service: $0.name, comparison: .notCompared("moteur arrêté")) })
        }
        return await SchemaDiagrammer(engine: DockerEngine(socketPath: EngineLocator.socketPath))
            .diagram(sheetID: sheet.id, services: list, source: source.id, target: target.id)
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
