import Foundation
import OrigamiBranching
import OrigamiCore
import OrigamiDiff
import OrigamiDomain
import OrigamiEngine
import OrigamiGit
import OrigamiMerge

/// Sorties `--json` de la CLI, pour les scripts et les agents. Le format est stable : on peut y
/// ajouter des clés, jamais en retirer ni en changer le sens (voir docs/reference.md).
/// Conventions : clés en camelCase, dates ISO 8601 (UTC), commits désignés par `commit` (8
/// caractères) et `id` (identifiant complet), absence de valeur notée `null`.
enum JSONView {
    /// Écrit une valeur JSON indentée, à clés triées, sur la sortie standard.
    static func print(_ value: JSONValue) throws {
        Swift.print(String(decoding: try CanonicalJSON.prettyEncode(value), as: UTF8.self))
    }

    static func date(_ date: Date) -> JSONValue {
        .string(ISO8601DateFormatter().string(from: date))
    }

    static func short(_ id: UUID) -> String {
        String(id.uuidString.prefix(8)).lowercased()
    }

    static func optional(_ text: String?) -> JSONValue {
        text.map(JSONValue.string) ?? .null
    }

    static func number(_ value: Int) -> JSONValue {
        .number(Double(value))
    }

    // MARK: Objets

    static func crease(_ crease: Crease, branches: [String] = []) -> JSONValue {
        .object([
            "commit": .string(crease.shortID),
            "id": .string(crease.id.uuidString.lowercased()),
            "lineage": .string(crease.lineageID.uuidString.lowercased()),
            "message": .string(crease.message),
            "author": .string(crease.author),
            "kind": .string(crease.kind.rawValue),
            "date": date(crease.createdAt),
            "parents": .array(crease.parentCreaseIDs.map { .string(short($0)) }),
            "branches": .array(branches.sorted().map(JSONValue.string)),
        ])
    }

    static func origin(_ origin: SheetOrigin?) -> JSONValue {
        guard let origin else { return .null }
        return .object(["project": .string(origin.name), "id": .string(origin.sheetID.uuidString.lowercased())])
    }

    static func diagram(_ diagram: FoldDiagram) -> JSONValue {
        .array(diagram.steps.map { step in
            .object([
                "resource": .string("\(step.kind.rawValue)/\(step.name)"),
                "change": .string(step.action.rawValue),
                "renamedFrom": step.isRename ? optional(step.nameBefore) : .null,
                "fields": .array(step.fields.filter { $0.path != .name }.map {
                    .object(["path": .string($0.path.description), "before": $0.before ?? .null, "after": $0.after ?? .null])
                }),
            ])
        })
    }

    static func tears(_ tears: [Tear]) -> JSONValue {
        .array(tears.map {
            .object(["id": .string($0.id), "kind": .string($0.kind.rawValue), "base": $0.base ?? .null,
                     "source": $0.source ?? .null, "target": $0.target ?? .null])
        })
    }

    // MARK: Commandes

    static func projects(_ origamist: Origamist) throws -> JSONValue {
        .array(try origamist.portfolio.sheets().map { sheet in
            .object(["name": .string(sheet.name), "kind": .string(sheet.kind.rawValue),
                     "id": .string(sheet.id.uuidString.lowercased()), "origin": origin(sheet.origin)])
        })
    }

    static func status(_ origamist: Origamist, _ sheet: Sheet) throws -> JSONValue {
        let flap = try origamist.activeFlap(of: sheet)
        return .object([
            "project": .string(sheet.name),
            "kind": .string(sheet.kind.rawValue),
            "origin": origin(sheet.origin),
            "branch": .string(flap.name),
            "protected": .bool(flap.protected),
            "head": crease(try origamist.resolve(flap.name, in: sheet), branches: [flap.name]),
            "resources": number(try origamist.pattern(at: flap.name, in: sheet).facets.count),
        ])
    }

