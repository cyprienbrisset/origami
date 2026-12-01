import Foundation
import OrigamiBranching
import OrigamiCore
import OrigamiDomain

/// Secrets référencés mais absents du coffre : la presse ne démarre rien tant qu'ils manquent.
public struct MissingSecrets: Error, LocalizedError, Equatable {
    public let names: [String]

    public var errorDescription: String? {
        "Secrets à renseigner avant de démarrer : \(names.joined(separator: ", "))"
    }
}

/// État attendu sur le moteur pour un ensemble de branches en marche.
public struct PressPlan: Sendable {
    public struct Network: Sendable, Hashable {
        public let name: String
        public let flap: UUID
    }

    public struct Volume: Sendable, Hashable {
        public let name: String
        public let facetID: UUID
        public let flaps: [UUID]
    }

    public struct Container: Sendable {
        public let name: String
        public let facetID: UUID
        public let facetName: String
        public let flaps: [UUID]
        /// Corps de `POST /containers/create` (premier réseau inclus).
        public let body: JSONValue
        /// Réseaux supplémentaires auxquels rattacher le conteneur (un par branche servie).
        public let extraNetworks: [String]
        public let fingerprint: String
    }

    public let sheetID: UUID
    public let networks: [Network]
    public let volumes: [Volume]
    public let containers: [Container]
    public let plies: PlyPlan

    /// Étiquettes communes à tout ce que la presse crée pour une feuille.
    public static func labels(sheet: UUID) -> [String: String] {
        ["dev.origami.sheet": sheet.uuidString]
    }

    public static let flapsLabel = "dev.origami.flaps"
    public static let facetLabel = "dev.origami.facet"
    public static let fingerprintLabel = "dev.origami.fingerprint"

    // MARK: Construction

    /// - Parameters:
    ///   - project: nom du projet (sert aux noms et au coffre de secrets) ;
    ///   - flaps: branches en marche (identifiant → nom) ;
    ///   - active: branche active : ses services publient les ports canoniques sur l'hôte.
    /// Publication des ports sur l'hôte.
    public enum PortPolicy: Sendable {
        /// Ports canoniques (`8080:80`) pour la seule branche active.
        case canonical
        /// Tous les ports publiés sur des ports libres choisis par le moteur (bacs à sable, tests e2e en parallèle).
        case ephemeral
    }

