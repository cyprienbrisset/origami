import Foundation
import Testing
@testable import OrigamiVirtualization

@Test func theWorkshopSleepsOnlyWithoutRecentOrOpenConnections() {
    let slumber = Slumber()
    let now = Date()
    #expect(!slumber.isIdle(for: 60, now: now))
    #expect(slumber.isIdle(for: 60, now: now.addingTimeInterval(61)))
    slumber.begin()
    // Une connexion ouverte (docker events, port publié) garde l'atelier éveillé, quel que soit le délai.
    #expect(!slumber.isIdle(for: 60, now: now.addingTimeInterval(3600)))
    slumber.end()
    #expect(!slumber.isIdle(for: 60, now: Date()))
    #expect(slumber.isIdle(for: 60, now: Date().addingTimeInterval(61)))
}

@Test func theEngineTalkingToItselfIsNotActivity() throws {
    var pair: [Int32] = [0, 0]
    #expect(socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0)
    defer { close(pair[0]); close(pair[1]) }
    // Les deux bouts appartiennent à ce processus : comme les tâches de fond du moteur.
    #expect(!Slumber.isExternal(pair[0]))
}

@Test func publishedStateRoundTrips() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("origami-slumber-\(UUID().uuidString)/workshop.json")
    let state = Slumber.Published(paused: true, since: Date(timeIntervalSince1970: 1_800_000_000))
    Slumber.publish(state, to: url)
    #expect(Slumber.read(from: url) == state)
}

@Test func workshopSleepDefaultsAndBounds() throws {
    let folding = try JSONDecoder().decode(DeepFolding.self, from: Data("{}".utf8))
    #expect(folding.sleepWorkshopAfterMinutes == 10)
    var long = folding
    long.sleepWorkshopAfterMinutes = 5000
    #expect(long.problems.contains("sleepWorkshopAfterMinutes : 0 à 1440"))
}