    static func log(_ origamist: Origamist, _ sheet: Sheet, from reference: String) throws -> JSONValue {
        let heads = Dictionary(grouping: try origamist.portfolio.flaps(sheetID: sheet.id), by: \.headCreaseID)
        return .array(try origamist.history(of: reference, in: sheet).map { crease($0, branches: heads[$0.id]?.map(\.name) ?? []) })
    }

    static func branches(_ origamist: Origamist, _ sheet: Sheet) throws -> JSONValue {
        let active = try origamist.activeFlap(of: sheet)
        return .array(try origamist.portfolio.flaps(sheetID: sheet.id).map { flap in
            let head = try origamist.resolve(flap.name, in: sheet)
            return .object([
                "name": .string(flap.name), "active": .bool(flap.id == active.id), "protected": .bool(flap.protected),
                "head": .string(head.shortID), "message": .string(head.message), "date": date(head.createdAt),
            ])
        })
    }

    static func request(_ origamist: Origamist, _ request: InterlockRequest) throws -> [String: JSONValue] {
        let (source, target) = try origamist.flaps(of: request)
        return [
            "number": number(request.number), "title": .string(request.title), "status": .string(request.status.rawValue),
            "source": optional(source?.name), "target": optional(target?.name), "author": .string(request.author),
            "createdAt": date(request.createdAt), "updatedAt": date(request.updatedAt),
            "mergedCommit": request.mergedCreaseID.map { .string(short($0)) } ?? .null,
        ]
    }

    static func requests(_ origamist: Origamist, _ sheet: Sheet, all: Bool) throws -> JSONValue {
        .array(try origamist.requests(in: sheet, status: all ? nil : .open).map { .object(try request(origamist, $0)) })
    }

    static func requestDetail(_ origamist: Origamist, _ sheet: Sheet, number: Int) throws -> JSONValue {
        let request = try origamist.request(number, in: sheet)
        var result = try self.request(origamist, request)
        result["body"] = .string(request.body)
        result["checks"] = .array(origamist.checks(for: request, in: sheet).map {
            .object(["id": .string($0.id), "title": .string($0.title), "status": .string($0.status.rawValue), "detail": .string($0.detail)])
        })
        result["notes"] = .array(try origamist.portfolio.notes(requestID: request.id).map {
            .object(["author": .string($0.author), "body": .string($0.body), "facet": optional($0.facet), "date": date($0.createdAt)])
        })
        result["reviews"] = .array(try origamist.portfolio.reviews(requestID: request.id).map {
            .object(["author": .string($0.author), "verdict": .string($0.verdict.rawValue), "body": .string($0.body), "date": date($0.createdAt)])
        })
        // Changements et conflits n'ont de sens que pour une demande ouverte dont les branches existent.
        result["changes"] = .null
        result["conflicts"] = .null
        if request.status == .open, let target = try origamist.flaps(of: request).target, let plan = try? origamist.plan(of: request, in: sheet) {
            result["changes"] = diagram(Diagrammer.diagram(from: try origamist.pattern(at: target.name, in: sheet), to: plan.result.pattern))
            result["conflicts"] = tears(plan.result.tears)
        }
        return .object(result)
    }

    static func gitState(_ state: GitBridge.State) -> (String, JSONValue) {
        switch state {
        case .inSync: ("inSync", .null)
        case .changed: ("changed", .null)
        case .new: ("new", .null)
        case .noFile: ("noFile", .null)
        case .invalid(let reason): ("invalid", .string(reason))
        }
    }

    static func gitStatus(_ bridge: GitBridge) throws -> JSONValue {
        .object([
            "repository": .string(bridge.repository.root),
            "file": .string(bridge.link.file),
            "branches": .array(try bridge.status().map { entry in
                let (state, reason) = gitState(entry.state)
                return .object([
                    "git": .string(entry.gitBranch), "branch": .string(entry.flap), "state": .string(state), "reason": reason,
                    "commit": entry.commit.map { .object(["sha": .string($0.sha), "subject": .string($0.subject), "author": .string($0.author)]) } ?? .null,
                ])
            }),
        ])
    }

