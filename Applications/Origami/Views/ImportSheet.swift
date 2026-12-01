import OrigamiBranching
import OrigamiCore
import OrigamiDomain
import OrigamiEngine
import OrigamiPrecrease
import OrigamiPrefold
import OrigamiPress
import SwiftUI

// MARK: - Session d'import

/// Un import depuis GitHub, du choix des dépôts au projet créé : préparation (clonage), analyse
/// de l'architecture, retouches de l'utilisateur, création puis démarrage éventuel.
@MainActor
@Observable
final class ImportSession {
    enum Phase: Equatable {
        case entering
        case analyzing
        case review
        case applying
        case done
        case failed(String)
    }

    var project = ""
    var addresses: [String] = []
    var draft = ""
    var start = true
    private(set) var phase: Phase = .entering
    private(set) var log: [String] = []
    private(set) var stocks: [PaperStock] = []
    private(set) var precrease: Precrease?
    private(set) var outcome: ImportOutcome?
    var edits = PrecreaseEdits()
    var secrets: [String: String] = [:]
    /// Accord explicite pour les dossiers du Mac montés par les services importés.
    var allowHostMounts = false

    var canAnalyze: Bool {
        !addresses.isEmpty && Naming.isValidResourceName(project) && phase != .analyzing
    }

    func addDraft() {
        let address = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !address.isEmpty, !addresses.contains(address) else { return }
        addresses.append(address)
        draft = ""
        if project.isEmpty {
            // Nom de projet proposé à partir du premier dépôt : acme/shop-api → shop-api.
            let last = address.split(separator: "/").last.map(String.init) ?? address
            project = last.replacingOccurrences(of: ".git", with: "").lowercased()
        }
    }

