import Foundation
import OrigamiBranching
import OrigamiCore
import OrigamiDomain
import OrigamiEngine

/// Vérification informative `schema` d'une demande de fusion (PRD §23.2, D3) : schémas des bases
/// Postgres des deux branches en marche. Elle ne bloque jamais la fusion. Partagée par la CLI,
/// le serveur MCP et l'application : les mêmes garanties partout.
public enum SchemaCheck {
    /// Services Postgres à comparer pour une demande ouverte (voir `SchemaDiagrammer.services`) ;
    /// nil si la demande est fermée, si une branche manque, ou si la cible n'a aucune base Postgres.
    public static func services(_ origamist: Origamist, _ sheet: Sheet, _ request: InterlockRequest)
        -> (compare: [SchemaDiagrammer.Service], skipped: [SchemaDiagram.Entry])? {
        guard let faces = faces(origamist, sheet, request) else { return nil }
        let services = SchemaDiagrammer.services(target: faces.target.pattern, source: faces.source.pattern)
        return services.compare.isEmpty && services.skipped.isEmpty ? nil : services
    }

    /// Diff de schéma d'une demande ouverte ; nil si la cible n'a aucune base Postgres.
    /// - Parameter engine: moteur joignable, ou nil s'il est arrêté (rien n'est alors exécuté).
    public static func diagram(_ origamist: Origamist, _ sheet: Sheet, _ request: InterlockRequest,
                               secrets: any SecretStore, engine: (any ContainerEngine)?) async -> SchemaDiagram? {
        guard let faces = faces(origamist, sheet, request) else { return nil }
        return await diagram(project: sheet.name, sheetID: sheet.id, target: faces.target, source: faces.source,
                             secrets: secrets, engine: engine)
    }

    /// Diff de schéma entre deux faces d'une même feuille. Les services viennent de la configuration
    /// **cible** (admise) ; les valeurs secrètes du projet sont retirées de tous les textes, et rien
    /// n'est montré (ni exécuté) si elles ne peuvent pas être lues.
    public static func diagram(project: String, sheetID: UUID,
                               target: (flap: UUID, pattern: CreasePattern), source: (flap: UUID, pattern: CreasePattern),
                               secrets: any SecretStore, engine: (any ContainerEngine)?) async -> SchemaDiagram? {
        let (services, skipped) = SchemaDiagrammer.services(target: target.pattern, source: source.pattern)
        guard !services.isEmpty || !skipped.isEmpty else { return nil }
        guard let values = try? Trial.secretValues(project: project, patterns: [target.pattern, source.pattern], secrets: secrets) else {
            return SchemaDiagram(entries: (services.map(\.name) + skipped.map(\.service)).sorted()
                .map { .init(service: $0, comparison: .notCompared("secrets illisibles : rien n'est montré")) })
        }
        let compared: SchemaDiagram
        if let engine {
            compared = await SchemaDiagrammer(engine: engine).diagram(sheetID: sheetID, services: services, source: source.flap, target: target.flap)
        } else {
            compared = SchemaDiagram(entries: services.map { .init(service: $0.name, comparison: .notCompared("moteur arrêté")) })
        }
        return SchemaDiagram(entries: (compared.entries + skipped).sorted { $0.service < $1.service }).scrubbed(values)
    }

    /// Ligne « Schéma des bases » des vérifications d'une demande : `info` s'il y a des différences.
    public static func check(_ diagram: SchemaDiagram) -> RequestCheck {
        let compared = diagram.entries.filter { if case .compared = $0.comparison { true } else { false } }
        let status: RequestCheck.Status = diagram.entries.contains(where: \.differs) ? .info : (compared.isEmpty ? .pending : .passed)
        return RequestCheck(id: "schema", title: "Schéma des bases", status: status, detail: diagram.summary)
    }

    public static func json(_ diagram: SchemaDiagram) -> JSONValue {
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
    public static func decorate(_ detail: JSONValue, with diagram: SchemaDiagram?) -> JSONValue {
        guard var object = detail.objectValue else { return detail }
        object["schema"] = diagram.map(json) ?? .null
        if let diagram, let checks = object["checks"]?.arrayValue {
            let check = self.check(diagram)
            object["checks"] = .array(checks + [.object(["id": .string(check.id), "title": .string(check.title),
                                                        "status": .string(check.status.rawValue), "detail": .string(check.detail)])])
        }
        return .object(object)
    }

    /// Faces cible et source d'une demande ouverte dont les deux branches existent (lues de façon
    /// synchrone : l'appelant peut ensuite comparer hors de son acteur, sans partager l'Origamist).
    public static func faces(_ origamist: Origamist, _ sheet: Sheet, _ request: InterlockRequest)
        -> (target: (flap: UUID, pattern: CreasePattern), source: (flap: UUID, pattern: CreasePattern))? {
        guard request.status == .open, let (source, target) = try? origamist.flaps(of: request), let source, let target,
              let targetPattern = try? origamist.pattern(at: target.name, in: sheet),
              let sourcePattern = try? origamist.pattern(at: source.name, in: sheet) else { return nil }
        return ((target.id, targetPattern), (source.id, sourcePattern))
    }
}