    public static func make(
        project: String,
        sheetID: UUID,
        flaps: [UUID: String],
        active: UUID?,
        patterns: [UUID: CreasePattern],
        secrets: SecretStore,
        ports policy: PortPolicy = .canonical,
        labels extraLabels: [String: String] = [:]
    ) throws -> PressPlan {
        let running = patterns.filter { flaps[$0.key] != nil }
        let plan = PlyPlanner.plan(running)
        let base = "origami-\(dns(project))"

        func networkName(_ flap: UUID) -> String { "\(base)-\(dns(flaps[flap] ?? flap.uuidString))" }
        func plyKey(_ members: [UUID]) -> String {
            members.count == 1
                ? dns(flaps[members[0]] ?? members[0].uuidString)
                : "pli-" + Digest.sha256(members.map(\.uuidString).joined(separator: ",")).prefix(8)
        }

        let networks = running.keys.sorted { (flaps[$0] ?? "") < (flaps[$1] ?? "") }.map { Network(name: networkName($0), flap: $0) }

        var volumes: [Volume] = []
        var volumeName: [UUID: [(flaps: Set<UUID>, name: String)]] = [:] // face volume → instances
        for ply in plan.plies where ply.kind == .volume || ply.kind == .persistentVolumeClaim {
            let name = "\(base)-\(plyKey(ply.flaps))-\(dns(ply.facetName))"
            volumes.append(Volume(name: name, facetID: ply.facetID, flaps: ply.flaps))
            volumeName[ply.facetID, default: []].append((Set(ply.flaps), name))
        }

        var missing = Set<String>()
        var containers: [Container] = []
        for ply in plan.plies where ply.kind == .container {
            guard let pattern = running[ply.flaps[0]], let facet = pattern.facet(ply.facetID) else { continue }
            let spec = facet.spec.objectValue ?? [:]
            let byName = Dictionary(pattern.facets.map { ($0.qualifiedName, $0) }, uniquingKeysWith: { first, _ in first })
            let name = "\(base)-\(plyKey(ply.flaps))-\(dns(facet.name))"
            let memberNetworks = ply.flaps.map(networkName)

            var labels = labels(sheet: sheetID).merging(extraLabels) { own, _ in own }
            labels[flapsLabel] = ply.flaps.map(\.uuidString).joined(separator: ",")
            labels[facetLabel] = facet.id.uuidString

            var body: [String: JSONValue] = [:]
            body["Image"] = spec["image"] ?? .string("")
            if let command = spec["command"]?.arrayValue {
                body["Cmd"] = .array(command.map { .string(resolve($0.stringValue ?? "", project: project, secrets: secrets, missing: &missing)) })
            }
            if let env = spec["env"]?.objectValue {
                body["Env"] = .array(env.keys.sorted().map { key in
                    .string("\(key)=\(resolve(env[key]?.stringValue ?? env[key]!.description, project: project, secrets: secrets, missing: &missing))")
                })
            }

            var hostConfig: [String: JSONValue] = ["NetworkMode": .string(memberNetworks[0])]
            // Ports : canoniques pour la branche active seulement, ou libres partout (bac à sable).
            let publishes = policy == .ephemeral || (active.map { ply.flaps.contains($0) } ?? false)
            if publishes, let ports = spec["ports"]?.arrayValue {
                var exposed: [String: JSONValue] = [:]
                var bindings: [String: JSONValue] = [:]
                for port in ports.compactMap(\.stringValue) {
                    guard let (host, target) = parsePort(port) else { continue }
                    exposed[target] = .object([:])
                    // HostPort vide : le moteur choisit un port libre.
                    bindings[target] = .array([.object(["HostPort": .string(policy == .ephemeral ? "" : host)])])
                }
                body["ExposedPorts"] = .object(exposed)
                hostConfig["PortBindings"] = .object(bindings)
            }
            var binds: [JSONValue] = []
            for (destination, value) in facet.mounts.sorted(by: { $0.key < $1.key }) {
                switch Mount(value) {
                case .volume(let volume):
                    guard let identity = byName["volume/\(volume)"]?.id,
                          let instance = volumeName[identity]?.first(where: { Set(ply.flaps).isSubset(of: $0.flaps) })
                    else { continue }
                    binds.append(.string("\(instance.name):\(destination)"))
                case .bind(let path, let readOnly):
                    binds.append(.string("\(path):\(destination)\(readOnly ? ":ro" : "")"))
                case nil:
                    continue
                }
            }
            if !binds.isEmpty { hostConfig["Binds"] = .array(binds) }
            if let restart = spec["restart"]?.stringValue { hostConfig["RestartPolicy"] = .object(["Name": .string(restart)]) }
            body["HostConfig"] = .object(hostConfig)
            body["NetworkingConfig"] = .object(["EndpointsConfig": .object([
                memberNetworks[0]: .object(["Aliases": .array([.string(facet.name)])]),
            ])])

            // L'empreinte couvre tout ce qui impose de recréer le conteneur.
            let fingerprintSource = (try? CanonicalJSON.encode(JSONValue.object(body))).map { String(decoding: $0, as: UTF8.self) } ?? ""
            let fingerprint = String(Digest.sha256(fingerprintSource + memberNetworks.joined(separator: ",")).prefix(16))
            labels[fingerprintLabel] = fingerprint
            body["Labels"] = .object(labels.mapValues(JSONValue.string))

            containers.append(Container(
                name: name,
                facetID: facet.id,
                facetName: facet.name,
                flaps: ply.flaps,
                body: .object(body),
                extraNetworks: Array(memberNetworks.dropFirst()),
                fingerprint: fingerprint
            ))
        }

        if !missing.isEmpty { throw MissingSecrets(names: missing.sorted()) }
        return PressPlan(sheetID: sheetID, networks: networks, volumes: volumes, containers: containers, plies: plan)
    }

    /// Remplace chaque `secret:<nom>` par sa valeur, y compris au milieu d'une chaîne (`--password=secret:x`).
    static func resolve(_ text: String, project: String, secrets: SecretStore, missing: inout Set<String>) -> String {
        guard text.contains("secret:") else { return text }
        var result = ""
        var rest = Substring(text)
        while let range = rest.range(of: "secret:") {
            result += rest[..<range.lowerBound]
            let nameEnd = rest[range.upperBound...].firstIndex { !($0.isLetter || $0.isNumber || "._-".contains($0)) } ?? rest.endIndex
            let name = String(rest[range.upperBound..<nameEnd])
            if let value = (try? secrets.value(project: dns(project), name: name)) ?? nil {
                result += value
            } else {
                missing.insert(name)
            }
            rest = rest[nameEnd...]
        }
        return result + rest
    }

    /// « 8088:80/tcp » → (« 8088 », « 80/tcp »).
    static func parsePort(_ text: String) -> (String, String)? {
        let parts = text.split(separator: ":")
        guard parts.count >= 2 else { return nil }
        let target = String(parts.last!)
        return (String(parts[parts.count - 2]), target.contains("/") ? target : "\(target)/tcp")
    }

    /// Nom utilisable par Docker : minuscules, chiffres, « - ».
    public static func dns(_ text: String) -> String {
        let mapped = text.lowercased().map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" }
        return String(mapped).split(separator: "-").joined(separator: "-")
    }
}