    func analyze() async {
        phase = .analyzing
        log = []
        do {
            let stocks = try await Prefolder.prepare(addresses: addresses, project: project) { step in
                Task { @MainActor in self.log.append(step.description) }
            }
            self.stocks = stocks
            let analysis = try Precreaser.analyze(stocks)
            precrease = analysis
            // Comme Compose : les services à profil sont proposés mais décochés.
            edits = analysis.defaultEdits()
            secrets = [:]
            allowHostMounts = false
            phase = .review
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    func apply(origamist: Origamist, engine: (any ContainerEngine)?) async {
        guard let precrease else { return }
        phase = .applying
        log = []
        // Le catalogue (SQLite, ouvert en mode sérialisé) n'est pas touché par l'app pendant l'import :
        // elle ne le relit qu'à la fin. On peut donc le confier à la tâche d'import.
        nonisolated(unsafe) let prefolder = Prefolder(origamist: origamist)
        do {
            outcome = try await prefolder.apply(
                precrease, stocks: stocks, edits: edits, project: project,
                secrets: secrets.filter { !$0.value.isEmpty }, secretStore: KeychainSecretStore(),
                start: start && engine != nil, allowHostMounts: allowHostMounts, engine: engine
            ) { step in
                Task { @MainActor in self.log.append(step.description) }
            }
            phase = .done
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    func back() { phase = precrease == nil ? .entering : .review }
}

// MARK: - Feuille

/// « Importer depuis GitHub » : un monorepo ou plusieurs dépôts ; Origami lit les fichiers
/// compose et les Dockerfile, propose une configuration, l'utilisateur la retouche, puis déploie.
struct ImportSheet: View {
    @Environment(FoldingTable.self) private var table
    @Environment(EngineDesk.self) private var desk
    @Environment(\.dismiss) private var dismiss
    @State private var session = ImportSession()

    var body: some View {
        HStack(spacing: 0) {
            sources
                .frame(width: 320)
                .background(Kami.board)
            Divider()
            Group {
                switch session.phase {
                case .entering: intro
                case .analyzing, .applying: progress
                case .review: if let precrease = session.precrease { ReviewView(session: session, precrease: precrease) }
                case .done: done
                case .failed(let message): failure(message)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Kami.sheet)
        }
        .frame(width: 940, height: 640)
    }

    // MARK: Colonne de gauche : les dépôts

    private var sources: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Importer depuis GitHub").font(Kami.mincho(22, bold: true))
            Text("Un monorepo ou plusieurs dépôts. Origami lit les fichiers compose et les Dockerfile pour comprendre l'architecture, puis déploie le nécessaire.")
                .font(.system(size: 12.5))
                .foregroundStyle(Kami.inkSoft)
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 6) {
                FieldLabel(text: "Nom du projet")
                TextField("", text: $session.project, prompt: Text("shop"))
                    .textFieldStyle(PaperFieldStyle())
                    .disabled(session.phase != .entering)
            }
            VStack(alignment: .leading, spacing: 6) {
                FieldLabel(text: "Dépôts")
                ForEach(Array(session.addresses.enumerated()), id: \.offset) { index, address in
                    HStack(spacing: 8) {
                        RoundedRectangle(cornerRadius: 1.5).fill(Kami.paper(index).face).frame(width: 8, height: 8)
                        Text(address).font(Kami.mono(12)).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        if session.phase == .entering {
                            Button { session.addresses.remove(at: index) } label: { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)) }
                                .buttonStyle(.plain)
                                .foregroundStyle(Kami.inkFaint)
                                .accessibilityLabel("Retirer \(address)")
                        }
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 34)
                    .background(Kami.sheet, in: RoundedRectangle(cornerRadius: 6))
                }
                if session.phase == .entering {
                    TextField("", text: $session.draft, prompt: Text("owner/repo, URL ou dossier local"))
                        .textFieldStyle(PaperFieldStyle())
                        .onSubmit { session.addDraft() }
                    Button("Ajouter") { session.addDraft() }
                        .buttonStyle(PaperButtonStyle())
                        .disabled(session.draft.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            Spacer()
            Toggle("Démarrer après l'import", isOn: $session.start)
                .toggleStyle(.checkbox)
                .font(.system(size: 12.5))
                .disabled(desk.engine == nil)
                .help(desk.engine == nil ? "Le moteur est arrêté : le projet sera créé sans démarrer" : "Construire les images et démarrer main")
            Text("Clonés dans ~/Origami/\(session.project.isEmpty ? "<projet>" : session.project). Dépôts privés : vos identifiants git.")
                .font(.system(size: 11))
                .foregroundStyle(Kami.inkFaint)
        }
        .padding(24)
    }

    // MARK: Colonne de droite selon l'étape

    private var intro: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Ce qu'Origami va faire").font(Kami.mincho(17, bold: true))
            ForEach(Array([
                "Cloner chaque dépôt (ou utiliser un dossier local).",
                "Lire les fichiers compose et les Dockerfile, y compris dans les sous-dossiers d'un monorepo.",
                "Proposer une configuration : services, ports, dépendances, volumes, secrets à renseigner.",
                "Vous laisser la retoucher, puis créer le projet, construire les images et démarrer.",
            ].enumerated()), id: \.offset) { index, step in
                HStack(alignment: .top, spacing: 10) {
                    Text("\(index + 1)").font(Kami.mincho(15, bold: true)).foregroundStyle(Kami.kin).frame(width: 18)
                    Text(step).font(.system(size: 13)).foregroundStyle(Kami.inkSoft)
                }
            }
            Spacer()
            HStack {
                Button("Annuler") { dismiss() }.buttonStyle(PaperButtonStyle())
                Spacer()
                Button("Analyser") { Task { await session.analyze() } }
                    .buttonStyle(PaperButtonStyle(prominence: .filled(Kami.kinPaper)))
                    .disabled(!session.canAnalyze)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(26)
    }

    private var progress: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text(session.phase == .analyzing ? "Analyse des dépôts…" : "Création du projet…").font(Kami.mincho(17, bold: true))
            }
            ForEach(Array(session.log.enumerated()), id: \.offset) { _, line in
                Text(line).font(Kami.mono(11.5)).foregroundStyle(Kami.inkSoft)
            }
            Spacer()
        }
        .padding(26)
    }

