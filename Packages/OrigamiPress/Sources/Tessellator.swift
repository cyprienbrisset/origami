import Foundation
import OrigamiCore
import OrigamiDomain
import OrigamiEngine

/// Une branche posée sur Kubernetes : son namespace, ses objets dans l'ordre d'application, les
/// images à construire avant, et les services publiés sur localhost.
public struct Tessellation: Sendable {
    public struct Published: Sendable, Equatable {
        public let service: String
        public let ports: [Int]
    }

    public let namespace: String
    public let objects: [JSONValue]
    public let builds: [PressPlan.Build]
    public let published: [Published]
}

/// Le pavage : une branche d'Origami déployée sur le cluster Kubernetes de la VM, dans son propre
/// namespace (PRD §7.2). La configuration est la même que pour Docker : la presse en tire les corps
/// des conteneurs (images construites, secrets résolus, volumes, ports, santé), traduits en objets
/// Kubernetes :
/// - un service → un Deployment (un Job s'il ne redémarre pas : migrations, initialisations), son
///   environnement dans un Secret, un Service du même nom pour les autres services (DNS comme Compose),
///   et un Service LoadBalancer pour ses ports publiés (joignables sur localhost du Mac) ;
/// - un volume → un PersistentVolumeClaim (stockage local de k3s, sur le disque de la VM) ;
/// - un dossier du Mac monté → un volume hostPath (même chemin dans la VM, partage virtiofs).
/// Les images sont celles de Docker : k3s tourne sur son runtime, rien à pousser dans un registre.
public struct Tessellator: Sendable {
    public static let projectLabel = "origami.dev/project"
    public static let branchLabel = "origami.dev/branch"
    public static let serviceLabel = "origami.dev/service"
    /// Bac à sable : namespace jetable, secrets générés (voir `sandbox`).
    public static let sandboxLabel = "origami.dev/sandbox"
    static let managedBy = ["app.kubernetes.io/managed-by": "origami"]

    public let cluster: ClusterDesk
    public let engine: any ContainerEngine
    public let vat: Vat

    public init(cluster: ClusterDesk, engine: any ContainerEngine, vat: Vat = .shared) {
        self.cluster = cluster
        self.engine = engine
        self.vat = vat
    }

    /// Namespace d'une branche : `origami-<projet>-<branche>`, 63 caractères au plus.
    public static func namespace(project: String, branch: String) -> String {
        let name = "origami-\(PressPlan.dns(project))-\(PressPlan.dns(branch))"
        guard name.count > 63 else { return name }
        return String(name.prefix(54)).trimmingCharacters(in: CharacterSet(charactersIn: "-")) + "-" + Digest.sha256(name).prefix(8)
    }

    // MARK: Rendu

