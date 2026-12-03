import Foundation
import OrigamiCore
import Security

/// Le pupitre du cluster Kubernetes de la VM : l'API de k3s, jointe sur localhost par le relais des
/// ports, avec le jeton du compte de service `origami` (donné par l'agent invité). Seule l'autorité
/// de certification du cluster est acceptée. Les objets sont appliqués en « server-side apply ».
public struct ClusterDesk: Sendable {
    public typealias Transport = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    public let server: URL
    let token: String
    let transport: Transport

    public init(server: URL, token: String, transport: @escaping Transport) {
        self.server = server
        self.token = token
        self.transport = transport
    }

    /// Pupitre du cluster du moteur en marche (Kubernetes activé et prêt).
    public static func standard(desk: any WorkshopDesk) async throws -> ClusterDesk {
        let access = try await desk.call(["kube", "token"]).objectValue ?? [:]
        guard let token = access["token"]?.stringValue, let authority = access["ca"]?.stringValue,
              let server = access["server"]?.stringValue.flatMap(URL.init(string:)) else {
            throw WorkshopDeskError.malformed
        }
        let trust = try AuthorityTrust(pem: authority)
        let session = URLSession(configuration: .ephemeral, delegate: trust, delegateQueue: nil)
        return ClusterDesk(server: server, token: token) { request in try await session.data(for: request) }
    }

    // MARK: Objets

    /// Applique un objet (server-side apply, gestionnaire « origami », conflits forcés).
    public func apply(_ object: JSONValue) async throws {
        let path = try Self.path(of: object)
        _ = try await send("PATCH", path + "?fieldManager=origami&force=true", body: object,
                           contentType: "application/apply-patch+yaml")
    }

    /// Objets d'un type dans un namespace, filtrés par étiquettes (`origami.dev/branch=…`).
    public func list(apiVersion: String, kind: String, namespace: String, labelSelector: String) async throws -> [JSONValue] {
        let base = try Self.collection(apiVersion: apiVersion, kind: kind, namespace: namespace)
        let query = labelSelector.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed.subtracting(CharacterSet(charactersIn: "&=+,"))) ?? labelSelector
        let data = try await send("GET", base + "?labelSelector=" + query)
        let list = try JSONDecoder().decode(JSONValue.self, from: data)
        return list.objectValue?["items"]?.arrayValue ?? []
    }

    public func delete(apiVersion: String, kind: String, namespace: String?, name: String) async throws {
        let base = try Self.collection(apiVersion: apiVersion, kind: kind, namespace: namespace)
        // Suppression en arrière-plan : les pods d'un déploiement partent avec lui.
        _ = try await send("DELETE", base + "/" + name + "?propagationPolicy=Background", allowMissing: true)
    }

    public func get(apiVersion: String, kind: String, namespace: String?, name: String) async throws -> JSONValue? {
        let base = try Self.collection(apiVersion: apiVersion, kind: kind, namespace: namespace)
        let data = try await send("GET", base + "/" + name, allowMissing: true)
        return data.isEmpty ? nil : try JSONDecoder().decode(JSONValue.self, from: data)
    }

    // MARK: Chemins

    /// Types gérés : ceux que produit `Tessellator` (et leurs équivalents utiles).
    static let resources: [String: (group: String, plural: String, namespaced: Bool)] = [
        "v1/Namespace": ("/api/v1", "namespaces", false),
        "v1/Secret": ("/api/v1", "secrets", true),
        "v1/ConfigMap": ("/api/v1", "configmaps", true),
        "v1/Service": ("/api/v1", "services", true),
        "v1/PersistentVolumeClaim": ("/api/v1", "persistentvolumeclaims", true),
        "v1/Pod": ("/api/v1", "pods", true),
        "apps/v1/Deployment": ("/apis/apps/v1", "deployments", true),
        "apps/v1/StatefulSet": ("/apis/apps/v1", "statefulsets", true),
        "batch/v1/Job": ("/apis/batch/v1", "jobs", true),
    ]

    static func collection(apiVersion: String, kind: String, namespace: String?) throws -> String {
        guard let resource = resources["\(apiVersion)/\(kind)"] else {
            throw OrigamiError.invalidManifest("type Kubernetes non pris en charge : \(apiVersion) \(kind)")
        }
        if resource.namespaced {
            guard let namespace, !namespace.isEmpty else { throw OrigamiError.invalidManifest("\(kind) sans namespace") }
            return "\(resource.group)/namespaces/\(namespace)/\(resource.plural)"
        }
        return "\(resource.group)/\(resource.plural)"
    }

    static func path(of object: JSONValue) throws -> String {
        guard let fields = object.objectValue, let apiVersion = fields["apiVersion"]?.stringValue,
              let kind = fields["kind"]?.stringValue, let metadata = fields["metadata"]?.objectValue,
              let name = metadata["name"]?.stringValue else {
            throw OrigamiError.invalidManifest("objet Kubernetes sans apiVersion, kind ou nom")
        }
        return try collection(apiVersion: apiVersion, kind: kind, namespace: metadata["namespace"]?.stringValue) + "/" + name
    }

    // MARK: Transport

    @discardableResult
    func send(_ method: String, _ path: String, body: JSONValue? = nil, contentType: String = "application/json",
              allowMissing: Bool = false) async throws -> Data {
        guard let url = URL(string: server.absoluteString + path) else { throw OrigamiError.invalidManifest(path) }
        var request = URLRequest(url: url, timeoutInterval: 60)
        request.httpMethod = method
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.httpBody = try CanonicalJSON.encode(body)
            request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await transport(request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if allowMissing, status == 404 { return Data() }
        guard (200..<300).contains(status) else {
            let message = (try? JSONDecoder().decode(JSONValue.self, from: data))?.objectValue?["message"]?.stringValue
                ?? String(decoding: data.prefix(500), as: UTF8.self)
            throw EngineError.api(status, "Kubernetes : \(message)")
        }
        return data
    }
}

/// Confiance limitée à l'autorité de certification du cluster (k3s la crée pour lui seul).
final class AuthorityTrust: NSObject, URLSessionDelegate, Sendable {
    private let anchor: SecCertificate

    init(pem: String) throws {
        let body = pem.components(separatedBy: "\n").filter { !$0.hasPrefix("-----") }.joined()
        guard let der = Data(base64Encoded: body), let certificate = SecCertificateCreateWithData(nil, der as CFData) else {
            throw OrigamiError.invalidManifest("autorité de certification du cluster illisible")
        }
        anchor = certificate
    }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge) async
        -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust else { return (.performDefaultHandling, nil) }
        SecTrustSetAnchorCertificates(trust, [anchor] as CFArray)
        SecTrustSetAnchorCertificatesOnly(trust, true)
        return SecTrustEvaluateWithError(trust, nil) ? (.useCredential, URLCredential(trust: trust)) : (.cancelAuthenticationChallenge, nil)
    }
}
