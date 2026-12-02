import Foundation
import OrigamiCore
import OrigamiDomain

/// Retouches de l'utilisateur sur une analyse, avant de créer le projet : services exclus ou
/// renommés, référence Git d'un dépôt ou d'un service, ports publiés.
public struct PrecreaseEdits: Codable, Hashable, Sendable {
    /// Services à ne pas importer.
    public var excluded: Set<String> = []
    /// Nouveau nom par service (ancien → nouveau). Les dépendances et les noms d'hôte dans
    /// l'environnement des autres services suivent.
    public var renamed: [String: String] = [:]
    /// Référence Git par dépôt (tous ses services construits).
    public var repositoryRefs: [String: String] = [:]
    /// Référence Git par service (l'emporte sur celle du dépôt). Une chaîne vide : dossier de travail.
    public var serviceRefs: [String: String] = [:]
    /// Ports publiés par service (remplacent ceux de l'analyse ; liste vide : aucun port).
    public var ports: [String: [String]] = [:]

    public init(excluded: Set<String> = [], renamed: [String: String] = [:], repositoryRefs: [String: String] = [:],
                serviceRefs: [String: String] = [:], ports: [String: [String]] = [:]) {
        self.excluded = excluded
        self.renamed = renamed
        self.repositoryRefs = repositoryRefs
        self.serviceRefs = serviceRefs
        self.ports = ports
    }

    public var isEmpty: Bool { self == PrecreaseEdits() }
}

extension Precrease {
    /// Applique des retouches ; le résultat reste une configuration valide, sinon une erreur lisible.
    public func editing(_ edits: PrecreaseEdits) throws -> Precrease {
        guard !edits.isEmpty else { return self }
        let containers = Set(sketch.facets.filter { $0.kind == .container }.map(\.name))
        for name in edits.excluded.union(edits.renamed.keys).union(edits.serviceRefs.keys).union(edits.ports.keys) where !containers.contains(name) {
            throw OrigamiError.notFound("service \(name)")
        }
        for (old, new) in edits.renamed {
            guard Naming.isValidResourceName(new) else { throw OrigamiError.invalidName(new) }
            guard new == old || !containers.subtracting([old]).contains(new) || edits.excluded.contains(new) else {
                throw OrigamiError.alreadyExists("service \(new)")
            }
        }
        for ref in Array(edits.repositoryRefs.values) + edits.serviceRefs.values where !ref.isEmpty && !Ream.isValidRef(ref) {
            throw OrigamiError.invalidName("référence Git « \(ref) »")
        }
        for port in edits.ports.values.flatMap({ $0 }) where !Self.isValidPort(port) {
            throw OrigamiError.invalidName("port « \(port) » (attendu hôte:conteneur[/tcp|udp])")
        }

        var report = report
        var facets: [FacetSketch] = []
        let renamed = edits.renamed.filter { $0.key != $0.value && !edits.excluded.contains($0.key) }
        for var facet in sketch.facets {
            if facet.kind == .container, edits.excluded.contains(facet.name) { continue }
            facet.dependsOn = facet.dependsOn?.compactMap { reference -> String? in
                guard reference.hasPrefix("container/") else { return reference }
                let target = String(reference.dropFirst("container/".count))
                if edits.excluded.contains(target) { return nil }
                return "container/\(renamed[target] ?? target)"
            }
            if facet.dependsOn?.isEmpty == true { facet.dependsOn = nil }
            if facet.kind == .container {
                var spec = facet.spec?.objectValue ?? [:]
                if let env = spec["env"]?.objectValue {
                    spec["env"] = .object(env.mapValues { value in
                        value.stringValue.map { .string(Assembly.rewriteHosts($0, renamed)) } ?? value
                    })
                }
                if var recipe = try BuildRecipe(spec: .object(spec)) {
                    if let ref = edits.serviceRefs[facet.name] {
                        recipe.ref = ref.isEmpty ? nil : ref
                    } else if let repository = recipe.repository, let ref = edits.repositoryRefs[repository] {
                        recipe.ref = ref.isEmpty ? nil : ref
                    }
                    spec["build"] = recipe.jsonValue
                }
                if let ports = edits.ports[facet.name] {
                    spec["ports"] = ports.isEmpty ? nil : .array(ports.map(JSONValue.string))
                }
                facet.spec = .object(spec)
                facet.name = renamed[facet.name] ?? facet.name
            }
            facets.append(facet)
        }
        let edited = Sketch(facets: facets)
        _ = try edited.crease(kind: .full, previous: nil)

        report.services = report.services.compactMap { service in
            guard !edits.excluded.contains(service.name) else { return nil }
            var service = service
            if let ports = edits.ports[service.name] { service.ports = ports }
            service.dependsOn = service.dependsOn.filter { !edits.excluded.contains($0) }.map { renamed[$0] ?? $0 }
            service.name = renamed[service.name] ?? service.name
            return service
        }.sorted { $0.name < $1.name }
        // Secrets : seuls restent ceux qu'un service conservé utilise encore.
        let used = Set(facets.flatMap { Self.secretNames(in: $0.spec ?? .null) })
        report.secrets = report.secrets.filter { used.contains($0.name) }
        // Architecture : seulement les services conservés, sous leur nouveau nom.
        report.stacks = report.stacks.compactMap { stack in
            guard !edits.excluded.contains(stack.service) else { return nil }
            var stack = stack
            stack.service = renamed[stack.service] ?? stack.service
            return stack
        }
        report.links = report.links.compactMap { link in
            guard !edits.excluded.contains(link.from), !edits.excluded.contains(link.to) else { return nil }
            var link = link
            link.from = renamed[link.from] ?? link.from
            link.to = renamed[link.to] ?? link.to
            return link
        }.sorted()
        report.datastores = report.datastores.compactMap { store in
            guard !edits.excluded.contains(store.service) else { return nil }
            var store = store
            store.service = renamed[store.service] ?? store.service
            store.usedBy = store.usedBy.filter { !edits.excluded.contains($0) }.map { renamed[$0] ?? $0 }.sorted()
            return store
        }
        // Montages du Mac : seulement ceux des services conservés, sous leur nouveau nom.
        report.hostMounts = report.hostMounts.compactMap { mount in
            guard !edits.excluded.contains(mount.service) else { return nil }
            var mount = mount
            mount.service = renamed[mount.service] ?? mount.service
            return mount
        }
        return Precrease(sketch: edited, report: report)
    }

    static func isValidPort(_ text: String) -> Bool {
        let parts = text.split(separator: "/")
        guard parts.count <= 2, parts.count < 2 || ["tcp", "udp"].contains(parts[1]) else { return false }
        let numbers = parts[0].split(separator: ":", omittingEmptySubsequences: false)
        return numbers.count == 2 && numbers.allSatisfy { Int($0).map { (1...65535).contains($0) } ?? false }
    }

    static func secretNames(in value: JSONValue) -> [String] {
        switch value {
        case .string(let text):
            var names: [String] = []
            var rest = Substring(text)
            while let range = rest.range(of: "secret:") {
                let tail = rest[range.upperBound...]
                let end = tail.firstIndex { !($0.isLetter || $0.isNumber || "._-".contains($0)) } ?? tail.endIndex
                names.append(String(tail[..<end]))
                rest = tail[end...]
            }
            return names
        case .array(let items): return items.flatMap(secretNames)
        case .object(let object): return object.values.flatMap(secretNames)
        default: return []
        }
    }
}