    /// Plis des branches en marche : `names` donne le nom de chaque branche.
    /// Coût des branches d'un projet (pliage profond, M6), d'après `~/.origami/run/branches.json`.
    /// `marginalBytes` : mémoire des plis propres (libérée si la branche s'arrête) ;
    /// `sharedBytes` : part des plis communs ; `state` : `active` ou `endormie`.
    static func costs(_ ledger: FlapLedger?, sheet: UUID, names: [UUID: String]) -> JSONValue {
        guard let ledger else { return .null }
        let bytes = { (value: Int64) in JSONValue.number(Double(value)) }
        let branches = ledger.flaps.filter { $0.sheet == sheet }
            .map { cost in (names[cost.flap] ?? short(cost.flap), cost) }
            .sorted { $0.0 < $1.0 }
            .map { name, cost in
                JSONValue.object([
                    "branch": .string(name), "state": .string(cost.state.rawValue),
                    "marginalBytes": bytes(cost.marginalBytes), "ownBytes": bytes(cost.ownBytes), "sharedBytes": bytes(cost.sharedBytes),
                    "attributedBytes": bytes(cost.attributedBytes), "swappedBytes": bytes(cost.swappedBytes),
                    "ksmMergedBytes": bytes(cost.ksmMergedBytes), "cpuPercent": .number((cost.cpuPercent * 10).rounded() / 10),
                    "ownContainers": number(cost.ownContainers), "sharedContainers": number(cost.sharedContainers),
                ])
            }
        var balloon = JSONValue.null
        if let target = ledger.balloonTargetBytes, let configured = ledger.configuredBytes {
            balloon = .object(["targetBytes": .number(Double(target)), "configuredBytes": .number(Double(configured)),
                               "returnedBytes": .number(Double(configured - min(target, configured)))])
        }
        return .object([
            "sampledAt": ledger.sampledAt.map(date) ?? .null,
            "branches": .array(branches),
            "ksm": ledger.ksm.map { .object(["pagesToScan": number($0.pagesToScan), "sleepMillisecs": number($0.sleepMillisecs),
                                            "sharingPages": .number(Double(ledger.ksmSharingPages ?? 0))]) } ?? .null,
            "zram": ledger.zram.map { .object(["enabled": .bool($0.enabled), "algorithm": .string($0.algorithm),
                                              "originalBytes": .number(Double($0.originalBytes)),
                                              "compressedBytes": .number(Double($0.compressedBytes)),
                                              "memoryUsedBytes": .number(Double($0.memoryUsedBytes))]) } ?? .null,
            "balloon": balloon,
            "lastWakeMilliseconds": ledger.lastWakeMilliseconds.map(JSONValue.number) ?? .null,
        ])
    }

    static func plies(_ plan: PlyPlan, names: [UUID: String], memory: (used: Int64, total: Int64, merged: Int64)?,
                      costs: JSONValue = .null) -> JSONValue {
        let containers = plan.plies.filter { $0.kind == .container }
        let services = containers.reduce(0) { $0 + $1.flaps.count }
        return .object([
            "running": .array(Set(names.values).sorted().map(JSONValue.string)),
            "plies": .array(containers.map { ply in
                .object(["service": .string(ply.facetName), "shared": .bool(ply.isShared),
                         "branches": .array(ply.flaps.compactMap { names[$0] }.sorted().map(JSONValue.string))])
            }),
            "containers": number(containers.count),
            "services": number(services),
            "sharedServices": number(services - containers.count),
            "memory": memory.map { .object(["usedBytes": .number(Double($0.used)), "totalBytes": .number(Double($0.total)),
                                            "mergedBytes": .number(Double($0.merged))]) } ?? .null,
            "costs": costs,
        ])
    }
}