    private var done: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let outcome = session.outcome {
                HStack(spacing: 10) {
                    Hanko(glyph: "成", size: 30, tilt: -7, filled: true)
                    Text("Projet \(outcome.project) créé").font(Kami.mincho(20, bold: true))
                }
                Text("\(outcome.services.count) services depuis \(outcome.repositories.count) dépôt\(outcome.repositories.count > 1 ? "s" : ""), commit \(outcome.commit).")
                    .font(.system(size: 13))
                    .foregroundStyle(Kami.inkSoft)
                if outcome.started {
                    Label("Images construites et main démarrée", systemImage: "checkmark").foregroundStyle(Kami.added)
                }
                if !outcome.missingSecrets.isEmpty {
                    Text("Secrets encore à renseigner avant de démarrer : \(outcome.missingSecrets.joined(separator: ", "))")
                        .font(.system(size: 12.5))
                        .foregroundStyle(Kami.kin)
                }
                ForEach(outcome.buildErrors.sorted(by: { $0.key < $1.key }), id: \.key) { service, message in
                    Text("\(service) : \(message)").font(Kami.mono(11.5)).foregroundStyle(Kami.removed).lineLimit(3)
                }
                ForEach(Array(session.log.enumerated()), id: \.offset) { _, line in
                    Text(line).font(Kami.mono(11)).foregroundStyle(Kami.inkFaint)
                }
                Spacer()
                HStack {
                    Spacer()
                    Button("Voir l'historique") { open(outcome.project, place: .project) }.buttonStyle(PaperButtonStyle())
                    Button("Voir le schéma") { open(outcome.project, place: .graph) }
                        .buttonStyle(PaperButtonStyle(prominence: .filled(Kami.kinPaper)))
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(26)
    }

    private func failure(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Hanko(glyph: "裂", size: 28, tilt: -7)
                Text("L'import n'a pas abouti").font(Kami.mincho(18, bold: true))
            }
            Text(message).font(.system(size: 13)).foregroundStyle(Kami.inkSoft).textSelection(.enabled)
            Spacer()
            HStack {
                Button("Annuler") { dismiss() }.buttonStyle(PaperButtonStyle())
                Spacer()
                Button("Revenir") { session.back() }.buttonStyle(PaperButtonStyle(prominence: .filled(Kami.kinPaper)))
            }
        }
        .padding(26)
    }

    private func open(_ project: String, place: Place) {
        table.reload()
        if let sheet = table.sheets.first(where: { $0.name == project }), let active = sheet.activeFlapID {
            table.selection = FlapSelection(sheetID: sheet.id, flapID: active)
        }
        table.place = place
        Task { await desk.refreshContainers() }
        dismiss()
    }
}

// MARK: - Assistance à la configuration

/// Ce qu'Origami a compris, et les retouches possibles avant de créer le projet.
private struct ReviewView: View {
    @Environment(FoldingTable.self) private var table
    @Environment(EngineDesk.self) private var desk
    @Environment(\.dismiss) private var dismiss
    @Bindable var session: ImportSession
    let precrease: Precrease

    var body: some View {
        let report = precrease.report
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text("Ce qu'Origami a compris").font(Kami.mincho(17, bold: true))
                        Text("à vérifier avant de créer").font(.system(size: 12)).foregroundStyle(Kami.inkFaint)
                    }

                    // Dépôts : branche construite par défaut pour tous leurs services.
                    VStack(alignment: .leading, spacing: 6) {
                        sectionTitle("Dépôts")
                        ForEach(session.stocks, id: \.name) { stock in
                            HStack(spacing: 10) {
                                Text(stock.name).font(.system(size: 13, weight: .semibold)).frame(width: 150, alignment: .leading)
                                Text(stock.revision.map { String($0.prefix(7)) } ?? "dossier local")
                                    .font(Kami.mono(11)).foregroundStyle(Kami.inkFaint)
                                Spacer()
                                TextField("", text: binding(repository: stock.name, fallback: stock.ref ?? ""), prompt: Text("branche, tag ou commit"))
                                    .textFieldStyle(PaperFieldStyle())
                                    .frame(width: 200)
                                    .help("Référence Git construite pour les services de ce dépôt")
                            }
                        }
                    }