    /// - Parameter active: branche active du projet : ses ports publiés sont les ports canoniques (`8080`) ;
    ///   ceux des autres branches, un port stable tiré du namespace (voir `branchPort`).
    public static func render(project: String, sheetID: UUID, flap: UUID, branch: String, pattern: CreasePattern,
                              secrets: SecretStore, sources: (any SourceDesk)?, sharedFolders: [String]? = nil,
                              active: Bool = true, sandbox: String? = nil) throws -> Tessellation {
        let plan = try PressPlan.make(project: project, sheetID: sheetID, flaps: [flap: branch], active: flap,
                                      patterns: [flap: pattern], secrets: secrets, ports: .canonical,
                                      sources: sources, sharedFolders: sharedFolders,
                                      liveBuilds: false) // mode direct propre à Docker : l'image complète sur Kubernetes
        let namespace = sandbox.map { "origami-sandbox-\($0)" } ?? namespace(project: project, branch: branch)
        var labels = [projectLabel: PressPlan.dns(project), branchLabel: PressPlan.dns(branch)].merging(managedBy) { $1 }
        if let sandbox { labels[sandboxLabel] = sandbox }
        func metadata(_ name: String, _ extra: [String: String] = [:]) -> JSONValue {
            .object(["name": .string(name), "namespace": .string(namespace),
                     "labels": .object(labels.merging(extra) { $1 }.mapValues(JSONValue.string))])
        }

        var objects: [JSONValue] = [.object([
            "apiVersion": .string("v1"), "kind": .string("Namespace"),
            "metadata": .object(["name": .string(namespace), "labels": .object(labels.mapValues(JSONValue.string))]),
        ])]
        // Volumes : un PVC par volume de la presse (stockage local de k3s).
        let claims = Dictionary(uniqueKeysWithValues: plan.volumes.map { ($0.name, claimName($0.name, project: project, branch: branch)) })
        for volume in plan.volumes {
            objects.append(.object([
                "apiVersion": .string("v1"), "kind": .string("PersistentVolumeClaim"),
                "metadata": metadata(claims[volume.name]!),
                "spec": .object(["accessModes": .array([.string("ReadWriteOnce")]), "resources": .object(["requests": .object(["storage": .string("1Gi")])])]),
            ]))
        }

        var published: [Tessellation.Published] = []
        for container in plan.containers {
            guard let body = container.body.objectValue else { continue }
            let name = PressPlan.dns(container.facetName)
            let own = [serviceLabel: name]
            let host = body["HostConfig"]?.objectValue ?? [:]

            // Environnement (secrets résolus compris) dans un Secret, jamais dans le Deployment.
            var environment: [String: JSONValue] = [:]
            for entry in body["Env"]?.arrayValue ?? [] {
                guard let text = entry.stringValue, let equals = text.firstIndex(of: "=") else { continue }
                environment[String(text[..<equals])] = .string(String(text[text.index(after: equals)...]))
            }
            objects.append(.object([
                "apiVersion": .string("v1"), "kind": .string("Secret"), "type": .string("Opaque"),
                "metadata": metadata("\(name)-env", own), "stringData": .object(environment),
            ]))

            // Montages : volumes (PVC) et dossiers du Mac (hostPath, même chemin dans la VM).
            var volumes: [JSONValue] = []
            var mounts: [JSONValue] = []
            for (index, bind) in (host["Binds"]?.arrayValue ?? []).compactMap(\.stringValue).enumerated() {
                let parts = bind.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
                guard parts.count >= 2 else { continue }
                let volumeName = "m\(index)"
                if parts[0].hasPrefix("/") {
                    volumes.append(.object(["name": .string(volumeName), "hostPath": .object(["path": .string(parts[0])])]))
                } else if let claim = claims[parts[0]] {
                    volumes.append(.object(["name": .string(volumeName), "persistentVolumeClaim": .object(["claimName": .string(claim)])]))
                } else {
                    continue
                }
                mounts.append(.object(["name": .string(volumeName), "mountPath": .string(parts[1]),
                                       "readOnly": .bool(parts.count > 2 && parts[2] == "ro")]))
            }

            var spec: [String: JSONValue] = [
                "name": .string(name),
                "image": body["Image"] ?? .string(""),
                // Images de Docker : construites ou téléchargées par le moteur, jamais retirées d'un registre ici.
                "imagePullPolicy": .string("IfNotPresent"),
                "envFrom": .array([.object(["secretRef": .object(["name": .string("\(name)-env")])])]),
            ]
            if let entrypoint = body["Entrypoint"] { spec["command"] = entrypoint }
            if let command = body["Cmd"] { spec["args"] = command }
            if !mounts.isEmpty { spec["volumeMounts"] = .array(mounts) }
            let containerPorts = (body["ExposedPorts"]?.objectValue ?? [:]).keys.compactMap(port).sorted()
            if !containerPorts.isEmpty {
                spec["ports"] = .array(containerPorts.map { .object(["containerPort": .number(Double($0))]) })
            }
            if let probe = probe(body["Healthcheck"]) { spec["readinessProbe"] = probe }
            var limits: [String: JSONValue] = [:]
            if let memory = host["Memory"]?.numberValue { limits["memory"] = .string(String(Int64(memory))) }
            if let nano = host["NanoCpus"]?.numberValue { limits["cpu"] = .string("\(Int64(nano / 1_000_000))m") }
            if !limits.isEmpty { spec["resources"] = .object(["limits": .object(limits)]) }

            var pod: [String: JSONValue] = ["containers": .array([.object(spec)]), "enableServiceLinks": .bool(false)]
            if !volumes.isEmpty { pod["volumes"] = .array(volumes) }
            // L'environnement vit dans un Secret, dont un changement ne relance pas le pod : son empreinte
            // dans le modèle de pod, si. Une nouvelle version (variable, secret) redémarre bien le service.
            let environmentDigest = Digest.sha256(String(decoding: (try? CanonicalJSON.encode(JSONValue.object(environment))) ?? Data(), as: UTF8.self))
            let template: JSONValue = .object([
                "metadata": .object([
                    "labels": .object(labels.merging(own) { $1 }.mapValues(JSONValue.string)),
                    "annotations": .object(["origami.dev/environment": .string(String(environmentDigest.prefix(16)))]),
                ]),
                "spec": .object(pod),
            ])
            // Sans redémarrage (« no »), c'est une tâche qui s'arrête : un Job ; sinon un Deployment.
            let restart = host["RestartPolicy"]?.objectValue?["Name"]?.stringValue ?? ""
            if restart == "no" {
                var jobPod = pod
                jobPod["restartPolicy"] = .string("OnFailure")
                objects.append(.object([
                    "apiVersion": .string("batch/v1"), "kind": .string("Job"), "metadata": metadata(name, own),
                    "spec": .object(["backoffLimit": .number(6), "template": .object([
                        "metadata": template.objectValue!["metadata"]!, "spec": .object(jobPod),
                    ])]),
                ]))
            } else {
                objects.append(.object([
                    "apiVersion": .string("apps/v1"), "kind": .string("Deployment"), "metadata": metadata(name, own),
                    "spec": .object([
                        "replicas": .number(1),
                        // Un volume local ne s'attache qu'à un pod à la fois : l'ancien s'arrête d'abord.
                        "strategy": .object(["type": .string("Recreate")]),
                        "selector": .object(["matchLabels": .object([serviceLabel: .string(name), branchLabel: .string(PressPlan.dns(branch))])]),
                        "template": template,
                    ]),
                ]))
            }

            // Nom du service dans le namespace, comme sur un réseau Compose : un Service sans adresse
            // virtuelle (headless), qui résout directement le pod, sur tous ses ports, prêt ou non.
            objects.append(.object([
                "apiVersion": .string("v1"), "kind": .string("Service"), "metadata": metadata(name, own),
                "spec": .object([
                    "clusterIP": .string("None"),
                    "publishNotReadyAddresses": .bool(true),
                    "selector": .object([serviceLabel: .string(name), branchLabel: .string(PressPlan.dns(branch))]),
                ]),
            ]))
            // Ports publiés : un Service LoadBalancer, relayé sur localhost du Mac à ce port.
            var publicPorts: [(Int, Int)] = []
            for (key, bindings) in host["PortBindings"]?.objectValue ?? [:] {
                guard let target = port(key) else { continue }
                for binding in bindings.arrayValue ?? [] {
                    let address = binding.objectValue?["HostIp"]?.stringValue ?? ""
                    if let hostPort = binding.objectValue?["HostPort"]?.stringValue.flatMap(Int.init), address.isEmpty {
                        publicPorts.append((active ? hostPort : branchPort(namespace: namespace, port: hostPort), target))
                    }
                }
            }
            if !publicPorts.isEmpty {
                publicPorts.sort { $0.0 < $1.0 }
                objects.append(service(metadata("\(name)-public", own), name: name, branch: branch, type: "LoadBalancer",
                                       ports: publicPorts))
                published.append(.init(service: container.facetName, ports: publicPorts.map(\.0)))
            }
        }
        return Tessellation(namespace: namespace, objects: objects, builds: plan.builds, published: published)
    }

