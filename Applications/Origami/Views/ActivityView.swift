import OrigamiDomain
import SwiftUI

/// Vue « Activité » d'un projet : le journal d'audit (qui a fait quoi, quand), humains et agents IA,
/// avec la vérification de la chaîne (chaque évènement scelle le précédent par SHA-256).
struct ActivityView: View {
    @Environment(FoldingTable.self) private var table

    enum Who: String, CaseIterable, Identifiable {
        case all = "Tout"
        case agents = "Agents IA"
        case people = "Personnes"
        var id: String { rawValue }
    }

    @State private var who: Who = .all
    @State private var search = ""
    /// Journal et vérification de la chaîne (tous projets, SHA-256 de chaque évènement) : relus quand
    /// le catalogue change, pas à chaque frappe dans la recherche.
    @State private var journal: [AuditEvent] = []
    @State private var intact: Bool?

    private struct JournalKey: Equatable {
        let sheet: UUID?
        let revision: Int
    }

    var body: some View {
        let events = filtered(journal)
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Picker("", selection: $who) {
                    ForEach(Who.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 260)
                TextField("", text: $search, prompt: Text("rechercher (action, auteur, branche…)"))
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 280)
                Spacer()
                ChainBadge(intact: intact)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            Divider()
            if events.isEmpty {
                EmptyState(title: "Aucune activité", message: search.isEmpty && who == .all
                           ? "Les actions sur ce projet (commits, branches, fusions, instantanés…) apparaîtront ici."
                           : "Aucun évènement ne correspond à ce filtre.")
            } else {
                List {
                    ForEach(days(events), id: \.day) { group in
                        Section(Self.dayTitle(group.day)) {
                            ForEach(group.events, id: \.sequence) { event in
                                ActivityRow(event: event, branches: branchNames)
                            }
                        }
                    }
                }
                .scrollContentBackground(.hidden)
            }
        }
        .background(Kami.board)
        .onChange(of: JournalKey(sheet: table.selectedSheet?.id, revision: table.revision), initial: true) {
            journal = table.auditEvents
            intact = table.auditChainIntact
        }
    }

    private var branchNames: [String: String] {
        guard let sheet = table.selectedSheet else { return [:] }
        return Dictionary(table.flaps(of: sheet).map { ($0.id.uuidString, $0.name) }, uniquingKeysWith: { first, _ in first })
    }

    private func filtered(_ events: [AuditEvent]) -> [AuditEvent] {
        events.filter { event in
            let agent = event.actor.hasPrefix("agent:")
            switch who {
            case .agents where !agent: return false
            case .people where agent: return false
            default: break
            }
            guard !search.isEmpty else { return true }
            let haystack = ([event.action, ActivityRow.title(of: event.action), event.actor] + event.details.values).joined(separator: " ")
            return haystack.localizedCaseInsensitiveContains(search)
        }
        .sorted { $0.sequence > $1.sequence }
    }

    /// « Mardi 1 décembre 2026 » : seule la première lettre en capitale (règle française).
    static func dayTitle(_ day: Date) -> String {
        let text = day.formatted(date: .complete, time: .omitted)
        return text.prefix(1).uppercased() + text.dropFirst()
    }

    private func days(_ events: [AuditEvent]) -> [(day: Date, events: [AuditEvent])] {
        let calendar = Calendar.current
        let grouped = Dictionary(grouping: events) { calendar.startOfDay(for: $0.createdAt) }
        return grouped.keys.sorted(by: >).map { ($0, grouped[$0]!) }
    }
}

private struct ChainBadge: View {
    let intact: Bool?

    var body: some View {
        switch intact {
        case true?:
            Label("Chaîne d'audit intègre", systemImage: "checkmark.seal.fill")
                .font(Kami.font(12, .semibold))
                .foregroundStyle(Kami.paper(1).face)
                .help("Chaque évènement scelle le précédent (SHA-256) : aucune entrée n'a été modifiée ni retirée.")
        case false?:
            Label("Chaîne d'audit altérée", systemImage: "exclamationmark.octagon.fill")
                .font(Kami.font(12, .semibold))
                .foregroundStyle(Kami.removed)
                .help("Une entrée du journal a été modifiée ou retirée hors d'Origami.")
        case nil:
            EmptyView()
        }
    }
}