                    // Services : inclure, renommer, ports, branche Git propre.
                    VStack(alignment: .leading, spacing: 6) {
                        sectionTitle("Services")
                        ForEach(report.services, id: \.name) { service in
                            ServiceEditRow(session: session, service: service)
                        }
                    }

                    if !report.secrets.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            sectionTitle("Secrets à renseigner")
                            Text("Rangés dans le trousseau de macOS, jamais dans la configuration ni dans l'historique.")
                                .font(.system(size: 11.5)).foregroundStyle(Kami.inkFaint)
                            ForEach(report.secrets, id: \.name) { secret in
                                HStack(spacing: 10) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(secret.name).font(Kami.mono(12)).foregroundStyle(Kami.kin)
                                        Text(secret.usedBy.joined(separator: ", ")).font(.system(size: 10.5)).foregroundStyle(Kami.inkFaint).lineLimit(1)
                                    }
                                    .frame(width: 240, alignment: .leading)
                                    SecureField("", text: Binding(get: { session.secrets[secret.name] ?? "" }, set: { session.secrets[secret.name] = $0 }),
                                                prompt: Text("valeur (facultatif maintenant)"))
                                        .textFieldStyle(PaperFieldStyle())
                                }
                            }
                        }
                    }

                    // Dossiers du Mac montés : un dépôt importé n'est pas fiable, l'accord est explicite.
                    let mounts = (try? precrease.editing(session.edits).report.hostMounts) ?? report.hostMounts
                    if !mounts.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            sectionTitle("Dossiers du Mac montés")
                            ForEach(Array(mounts.enumerated()), id: \.offset) { _, mount in
                                HStack(spacing: 8) {
                                    Text(mount.service).font(.system(size: 12, weight: .semibold)).frame(width: 110, alignment: .leading)
                                    Text("\(mount.source) → \(mount.target)").font(Kami.mono(11)).foregroundStyle(Kami.inkSoft)
                                        .lineLimit(1).truncationMode(.head)
                                    Spacer()
                                    Text(mount.readOnly ? "lecture seule" : "écriture").font(.system(size: 11))
                                        .foregroundStyle(mount.readOnly ? Kami.inkFaint : Kami.kin)
                                }
                            }
                            Toggle("J'accepte que ces services accèdent à ces dossiers du dépôt sur mon Mac", isOn: $session.allowHostMounts)
                                .toggleStyle(.checkbox)
                                .font(.system(size: 12.5))
                        }
                        .padding(12)
                        .background(Kami.kin.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Kami.kin.opacity(0.3)))
                    }

                    if !report.inferred.isEmpty || !report.ignored.isEmpty || !report.warnings.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            sectionTitle("À vérifier")
                            ForEach(report.inferred, id: \.self) { line in note(line, color: Kami.paper(2).face) }
                            ForEach(report.ignored, id: \.self) { item in note("\(item.key) ignoré (\(item.file)) : \(item.reason)", color: Kami.inkSoft) }
                            ForEach(report.warnings, id: \.self) { line in note(line, color: Kami.removed) }
                        }
                    }
                }
                .padding(26)
            }
            Divider()
            HStack(spacing: 10) {
                let kept = report.services.count - session.edits.excluded.count
                Text("\(kept) service\(kept > 1 ? "s" : ""), \(session.stocks.count) dépôt\(session.stocks.count > 1 ? "s" : "")")
                    .font(.system(size: 12)).foregroundStyle(Kami.inkFaint)
                Spacer()
                Button("Annuler") { dismiss() }.buttonStyle(PaperButtonStyle())
                Button(session.start && desk.engine != nil ? "Créer et démarrer" : "Créer le projet") {
                    guard let origamist = table.origamist else { return }
                    Task { await session.apply(origamist: origamist, engine: desk.engine) }
                }
                .buttonStyle(PaperButtonStyle(prominence: .filled(Kami.kinPaper)))
                .disabled(kept == 0 || (!((try? precrease.editing(session.edits).report.hostMounts) ?? report.hostMounts).isEmpty && !session.allowHostMounts))
                .help("Les dossiers du Mac montés doivent être acceptés avant de créer le projet")
                .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 26)
            .padding(.vertical, 14)
        }
    }

    private func binding(repository: String, fallback: String) -> Binding<String> {
        Binding(get: { session.edits.repositoryRefs[repository] ?? fallback },
                set: { session.edits.repositoryRefs[repository] = $0.isEmpty ? nil : $0 })
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Kami.inkFaint)
    }

    private func note(_ text: String, color: Color) -> some View {
        Text(text).font(.system(size: 12)).foregroundStyle(color).fixedSize(horizontal: false, vertical: true)
    }
}

