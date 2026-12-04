import Foundation
import Observation
import OrigamiDomain
import OrigamiEngine
import OrigamiPress

/// Appels en direct entre les services d'un projet : toutes les 2 s, les connexions TCP de la VM
/// (agent invité, `traffic flows`), rapportées aux conteneurs du projet par leur adresse IP.
@MainActor
@Observable
final class TrafficWatch {
    /// Préférence (Réglages › Général, bouton du schéma) : sans elle, rien n'est relevé ni animé.
    static let enabledKey = "liveTraffic"

    /// Activité de chaque liaison (appelant → appelé), en identifiants de nœuds du schéma.
    private(set) var activity: [TrafficMeter.Link: TrafficMeter.Activity] = [:]
    @ObservationIgnored private var meter = TrafficMeter()

    /// Relève tant que la tâche vit (le schéma est affiché).
    func run(desk: EngineDesk, sheet: Sheet, pattern: CreasePattern) async {
        meter = TrafficMeter()
        activity = [:]
        guard UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool ?? true else { return }
        var addresses: [String: String] = [:]
        var mapped = Date.distantPast
        var mappedContainers: Set<String> = []
        while !Task.isCancelled {
            if let guest = SocketWorkshopDesk.standard(), let engine = desk.engine {
                // Adresses des conteneurs : refaites quand les conteneurs changent, au plus toutes les 10 s sinon.
                let containers = desk.containers.filter { $0.labels["dev.origami.sheet"] == sheet.id.uuidString && $0.isRunning }
                let ids = Set(containers.map(\.id))
                if ids != mappedContainers || Date().timeIntervalSince(mapped) > 10 {
                    addresses = await Self.addresses(of: containers, pattern: pattern, engine: engine)
                    mapped = Date()
                    mappedContainers = ids
                }
                if let flows = try? await guest.trafficFlows() {
                    activity = meter.record(flows, nodes: addresses, at: Date())
                }
            }
            try? await Task.sleep(for: .seconds(2))
        }
    }

    /// Adresse IP → nœud du schéma (`container/<service>`), pour les conteneurs du projet.
    static func addresses(of containers: [Container], pattern: CreasePattern, engine: any ContainerEngine) async -> [String: String] {
        let names = Dictionary(uniqueKeysWithValues: pattern.facets.filter { $0.kind == .container }.map { ($0.id.uuidString, $0.name) })
        var result: [String: String] = [:]
        for container in containers {
            guard let facet = container.labels[PressPlan.facetLabel], let name = names[facet],
                  let networks = (try? await engine.inspect(container: container.id))?
                    .objectValue?["NetworkSettings"]?.objectValue?["Networks"]?.objectValue else { continue }
            for network in networks.values {
                if let address = network.objectValue?["IPAddress"]?.stringValue, !address.isEmpty {
                    result[address] = "container/\(name)"
                }
            }
        }
        return result
    }
}
