import Foundation
import OrigamiCore
import OrigamiDomain

/// Relevé de patron : retrouve le crease pattern d'un modèle déjà plié.
/// Transforme une stack qui tourne (conteneurs inspectés) en esquisse versionnable.
public enum PatternTracer {
    /// Un conteneur inspecté et l'image dont il est issu.
    public struct Specimen: Sendable {
        public let container: JSONValue
        public let image: JSONValue?

        public init(container: JSONValue, image: JSONValue?) {
            self.container = container
            self.image = image
        }
    }

    public struct Tracing: Sendable {
        public let sketch: Sketch
        /// Variables sensibles converties en références de secret (valeurs non importées).
        public let secrets: [String]
    }

    /// Mots sensibles reconnus même collés à d'autres (`DBPASSWORD`, `GITHUBTOKEN`).
    private static let sensitiveFragments = ["PASSWORD", "PASSWD", "SECRET", "TOKEN", "CREDENTIAL", "APIKEY", "ACCESSKEY", "PRIVATE"]
    /// Mots courts, sensibles seulement comme mot entier (`API_KEY`, mais pas `MONKEY`).
    private static let sensitiveWords: Set<String> = ["PASS", "PWD", "KEY", "AUTH", "DSN", "SALT", "CERT", "SIGNING", "SESSION", "COOKIE"]
    private static let builtInNetworks: Set<String> = ["bridge", "host", "none"]

    /// Une variable est sensible si son nom l'indique (`POSTGRES_PASSWORD`, `API_KEY`, `DBPASSWORD`).
    public static func isSensitive(_ variable: String) -> Bool {
        let name = variable.uppercased()
        if sensitiveFragments.contains(where: name.contains) { return true }
        return name.split(whereSeparator: { $0 == "_" || $0 == "-" || $0 == "." }).contains { sensitiveWords.contains(String($0)) }
    }