/// Une ligne de service retouchable : inclus ou non, nom, ports, branche Git.
private struct ServiceEditRow: View {
    @Bindable var session: ImportSession
    let service: PrecreaseReport.Service

    private var included: Binding<Bool> {
        Binding(get: { !session.edits.excluded.contains(service.name) },
                set: { if $0 { session.edits.excluded.remove(service.name) } else { session.edits.excluded.insert(service.name) } })
    }

    var body: some View {
        let isOn = included.wrappedValue
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Toggle("", isOn: included).toggleStyle(.checkbox).labelsHidden()
                    .accessibilityLabel("Importer \(service.name)")
                TextField("", text: Binding(get: { session.edits.renamed[service.name] ?? service.name },
                                            set: { session.edits.renamed[service.name] = ($0 == service.name || $0.isEmpty) ? nil : $0 }))
                    .textFieldStyle(PaperFieldStyle())
                    .frame(width: 140)
                    .disabled(!isOn)
                    .accessibilityLabel("Nom du service \(service.name)")
                Text(service.image ?? service.build.map { "build \($0)" } ?? "")
                    .font(Kami.mono(11)).foregroundStyle(Kami.inkSoft).lineLimit(1).truncationMode(.middle)
                Spacer()
                Text(service.inferred ? "déduit" : (service.profiles.isEmpty ? service.source : "profil \(service.profiles.joined(separator: ", "))"))
                    .font(.system(size: 11))
                    .foregroundStyle(service.inferred ? Kami.paper(2).face : Kami.paper(0).face)
                    .lineLimit(1)
            }
            if isOn {
                HStack(spacing: 10) {
                    Color.clear.frame(width: 20, height: 1)
                    TextField("", text: Binding(
                        get: { (session.edits.ports[service.name] ?? service.ports).joined(separator: ", ") },
                        set: { text in
                            let ports = text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                            session.edits.ports[service.name] = ports == service.ports ? nil : ports
                        }), prompt: Text("ports, ex. 8080:80"))
                        .textFieldStyle(PaperFieldStyle())
                        .frame(width: 200)
                        .help("Ports publiés sur le Mac (hôte:conteneur)")
                    if service.build != nil {
                        TextField("", text: Binding(get: { session.edits.serviceRefs[service.name] ?? "" },
                                                    set: { session.edits.serviceRefs[service.name] = $0.isEmpty ? nil : $0 }),
                                  prompt: Text("branche propre (sinon celle du dépôt)"))
                            .textFieldStyle(PaperFieldStyle())
                            .help("Déployer une autre branche, un tag ou un commit pour ce seul service")
                    }
                }
            }
        }
        .padding(12)
        .background(Kami.board.opacity(isOn ? 1 : 0.4), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .opacity(isOn ? 1 : 0.6)
    }
}
