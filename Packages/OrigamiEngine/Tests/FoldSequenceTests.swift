import Foundation
import Testing
@testable import OrigamiEngine

@Test func servicesSeenRunningWithoutCallsAreDeferred() {
    let api = FoldSequence.Service(sheet: "s", name: "api"), admin = FoldSequence.Service(sheet: "s", name: "admin")
    var ledger = FoldSequence()
    let start = Date()
    for minute in 0..<6 {
        ledger.record(running: [api, admin], called: [api], interval: 60, at: start.addingTimeInterval(Double(minute) * 60))
    }
    #expect(ledger.idle(sheet: "s", now: start.addingTimeInterval(360)) == ["admin"])
    // Trop peu observé : rien n'est différé.
    var fresh = FoldSequence()
    fresh.record(running: [admin], called: [], interval: 60)
    #expect(fresh.idle(sheet: "s").isEmpty)
    // Un appel trop ancien ne compte plus.
    #expect(ledger.idle(sheet: "s", now: start.addingTimeInterval(8 * 24 * 3600)) == ["admin", "api"])
}

@Test func callsAreReadFromConnectionsBetweenServices() {
    let api = FoldSequence.Service(sheet: "s", name: "api"), db = FoldSequence.Service(sheet: "s", name: "db")
    let services = ["10.0.0.2": api, "10.0.0.3": db]
    let flows = [
        TrafficFlow(src: "10.0.0.2", dst: "10.0.0.3", sport: 40000, dport: 5432, bytes: 10),   // api → db
        TrafficFlow(src: "10.0.0.1", dst: "10.0.0.2", sport: 40001, dport: 3000, bytes: 10),   // Mac (passerelle) → api
    ]
    #expect(FoldSequence.called(flows, services: services) == [api, db])
}

@Test func theLedgerRoundTrips() throws {
    var ledger = FoldSequence()
    ledger.record(running: [.init(sheet: "s", name: "api")], called: [], interval: 30, at: Date(timeIntervalSince1970: 1_800_000_000))
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("origami-sequence-\(UUID().uuidString).json")
    try ledger.save(to: url)
    #expect(FoldSequence.load(from: url) == ledger)
}
