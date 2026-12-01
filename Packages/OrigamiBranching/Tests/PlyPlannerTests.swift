import Foundation
import OrigamiCore
import OrigamiDomain
import Testing
@testable import OrigamiBranching

/// Une stack type : réseau, base Postgres avec volume, cache Redis, API et worker.
private struct Stack {
    let network = UUID(), volume = UUID(), postgres = UUID(), redis = UUID(), api = UUID(), worker = UUID()

    func pattern(
        api apiImage: String = "api:1.4",
        worker workerImage: String = "worker:1.0",
        postgresSharing: String? = nil,
        redisSharing: String? = nil
    ) -> CreasePattern {
        var postgresSpec: [String: JSONValue] = [
            "image": .string("postgres:17"),
            "mounts": .object(["/var/lib/postgresql/data": .string("volume:pgdata")]),
        ]
        if let postgresSharing { postgresSpec["sharing"] = .string(postgresSharing) }
        var redisSpec: [String: JSONValue] = ["image": .string("redis:7")]
        if let redisSharing { redisSpec["sharing"] = .string(redisSharing) }
        return CreasePattern(kind: .full, facets: [
            Facet(id: network, kind: .network, name: "backend"),
            Facet(id: volume, kind: .volume, name: "pgdata"),
            Facet(id: postgres, kind: .container, name: "postgres", spec: .object(postgresSpec), dependencies: [volume, network]),
            Facet(id: redis, kind: .container, name: "redis", spec: .object(redisSpec), dependencies: [network]),
            Facet(id: api, kind: .container, name: "api", spec: .object(["image": .string(apiImage)]), dependencies: [postgres, redis, network]),
            Facet(id: worker, kind: .container, name: "worker", spec: .object(["image": .string(workerImage)]), dependencies: [api]),
        ])
    }
}

private let main = UUID(), feature = UUID(), qa = UUID()

private func shared(_ plan: PlyPlan, _ facet: UUID) -> Bool {
    plan.plies.filter { $0.facetID == facet }.count == 1 && plan.plies.first { $0.facetID == facet }!.isShared
}

private func instances(_ plan: PlyPlan, _ facet: UUID) -> Int {
    plan.plies.filter { $0.facetID == facet }.count
}

@Test func identicalBranchesRunEverythingOnce() {
    let stack = Stack()
    let plan = PlyPlanner.plan([main: stack.pattern(), feature: stack.pattern(), qa: stack.pattern()])
    #expect(plan.naiveInstances == 18)
    #expect(plan.instances == 6)
    #expect(plan.savedInstances == 12)
    #expect(plan.plies.allSatisfy { $0.flaps.count == 3 })
}

@Test func onlyTheDivergingTopPlyIsDuplicated() {
    let stack = Stack()
    let plan = PlyPlanner.plan([main: stack.pattern(), feature: stack.pattern(api: "api:1.5")])

    // L'API diffère : elle est dupliquée, ainsi que le worker qui en dépend.
    #expect(instances(plan, stack.api) == 2)
    #expect(instances(plan, stack.worker) == 2)
    // Le réseau et le cache sans état sont communs.
    #expect(shared(plan, stack.network))
    #expect(shared(plan, stack.redis))
    // Postgres a des données et ses consommateurs diffèrent : jamais partagé, sinon la branche
    // de travail écrirait dans la base de main. Son volume suit.
    #expect(instances(plan, stack.postgres) == 2)
    #expect(instances(plan, stack.volume) == 2)
    #expect(plan.instances == 10)
}

@Test func statefulServicesCanBeExplicitlyShared() {
    let stack = Stack()
    let plan = PlyPlanner.plan([
        main: stack.pattern(postgresSharing: "shared"),
        feature: stack.pattern(api: "api:1.5", postgresSharing: "shared"),
    ])
    #expect(shared(plan, stack.postgres))
    #expect(shared(plan, stack.volume))
    #expect(instances(plan, stack.api) == 2)
}

@Test func isolatedServicesAreNeverShared() {
    let stack = Stack()
    let plan = PlyPlanner.plan([main: stack.pattern(redisSharing: "isolated"), feature: stack.pattern(redisSharing: "isolated")])
    #expect(instances(plan, stack.redis) == 2)
    #expect(shared(plan, stack.network))
}