    /// Une valeur est sensible par sa forme, quel que soit le nom de la variable :
    /// URL avec mot de passe, bloc PEM, ou jeton long et aléatoire.
    public static func looksSecret(_ value: String) -> Bool {
        if value.contains("-----BEGIN") { return true }
        if let url = URLComponents(string: value), url.password?.isEmpty == false { return true }
        if value.range(of: #"^[a-z][a-z0-9+.-]*://[^/\s:@]+:[^/\s@]+@"#, options: [.regularExpression, .caseInsensitive]) != nil { return true }
        return isOpaqueToken(value)
    }

    /// Chaîne d'au moins 32 caractères sans espace, mêlant chiffres et lettres (clé, jeton, empreinte).
    static func isOpaqueToken(_ value: String) -> Bool {
        guard value.count >= 32, !value.contains(" "), !value.contains("/") || value.count >= 40 else { return false }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "+/=_-."))
        guard value.unicodeScalars.allSatisfy(allowed.contains) else { return false }
        let digits = value.filter(\.isNumber).count
        let letters = value.filter(\.isLetter).count
        return digits >= 4 && letters >= 8
    }

    /// Règle commune au relevé et à l'affichage : nom ou valeur sensible.
    public static func isSensitive(_ variable: String, value: String) -> Bool {
        isSensitive(variable) || looksSecret(value)
    }

    /// Nom de ressource valide dérivé d'un nom quelconque (`Demo_Shop` → `demo-shop`).
    public static func resourceName(_ raw: String) -> String {
        let lowered = raw.lowercased().map { character -> Character in
            character.isLetter && character.isASCII || character.isNumber || character == "." || character == "-" ? character : "-"
        }
        var name = String(lowered).trimmingCharacters(in: CharacterSet(charactersIn: "-."))
        while name.contains("--") { name = name.replacingOccurrences(of: "--", with: "-") }
        return String(name.prefix(63)).isEmpty ? "ressource" : String(name.prefix(63))
    }

    public static func trace(project: String, specimens: [Specimen]) -> Tracing {
        var facets: [String: FacetSketch] = [:]
        var secrets: [String] = []

        func add(_ facet: FacetSketch) {
            facets["\(facet.kind.rawValue)/\(facet.name)"] = facets["\(facet.kind.rawValue)/\(facet.name)"] ?? facet
        }

        for specimen in specimens {
            let config = specimen.container.objectValue?["Config"]?.objectValue ?? [:]
            let hostConfig = specimen.container.objectValue?["HostConfig"]?.objectValue ?? [:]
            let labels = config["Labels"]?.objectValue ?? [:]
            let rawName = labels["com.docker.compose.service"]?.stringValue
                ?? specimen.container.objectValue?["Name"]?.stringValue?.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                ?? "conteneur"
            let name = resourceName(rawName)
            var spec: [String: JSONValue] = [:]
            var dependsOn: [String] = []

            if let image = config["Image"]?.stringValue { spec["image"] = .string(image) }

            // Variables : on retire celles fournies par l'image, on convertit les sensibles en secrets.
            let imageConfig = specimen.image?.objectValue?["Config"]?.objectValue ?? [:]
            let inherited = Set((imageConfig["Env"]?.arrayValue ?? []).compactMap(\.stringValue))
            var env: [String: JSONValue] = [:]
            for entry in (config["Env"]?.arrayValue ?? []).compactMap(\.stringValue) where !inherited.contains(entry) {
                guard let equals = entry.firstIndex(of: "=") else { continue }
                let key = String(entry[..<equals])
                let value = String(entry[entry.index(after: equals)...])
                if isSensitive(key, value: value) {
                    let secretName = resourceName("\(name)-\(key)")
                    add(FacetSketch(kind: .secretReference, name: secretName, spec: .object([
                        "ref": .string("keychain://origami/\(resourceName(project))/\(secretName)"),
                    ])))
                    env[key] = .string("secret:\(secretName)")
                    dependsOn.append("secretReference/\(secretName)")
                    secrets.append(key)
                } else {
                    env[key] = .string(value)
                }
            }
            if !env.isEmpty { spec["env"] = .object(env) }

            // Commande seulement si elle diffère de celle de l'image.
            if let command = config["Cmd"], command != .null, command != imageConfig["Cmd"] {
                spec["command"] = command
            }

            // Ports publiés : « 8088:80/tcp ».
            let bindings = hostConfig["PortBindings"]?.objectValue ?? [:]
            let ports = bindings.flatMap { containerPort, hosts in
                (hosts.arrayValue ?? []).compactMap { host -> String? in
                    guard let hostPort = host.objectValue?["HostPort"]?.stringValue, !hostPort.isEmpty else { return nil }
                    return "\(hostPort):\(containerPort)"
                }
            }
            .sorted()
            if !ports.isEmpty { spec["ports"] = .array(ports.map(JSONValue.string)) }

            // Montages : volumes nommés (ressources) et dossiers de l'hôte.
            var mounts: [String: JSONValue] = [:]
            for mount in (specimen.container.objectValue?["Mounts"]?.arrayValue ?? []).compactMap(\.objectValue) {
                guard let destination = mount["Destination"]?.stringValue else { continue }
                switch mount["Type"]?.stringValue {
                case "volume":
                    guard let volume = mount["Name"]?.stringValue, volume.count < 64 else { continue } // volumes anonymes ignorés
                    let volumeName = resourceName(volume)
                    add(FacetSketch(kind: .volume, name: volumeName, spec: .object([
                        "driver": .string(mount["Driver"]?.stringValue ?? "local"),
                        "storage": .string("copy-on-write"),
                    ])))
                    mounts[destination] = .string("volume:\(volumeName)")
                    dependsOn.append("volume/\(volumeName)")
                case "bind":
                    if let source = mount["Source"]?.stringValue { mounts[destination] = .string("bind:\(source)") }
                default:
                    continue
                }
            }
            if !mounts.isEmpty { spec["mounts"] = .object(mounts) }

            // Réseaux non standard.
            for network in (specimen.container.objectValue?["NetworkSettings"]?.objectValue?["Networks"]?.objectValue ?? [:]).keys.sorted()
            where !builtInNetworks.contains(network) {
                let networkName = resourceName(network)
                add(FacetSketch(kind: .network, name: networkName))
                dependsOn.append("network/\(networkName)")
            }

            if let restart = hostConfig["RestartPolicy"]?.objectValue?["Name"]?.stringValue, !restart.isEmpty, restart != "no" {
                spec["restart"] = .string(restart)
            }

            add(FacetSketch(kind: .container, name: name, spec: .object(spec), dependsOn: dependsOn.isEmpty ? nil : dependsOn.sorted()))
        }

        let ordered = facets.values.sorted { ($0.kind.rawValue, $0.name) < ($1.kind.rawValue, $1.name) }
        return Tracing(sketch: Sketch(facets: ordered), secrets: secrets.sorted())
    }
}