private struct ActivityRow: View {
    let event: AuditEvent
    let branches: [String: String]

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Text(event.createdAt.formatted(date: .omitted, time: .shortened))
                .font(Kami.mono(11.5))
                .foregroundStyle(Kami.inkFaint)
                .frame(width: 44, alignment: .leading)
            Image(systemName: Self.symbol(of: event.action))
                .font(.system(size: 12))
                .foregroundStyle(Kami.kin)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(Self.title(of: event.action)).font(Kami.font(13, .semibold))
                    Actor(name: event.actor)
                }
                if !shownDetails.isEmpty {
                    Text(shownDetails.map { "\($0.key) \($0.value)" }.joined(separator: " · "))
                        .font(Kami.font(11.5))
                        .foregroundStyle(Kami.inkSoft)
                        .lineLimit(2)
                        .textSelection(.enabled)
                }
            }
            Spacer()
            Text(verbatim: "#\(event.sequence)").font(Kami.mono(10.5)).foregroundStyle(Kami.inkFaint)
        }
        .padding(.vertical, 3)
    }

    /// Détails lisibles : identifiants de branche remplacés par leur nom, empreintes raccourcies.
    private var shownDetails: [(key: String, value: String)] {
        event.details.sorted { $0.key < $1.key }.map { key, value in
            var shown = branches[value] ?? value
            if shown.count > 40, !shown.contains(" ") { shown = String(shown.prefix(12)) + "…" }
            return (Self.detailLabel(key), shown)
        }
    }

    static func title(of action: String) -> String {
        if action.hasPrefix("crease.") { return "Commit (\(action.dropFirst("crease.".count)))" }
        return [
            "sheet.create": "Projet créé",
            "branch.create": "Branche créée",
            "branch.delete": "Branche supprimée",
            "branch.rename": "Branche renommée",
            "branch.checkout": "Branche activée",
            "tag.create": "Tag posé",
            "request.open": "Demande de fusion ouverte",
            "request.comment": "Commentaire",
            "request.review": "Revue",
            "request.merge": "Demande fusionnée",
            "request.inspect": "Essai d'une demande",
            "imprint": "Données figées",
            "imprint.delete": "Instantané supprimé",
            "imprint.restore": "Données restaurées",
            "project.export": "Projet exporté",
            "reams.set": "Dépôts Git liés",
        ][action] ?? action
    }

    static func symbol(of action: String) -> String {
        switch action {
        case let value where value.hasPrefix("crease."): "circle.circle"
        case let value where value.hasPrefix("branch."): "arrow.triangle.branch"
        case let value where value.hasPrefix("request."): "arrow.triangle.pull"
        case let value where value.hasPrefix("imprint"): "camera.aperture"
        case "tag.create": "tag"
        case "project.export": "square.and.arrow.up"
        default: "doc.text"
        }
    }

    static func detailLabel(_ key: String) -> String {
        ["branch": "branche", "flap": "branche", "from": "depuis", "to": "vers", "name": "nom", "message": "message",
         "imprint": "instantané", "volumes": "volumes", "crease": "commit", "number": "n°", "verdict": "avis",
         "source": "source", "target": "cible", "path": "fichier", "kind": "type", "sheet": "projet",
         "request": "demande", "tag": "tag", "actor": "auteur", "reams": "dépôts"][key] ?? key
    }
}

/// Auteur d'une action : un agent IA porte un badge distinct.
private struct Actor: View {
    let name: String

    var body: some View {
        if name.hasPrefix("agent:") {
            Label(String(name.dropFirst("agent:".count)), systemImage: "sparkles")
                .font(Kami.font(11, .semibold))
                .padding(.horizontal, 6).padding(.vertical, 1)
                .foregroundStyle(Kami.kin)
                .background(Kami.kin.opacity(0.14), in: Capsule())
                .help("Action d'un agent IA (serveur MCP)")
        } else {
            Text(name).font(Kami.font(11.5)).foregroundStyle(Kami.inkSoft)
        }
    }
}