@Test func threeBranchesFormNestedPlies() {
    let stack = Stack()
    // main et qa identiques, feature diffère sur le worker seulement.
    let plan = PlyPlanner.plan([
        main: stack.pattern(),
        qa: stack.pattern(),
        feature: stack.pattern(worker: "worker:2.0"),
    ])
    let workers = plan.plies.filter { $0.facetID == stack.worker }.map(\.flaps.count).sorted()
    #expect(workers == [1, 2])
    // Le worker de feature écrit dans Postgres à travers l'API : la base est dupliquée pour feature,
    // donc l'API qui lui parle aussi. main et qa restent communs.
    #expect(plan.plies.filter { $0.facetID == stack.postgres }.map(\.flaps.count).sorted() == [1, 2])
    #expect(plan.plies.filter { $0.facetID == stack.api }.map(\.flaps.count).sorted() == [1, 2])
    #expect(shared(plan, stack.redis))
    #expect(plan.plies(for: feature).count == 6)
}

@Test func indirectConsumersPreventSharingData() {
    // db ← api (identique) ← worker (différent) : la base ne doit pas être partagée,
    // sinon le worker de la branche de travail écrirait dans les données de main via l'API.
    let db = UUID(), api = UUID(), worker = UUID()
    func pattern(_ image: String) -> CreasePattern {
        CreasePattern(kind: .full, facets: [
            Facet(id: db, kind: .container, name: "db", spec: .object(["mounts": .object(["/data": .string("volume:x")])])),
            Facet(id: api, kind: .container, name: "api", spec: .object(["image": .string("api")]), dependencies: [db]),
            Facet(id: worker, kind: .container, name: "worker", spec: .object(["image": .string(image)]), dependencies: [api]),
        ])
    }
    let plan = PlyPlanner.plan([main: pattern("w1"), feature: pattern("w2")])
    #expect(instances(plan, db) == 2)
}

@Test func writableHostMountsAreStateful() {
    func web(_ mount: JSONValue) -> Facet {
        Facet(kind: .container, name: "web", spec: .object(["mounts": .object(["/srv": mount])]))
    }
    #expect(PlyPlanner.isStateful(web(.string("bind:/Users/dev/site"))))
    #expect(!PlyPlanner.isStateful(web(Mount.bind(path: "/Users/dev/site", readOnly: true).jsonValue)))
    // Un chemin qui se termine par « :ro » n'est pas une option : le montage reste modifiable.
    #expect(PlyPlanner.isStateful(web(.string("bind:/Users/dev/site:ro"))))
    #expect(PlyPlanner.isStateful(web(.object(["bind": .string("/Users/dev/x:ro")]))))
}

@Test func plannerTerminatesWithStatefulCycles() {
    // Base et API qui dépendent l'une de l'autre : le raffinement doit converger.
    let db = UUID(), api = UUID()
    func pattern(_ image: String) -> CreasePattern {
        CreasePattern(kind: .full, facets: [
            Facet(id: db, kind: .container, name: "db", spec: .object(["mounts": .object(["/data": .string("volume:x")])]), dependencies: []),
            Facet(id: api, kind: .container, name: "api", spec: .object(["image": .string(image)]), dependencies: [db]),
        ])
    }
    let plan = PlyPlanner.plan([main: pattern("a"), feature: pattern("a"), qa: pattern("b")])
    #expect(plan.plies.filter { $0.facetID == db }.map(\.flaps.count).sorted() == [1, 2])
}

@Test func pinnedVolumeKeepsItsBranchApartEvenWhenIdentical() {
    // feature part d'un instantané de données : configuration identique, données divergentes.
    let stack = Stack()
    let plan = PlyPlanner.plan([main: stack.pattern(), feature: stack.pattern(), qa: stack.pattern()],
                               pinned: [feature: [stack.volume]])
    #expect(instances(plan, stack.volume) == 2)
    #expect(plan.plies.first { $0.facetID == stack.volume && $0.flaps == [feature] } != nil)
    // Postgres monte le volume, l'API et le worker en dépendent : tout le haut est dupliqué pour feature.
    #expect(instances(plan, stack.postgres) == 2)
    #expect(instances(plan, stack.api) == 2)
    // Redis et le réseau ne dépendent pas des données : toujours communs aux trois branches.
    #expect(shared(plan, stack.redis))
    #expect(plan.plies.first { $0.facetID == stack.redis }!.flaps.count == 3)
}