    /// Port publié d'une branche qui n'est pas l'active : stable d'un déploiement à l'autre, tiré du
    /// namespace et du port d'origine, entre 40000 et 49999 (hors des ports des services de nœud).
    public static func branchPort(namespace: String, port: Int) -> Int {
        let digest = Digest.sha256("\(namespace):\(port)")
        return 40000 + Int(UInt64(digest.prefix(8), radix: 16)! % 10000)
    }

    /// Nom de PVC : celui du volume de la presse, sans le préfixe du projet et de la branche.
    static func claimName(_ volume: String, project: String, branch: String) -> String {
        let prefix = "origami-\(PressPlan.dns(project))-\(PressPlan.dns(branch))-"
        return volume.hasPrefix(prefix) ? String(volume.dropFirst(prefix.count)) : volume
    }

    /// « 80/tcp » → 80 (TCP seulement).
    static func port(_ key: String) -> Int? {
        let parts = key.split(separator: "/")
        guard parts.count == 1 || parts[1] == "tcp" else { return nil }
        return Int(parts[0])
    }

    static func service(_ metadata: JSONValue, name: String, branch: String, type: String, ports: [(Int, Int)]) -> JSONValue {
        .object([
            "apiVersion": .string("v1"), "kind": .string("Service"), "metadata": metadata,
            "spec": .object([
                "type": .string(type),
                "selector": .object([serviceLabel: .string(name), branchLabel: .string(PressPlan.dns(branch))]),
                "ports": .array(ports.map { .object(["name": .string("p\($0.0)"), "port": .number(Double($0.0)),
                                                     "targetPort": .number(Double($0.1)), "protocol": .string("TCP")]) }),
            ]),
        ])
    }

    /// Healthcheck Docker → sonde de disponibilité.
    static func probe(_ healthcheck: JSONValue?) -> JSONValue? {
        guard let check = healthcheck?.objectValue, let test = check["Test"]?.arrayValue?.compactMap(\.stringValue), let mode = test.first
        else { return nil }
        let command: [String]
        switch mode {
        case "CMD": command = Array(test.dropFirst())
        case "CMD-SHELL": command = ["sh", "-c", test.dropFirst().joined(separator: " ")]
        default: return nil
        }
        guard !command.isEmpty else { return nil }
        func seconds(_ key: String, _ fallback: Int) -> JSONValue {
            .number(Double(max(1, check[key]?.numberValue.map { Int($0 / 1e9) } ?? fallback)))
        }
        return .object([
            "exec": .object(["command": .array(command.map(JSONValue.string))]),
            "periodSeconds": seconds("Interval", 10),
            "timeoutSeconds": seconds("Timeout", 5),
            "failureThreshold": .number(check["Retries"]?.numberValue ?? 3),
        ])
    }

