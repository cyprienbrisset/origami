import Foundation
import Testing
@testable import OrigamiEngine

@Test func trafficRatesComeFromSuccessiveSamples() {
    var meter = TrafficMeter()
    let nodes = ["172.20.0.5": "container/api", "172.20.0.3": "container/db"]
    let start = Date(timeIntervalSinceReferenceDate: 0)
    let first = [TrafficFlow(src: "172.20.0.5", dst: "172.20.0.3", sport: 40112, dport: 5432, bytes: 10_000, state: "ESTABLISHED")]
    // Premier relevé : rien à comparer, aucun débit inventé.
    let link = TrafficMeter.Link(from: "container/api", to: "container/db")
    #expect(meter.record(first, nodes: nodes, at: start)[link]?.bytesPerSecond == 0)
    let second = first.map { flow -> TrafficFlow in var flow = flow; flow.bytes = 14_000; return flow }
        + [TrafficFlow(src: "172.20.0.5", dst: "172.20.0.3", sport: 40113, dport: 5432, bytes: 1_000, state: "ESTABLISHED"),
           TrafficFlow(src: "10.0.0.9", dst: "172.20.0.3", sport: 1, dport: 5432, bytes: 99, state: "ESTABLISHED")]
    let activity = meter.record(second, nodes: nodes, at: start.addingTimeInterval(2))
    #expect(activity[link] == TrafficMeter.Activity(bytesPerSecond: 2_500, connections: 2, opened: 1))
    // Adresse inconnue (hors des conteneurs du projet) : ignorée.
    #expect(activity.count == 1)
}
