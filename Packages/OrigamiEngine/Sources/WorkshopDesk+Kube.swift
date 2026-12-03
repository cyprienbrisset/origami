import Foundation
import OrigamiCore

/// État de Kubernetes dans la VM.
public struct KubeState: Sendable, Equatable {
    public var enabled = false
    public var ready = false
    public var version: String?
    public init() {}
}

extension WorkshopDesk {
    public func kubeState() async throws -> KubeState {
        let object = try await call(["kube", "status"]).objectValue ?? [:]
        var state = KubeState()
        state.enabled = object["enabled"] == .bool(true)
        state.ready = object["ready"] == .bool(true)
        state.version = object["version"]?.stringValue
        return state
    }

    /// Configuration kubectl écrite par k3s (contient les identifiants d'administration du cluster).
    public func kubeconfig() async throws -> String {
        guard let text = try await call(["kube", "config"]).objectValue?["kubeconfig"]?.stringValue else {
            throw WorkshopDeskError.malformed
        }
        return text
    }

    /// Ports de Kubernetes à relayer sur localhost (API, services LoadBalancer).
    public func kubePorts() async throws -> Set<Int> {
        Set((try await call(["kube", "ports"]).arrayValue ?? []).compactMap { $0.numberValue.map { Int($0) } })
    }
}