    // MARK: Déploiement

    /// Construit les images, applique les objets, retire ceux que la configuration n'a plus.
    @discardableResult
    public func up(_ tessellation: Tessellation, sheetID: UUID, log: @Sendable (String) -> Void = { _ in }) async throws -> [String] {
        for build in tessellation.builds {
            log("construction de \(build.facetName)")
            do {
                _ = try await vat.provide(build, labels: PressPlan.labels(sheet: sheetID), engine: engine)
            } catch {
                throw BuildFailure(service: build.facetName, message: Trial.scrub(error.localizedDescription, values: build.secretValues))
            }
        }
        var applied: [String] = []
        var wanted: [String: Set<String>] = [:]
        for object in tessellation.objects {
            try await cluster.apply(object)
            let fields = object.objectValue ?? [:]
            let kind = fields["kind"]?.stringValue ?? ""
            let name = fields["metadata"]?.objectValue?["name"]?.stringValue ?? ""
            wanted["\(fields["apiVersion"]?.stringValue ?? "")|\(kind)", default: []].insert(name)
            if kind != "Namespace" { applied.append("\(kind.lowercased())/\(name)") }
        }
        // Objets d'une version précédente que la configuration n'a plus (service retiré, renommé…).
        let selector = Self.managedBy.map { "\($0.key)=\($0.value)" }.joined()
        for (apiVersion, kind) in [("apps/v1", "Deployment"), ("batch/v1", "Job"), ("v1", "Service"), ("v1", "Secret"),
                                   ("v1", "PersistentVolumeClaim")] {
            let keep = wanted["\(apiVersion)|\(kind)"] ?? []
            for item in try await cluster.list(apiVersion: apiVersion, kind: kind, namespace: tessellation.namespace, labelSelector: selector) {
                guard let name = item.objectValue?["metadata"]?.objectValue?["name"]?.stringValue, !keep.contains(name) else { continue }
                try await cluster.delete(apiVersion: apiVersion, kind: kind, namespace: tessellation.namespace, name: name)
            }
        }
        return applied
    }

    /// Bacs à sable du cluster : namespace → (projet, branche).
    public func sandboxes() async throws -> [(namespace: String, project: String, branch: String)] {
        try await cluster.list(apiVersion: "v1", kind: "Namespace", namespace: "", labelSelector: Self.sandboxLabel).compactMap { item in
            guard let metadata = item.objectValue?["metadata"]?.objectValue, let name = metadata["name"]?.stringValue else { return nil }
            let labels = metadata["labels"]?.objectValue ?? [:]
            return (name, labels[Self.projectLabel]?.stringValue ?? "?", labels[Self.branchLabel]?.stringValue ?? "?")
        }.sorted { $0.namespace < $1.namespace }
    }

    /// Retire la branche du cluster : son namespace et tout ce qu'il contient (données des PVC comprises).
    public func down(namespace: String) async throws {
        try await cluster.delete(apiVersion: "v1", kind: "Namespace", namespace: nil, name: namespace)
    }

    /// État des services d'une branche : prêts / voulus, d'après les Deployments et les Jobs.
    public func status(namespace: String) async throws -> [(service: String, ready: Bool, detail: String)] {
        let selector = Self.managedBy.map { "\($0.key)=\($0.value)" }.joined()
        var result: [(String, Bool, String)] = []
        for item in try await cluster.list(apiVersion: "apps/v1", kind: "Deployment", namespace: namespace, labelSelector: selector) {
            let name = item.objectValue?["metadata"]?.objectValue?["name"]?.stringValue ?? "?"
            let status = item.objectValue?["status"]?.objectValue ?? [:]
            let ready = Int(status["readyReplicas"]?.numberValue ?? 0)
            result.append((name, ready >= 1, ready >= 1 ? "prêt" : "en démarrage"))
        }
        for item in try await cluster.list(apiVersion: "batch/v1", kind: "Job", namespace: namespace, labelSelector: selector) {
            let name = item.objectValue?["metadata"]?.objectValue?["name"]?.stringValue ?? "?"
            let status = item.objectValue?["status"]?.objectValue ?? [:]
            let succeeded = Int(status["succeeded"]?.numberValue ?? 0) > 0
            let failed = Int(status["failed"]?.numberValue ?? 0)
            result.append((name, succeeded, succeeded ? "terminé" : failed > 0 ? "\(failed) échec(s)" : "en cours"))
        }
        return result.sorted { $0.0 < $1.0 }
    }
}
