import Foundation
import Observation
import OrigamiBranching
import OrigamiCore
import OrigamiDiff
import OrigamiDomain
import OrigamiMerge
import OrigamiPersistence
import OrigamiEngine
import OrigamiGit
import OrigamiPress

/// Message d'erreur présenté à l'utilisateur.
struct Failure: Identifiable {
    let id = UUID()
    let title: String
    let message: String
}

/// Sélection dans la barre latérale : une branche d'un projet.
struct FlapSelection: Hashable {
    let sheetID: UUID
    let flapID: UUID
}

/// Feuille modale ouverte au-dessus de la fenêtre.
enum Presentation: Identifiable {
    case newProject
    case newFlap(from: String?)
    case editor(Flap)
    case interlock(source: String?)
    case compare
    case newRequest(source: String?)
    /// Import de dépôts (GitHub, Git ou dossiers du Mac ; monorepo ou multi-dépôts).
    case importRepositories
    /// Import d'un dossier du Mac choisi dans le panneau d'ouverture.
    case importFolder(String)

    var id: String {
        switch self {
        case .importRepositories: "importRepositories"
        case .importFolder(let path): "importFolder-\(path)"
        case .newProject: "newProject"
        case .newFlap(let from): "newFlap-\(from ?? "")"
        case .editor(let flap): "editor-\(flap.id)"
        case .interlock(let source): "interlock-\(source ?? "")"
        case .compare: "compare"
        case .newRequest(let source): "newRequest-\(source ?? "")"
        }
    }
}

/// Saisie d'un nom dans une alerte (renommage, tag).
struct NamePrompt: Identifiable {
    enum Purpose {
        case rename(Flap)
        case tag(Crease)
    }

    let id = UUID()
    let purpose: Purpose
}

/// Couleurs de papier d'une ligne du graphe (indices dans `Kami.papers`, `-1` pour le papier gris).
struct RowPapers {
    var node = -1
    var upper: [FoldSegment: Int] = [:]
    var lower: [FoldSegment: Int] = [:]
}

/// La table de pliage : état de l'application et actions, au-dessus de l'`Origamist`.
@MainActor
@Observable
final class FoldingTable {
    private(set) var origamist: Origamist?
    private(set) var portfolioPath: String
    private(set) var sheets: [Sheet] = []
    private(set) var flaps: [UUID: [Flap]] = [:]
    private(set) var tags: [UUID: [Tag]] = [:]
    private(set) var rows: [FoldRow] = []
    /// Papier de chaque branche de la feuille sélectionnée : `main` en indigo, puis par ordre de création.
    private(set) var flapPapers: [UUID: Int] = [:]
    private(set) var rowPapers: [UUID: RowPapers] = [:]
    /// Dernier pli créé depuis l'interface, pour l'animer à son apparition.
    private(set) var lastCreatedID: UUID?

    /// Projets dépliés dans la barre latérale (le projet sélectionné l'est toujours).
    var expandedSheets: Set<UUID> = []
    /// Inspecteur (détail du commit) affiché à droite de l'historique.
    var showInspector = true

    var selection: FlapSelection? {
        didSet {
            guard selection != oldValue else { return }
            reloadHistory()
            selectedCreaseID = selectedFlap?.headCreaseID
        }
    }
    var selectedCreaseID: UUID?
    var failure: Failure?
    var presentation: Presentation?
    var prompt: NamePrompt?
    /// Zone affichée au centre : un écran du moteur ou l'historique du projet sélectionné.
    var place: Place = .project
    /// Palette de commandes (⌘K).
    var showPalette = ProcessInfo.processInfo.environment["ORIGAMI_PALETTE"] == "1"
    /// Présentation rouverte depuis le menu Aide.
    var showOnboarding = false
    /// Demande de fusion affichée.
    var selectedRequest: Int?
    /// Incrémenté à chaque rechargement : les vues qui lisent le catalogue se mettent à jour.
    private(set) var revision = 0

    init(path: String = ProcessInfo.processInfo.environment["ORIGAMI_PORTFOLIO"] ?? SQLitePortfolio.defaultPath) {
        portfolioPath = path
        do {
            origamist = Origamist(portfolio: try SQLitePortfolio(path: path), actor: NSUserName())
        } catch {
            failure = Failure(title: "Impossible d'ouvrir le catalogue", message: "\(path)\n\(error.localizedDescription)")
        }
        reload()
        watchCatalog()
        // Outil de développement : ORIGAMI_PROJECT=<nom> ouvre ce projet plutôt que le premier.
        let wanted = ProcessInfo.processInfo.environment["ORIGAMI_PROJECT"]
        if selection == nil, let sheet = sheets.first(where: { $0.name == wanted }) ?? sheets.first, let active = sheet.activeFlapID {
            selection = FlapSelection(sheetID: sheet.id, flapID: active)
        }
    }

    /// Recharge quand la CLI, le serveur MCP (un agent qui commite) ou une autre app écrit dans le
    /// catalogue : `PRAGMA data_version` relu toutes les 2 s, rechargement seulement s'il a changé.
    private func watchCatalog() {
        guard let portfolio = origamist?.portfolio as? SQLitePortfolio else { return }
        watchTask = Task { [weak self] in
            var seen = try? portfolio.dataVersion()
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard let self else { return }
                let now = try? portfolio.dataVersion()
                if now != seen {
                    seen = now
                    self.reload()
                }
            }
        }
    }
    @ObservationIgnored private var watchTask: Task<Void, Never>?

    // MARK: - Lecture

    var selectedSheet: Sheet? {
        sheets.first { $0.id == selection?.sheetID }
    }

    var selectedFlap: Flap? {
        guard let selection else { return nil }
        return flaps[selection.sheetID]?.first { $0.id == selection.flapID }
    }

    /// Journal d'audit du projet sélectionné.
    var auditEvents: [AuditEvent] {
        _ = revision
        guard let origamist, let sheet = selectedSheet else { return [] }
        return (try? origamist.portfolio.auditEvents(sheetID: sheet.id)) ?? []
    }

    /// Intégrité de la chaîne d'audit (nil si elle n'a pas pu être lue).
    var auditChainIntact: Bool? {
        _ = revision
        return try? origamist?.verifyAuditChain()
    }

    /// Instantanés de données du projet sélectionné, les plus récents d'abord.
    var imprints: [Imprint] {
        _ = revision
        guard let origamist, let sheet = selectedSheet else { return [] }
        return (try? origamist.imprints(in: sheet)) ?? []
    }

    /// Instantanés pris sur un commit donné.
    func imprints(of crease: Crease) -> [Imprint] {
        imprints.filter { $0.creaseID == crease.id }
    }

    /// Un instantané a été pris ou supprimé : les vues qui les listent se mettent à jour.
    func noteImprintsChanged() { revision += 1 }

    func select(flap: Flap) {
        selection = FlapSelection(sheetID: flap.sheetID, flapID: flap.id)
        place = .project
    }

    var selectedRow: FoldRow? {
        rows.first { $0.crease.id == selectedCreaseID }
    }

    func flaps(of sheet: Sheet) -> [Flap] {
        flaps[sheet.id] ?? []
    }

    func activeFlap(of sheet: Sheet) -> Flap? {
        flaps(of: sheet).first { $0.id == sheet.activeFlapID }
    }

    /// Branches et tags pointant sur un pli de la feuille sélectionnée.
    func labels(for crease: Crease) -> (flaps: [Flap], tags: [Tag]) {
        guard let sheet = selectedSheet else { return ([], []) }
        return (
            flaps(of: sheet).filter { $0.headCreaseID == crease.id },
            (tags[sheet.id] ?? []).filter { $0.creaseID == crease.id }
        )
    }

    func lane(of creaseID: UUID) -> Int {
        rows.first { $0.crease.id == creaseID }?.lane ?? 0
    }

    /// Références proposées dans les sélecteurs : branches puis tags.
    var references: [String] {
        guard let sheet = selectedSheet else { return [] }
        return flaps(of: sheet).map(\.name) + (tags[sheet.id] ?? []).map(\.name)
    }

    /// Configuration d'un commit. Un commit ne change jamais : elle est lue et décodée une fois (les
    /// vues la redemandent à chaque image, par exemple pendant le déplacement d'une carte du schéma).
    func pattern(of crease: Crease) -> CreasePattern? {
        if let cached = patternCache[crease.id] { return cached }
        guard let origamist, let sheet = selectedSheet,
              let pattern = try? origamist.pattern(at: crease.id.uuidString, in: sheet) else { return nil }
        if patternCache.count > 256 { patternCache.removeAll() }
        patternCache[crease.id] = pattern
        return pattern
    }
    @ObservationIgnored private var patternCache: [UUID: CreasePattern] = [:]
    @ObservationIgnored private var changesCache: [UUID: FoldDiagram] = [:]

    func changes(of crease: Crease) -> FoldDiagram? {
        if let cached = changesCache[crease.id] { return cached }
        guard let origamist, let sheet = selectedSheet, let after = pattern(of: crease) else { return nil }
        guard let before = try? origamist.parentPattern(of: crease, in: sheet) else { return nil }
        let diagram = Diagrammer.diagram(from: before, to: after)
        if changesCache.count > 256 { changesCache.removeAll() }
        changesCache[crease.id] = diagram
        return diagram
    }

    func diagram(from old: String, to new: String) -> Result<FoldDiagram, Error> {
        guard let origamist, let sheet = selectedSheet else { return .failure(OrigamiError.notFound("projet")) }
        return Result { try origamist.diagram(from: old, to: new, in: sheet) }
    }

    func plan(_ source: String, into target: String, mends: [String: Mend]) -> Result<InterlockPlan, Error> {
        guard let origamist, let sheet = selectedSheet else { return .failure(OrigamiError.notFound("projet")) }
        return Result { try origamist.planInterlock(source, into: target, in: sheet, mends: mends) }
    }

    /// Patrons des têtes des branches données.
    func patterns(of flaps: Set<UUID>, in sheet: Sheet) -> [UUID: CreasePattern]? {
        guard let origamist else { return nil }
        var result: [UUID: CreasePattern] = [:]
        for flap in self.flaps(of: sheet) where flaps.contains(flap.id) {
            guard let pattern = try? origamist.pattern(at: flap.name, in: sheet) else { return nil }
            result[flap.id] = pattern
        }
        return result
    }

    /// Brouillon éditable de la tête d'une branche, pour l'établi.
    func draft(of flap: Flap) -> SketchDraft {
        guard let origamist, let sheet = sheets.first(where: { $0.id == flap.sheetID }),
              let pattern = try? origamist.pattern(at: flap.name, in: sheet)
        else { return SketchDraft() }
        return SketchDraft(pattern.sketch())
    }

    /// Ce que changerait le brouillon s'il était enregistré sur la branche.
    func preview(_ draft: SketchDraft, on flap: Flap) -> Result<FoldDiagram, Error> {
        guard let origamist, let sheet = sheets.first(where: { $0.id == flap.sheetID }) else {
            return .failure(OrigamiError.notFound("projet"))
        }
        return Result {
            let head = try origamist.pattern(at: flap.name, in: sheet)
            let pattern = try draft.sketch().crease(kind: sheet.kind, previous: head)
            return Diagrammer.diagram(from: head, to: pattern)
        }
    }

    /// Enregistre le brouillon comme nouvelle version. Retourne l'erreur à afficher, s'il y en a une.
    func commit(_ draft: SketchDraft, message: String, on flap: Flap) -> String? {
        do {
            let data = try CanonicalJSON.prettyEncode(try draft.sketch())
            return commit(String(decoding: data, as: UTF8.self), message: message, on: flap)
        } catch {
            return error.localizedDescription
        }
    }

    /// Modifie la spécification d'un service sur une branche : c'est une nouvelle version comme une
    /// autre (comparable, fusionnable, annulable). Retourne l'erreur à afficher, s'il y en a une.
    func updateService(_ name: String, on flap: Flap, message: String,
                       change: (inout [String: JSONValue]) throws -> Void) -> String? {
        // Le projet est celui de la branche, jamais la sélection courante (un panneau resté ouvert
        // ne doit pas écrire dans un autre projet).
        guard let origamist else { return "Catalogue indisponible" }
        guard let sheet = sheets.first(where: { $0.id == flap.sheetID }) else {
            return "Projet introuvable pour la branche « \(flap.name) »"
        }
        do {
            var sketch = try origamist.pattern(at: flap.name, in: sheet).sketch()
            guard let index = sketch.facets.firstIndex(where: { $0.kind == .container && $0.name == name }) else {
                return "Service inconnu : \(name)"
            }
            var spec = sketch.facets[index].spec?.objectValue ?? [:]
            try change(&spec)
            sketch.facets[index].spec = .object(spec)
            let crease = try origamist.crease(sketch, on: flap.name, in: sheet, message: message)
            lastCreatedID = crease.id
            reload()
            selectedCreaseID = crease.id
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    /// Dépôts liés au projet (import GitHub), pour les cadres du schéma.
    /// Dépôts de code d'un projet, pour construire ses services (même règle que la CLI).
    func sources(of sheet: Sheet) -> ReamDesk? {
        let reams = reams(of: sheet)
        guard !reams.isEmpty else { return nil }
        return ReamDesk(reams: reams, cache: ProcessInfo.processInfo.environment["ORIGAMI_SOURCE_CACHE"] ?? ReamDesk.defaultCache)
    }

    func reams(of sheet: Sheet) -> [Ream] {
        cachedByRevision(&reamsCache, sheet.id) { (try? origamist?.reams(of: sheet)) ?? [] }
    }
    @ObservationIgnored private var reamsCache: [UUID: (revision: Int, value: [Ream])] = [:]

    /// Lecture du catalogue gardée jusqu'au prochain rechargement (`revision`) : les vues la
    /// redemandent à chaque rendu.
    private func cachedByRevision<Value>(_ cache: inout [UUID: (revision: Int, value: Value)], _ key: UUID, _ read: () -> Value) -> Value {
        let current = revision
        if let cached = cache[key], cached.revision == current { return cached.value }
        let value = read()
        cache[key] = (current, value)
        return value
    }

    /// Cartes du schéma placées à la main dans un projet (identifiant du nœud → coin haut gauche).
    /// Lues une fois par révision du catalogue : le schéma se redessine souvent (sélection, état).
    func layout(of sheet: Sheet) -> [String: LayoutPoint] {
        let current = revision
        if let cached = layoutCache[sheet.id], cached.revision == current { return cached.layout }
        let layout = (try? origamist?.portfolio.layout(sheetID: sheet.id)) ?? [:]
        layoutCache[sheet.id] = (current, layout)
        return layout
    }
    @ObservationIgnored private var layoutCache: [UUID: (revision: Int, layout: [String: LayoutPoint])] = [:]

    /// Clé réservée de la disposition : la forme choisie pour le projet (rang dans `Arrangement`).
    static let arrangementKey = "@forme"

    /// Forme du schéma choisie pour un projet (automatique par défaut).
    func arrangement(of sheet: Sheet) -> FoldMap.Arrangement {
        guard let x = layout(of: sheet)[Self.arrangementKey]?.x else { return .automatic }
        let all = FoldMap.Arrangement.allCases
        return all.indices.contains(Int(x)) ? all[Int(x)] : .automatic
    }

    /// Change de forme : les cartes placées à la main l'étaient pour l'ancienne, elles reprennent leur place.
    func setArrangement(_ arrangement: FoldMap.Arrangement, in sheet: Sheet) {
        for node in layout(of: sheet).keys { try? origamist?.portfolio.setLayout(nil, node: node, sheetID: sheet.id) }
        if arrangement != .automatic, let index = FoldMap.Arrangement.allCases.firstIndex(of: arrangement) {
            try? origamist?.portfolio.setLayout(LayoutPoint(x: Double(index), y: 0), node: Self.arrangementKey, sheetID: sheet.id)
        }
        revision += 1
    }

    /// Place une carte (nil : retour à la disposition automatique). Hors historique : pas de commit.
    func setLayout(_ point: LayoutPoint?, node: String, in sheet: Sheet) {
        try? origamist?.portfolio.setLayout(point, node: node, sheetID: sheet.id)
        revision += 1
    }

    /// Esquisse éditable de la tête d'une branche.
    func sketchText(of flap: Flap) -> String {
        guard let origamist, let sheet = selectedSheet,
              let pattern = try? origamist.pattern(at: flap.name, in: sheet),
              let data = try? CanonicalJSON.prettyEncode(pattern.sketch())
        else { return "{\n  \"facets\" : [\n\n  ]\n}" }
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: - Rechargement

    func reload() {
        revision += 1
        guard let origamist else { return }
        do {
            sheets = try origamist.portfolio.sheets()
            flaps = Dictionary(uniqueKeysWithValues: try sheets.map { ($0.id, try origamist.portfolio.flaps(sheetID: $0.id)) })
            tags = Dictionary(uniqueKeysWithValues: try sheets.map { ($0.id, try origamist.portfolio.tags(sheetID: $0.id)) })
        } catch {
            report("Lecture du catalogue impossible", error)
        }
        if let selection, flaps[selection.sheetID]?.contains(where: { $0.id == selection.flapID }) != true {
            self.selection = nil
        }
        reloadHistory()
    }

    private func reloadHistory() {
        guard let origamist, let sheet = selectedSheet else {
            rows = []
            return
        }
        do {
            let reference = flaps(of: sheet).first { $0.name == Origamist.defaultFlapName } ?? activeFlap(of: sheet)
            rows = FoldLayout.rows(for: try origamist.reachableCreases(in: sheet), primaryHead: reference?.headCreaseID)
            assignPapers(in: sheet, reference: reference)
        } catch {
            report("Lecture de l'historique impossible", error)
        }
    }

    /// Une branche = une feuille de couleur. Chaque pli prend la couleur de la première
    /// branche (par ordre) dont la lignée le contient ; les tronçons suivent leur pli.
    private func assignPapers(in sheet: Sheet, reference: Flap?) {
        let ordered = flaps(of: sheet).sorted { lhs, rhs in
            if lhs.id == reference?.id { return true }
            if rhs.id == reference?.id { return false }
            return lhs.createdAt < rhs.createdAt
        }
        flapPapers = Dictionary(uniqueKeysWithValues: ordered.enumerated().map { ($1.id, $0) })

        let byID = Dictionary(uniqueKeysWithValues: rows.map { ($0.crease.id, $0.crease) })
        var creasePapers: [UUID: Int] = [:]
        for (index, flap) in ordered.enumerated() {
            var cursor: UUID? = flap.headCreaseID
            while let id = cursor, creasePapers[id] == nil, let crease = byID[id] {
                creasePapers[id] = index
                cursor = crease.parentCreaseIDs.first
            }
        }

        // Le couloir 0 appartient à la branche de référence dès le haut de l'historique.
        var laneColors: [Int: Int] = reference == nil ? [:] : [0: 0]
        rowPapers = [:]
        for row in rows {
            let node = creasePapers[row.crease.id] ?? -1
            var papers = RowPapers(node: node)
            for segment in row.upper {
                papers.upper[segment] = laneColors[segment.from] ?? node
            }
            var next: [Int: Int] = [:]
            for segment in row.lower where segment.from != row.lane {
                let color = laneColors[segment.from] ?? node
                papers.lower[segment] = color
                next[segment.to] = color
            }
            for segment in row.lower where segment.from == row.lane {
                let color = segment.style == .interlock
                    ? (row.crease.parentCreaseIDs.count > 1 ? creasePapers[row.crease.parentCreaseIDs[1]] ?? -1 : node)
                    : node
                papers.lower[segment] = color
                if next[segment.to] == nil { next[segment.to] = color }
            }
            laneColors = next
            rowPapers[row.crease.id] = papers
        }
    }

    func paper(of flap: Flap) -> Kami.Paper {
        Kami.paper(flapPapers[flap.id])
    }

    // MARK: - Actions

    /// Exécute une action ; en cas d'erreur, l'affiche. Retourne `true` en cas de succès.
    @discardableResult
    private func perform(_ title: String, _ action: (Origamist) throws -> Void) -> Bool {
        guard let origamist else { return false }
        defer { reload() }
        do {
            try action(origamist)
            return true
        } catch {
            report(title, error)
            return false
        }
    }

    private func report(_ title: String, _ error: Error) {
        failure = Failure(title: title, message: error.localizedDescription)
    }

    /// Demande Touch ID ou le mot de passe si la branche est protégée.
    private func authorize(_ flap: Flap?, _ reason: String) async -> Bool {
        guard let flap, flap.protected else { return true }
        let granted = await ProtectionGate.authorize("\(reason) sur la branche protégée « \(flap.name) »")
        if !granted {
            failure = Failure(title: "Opération annulée", message: "La branche « \(flap.name) » est protégée : l'opération demande votre authentification.")
        }
        return granted
    }

    func createSheet(named name: String, kind: EnvironmentKind) -> Bool {
        var created: Sheet?
        let ok = perform("Création du projet impossible") { created = try $0.createSheet(named: name, kind: kind) }
        if let created, let main = created.activeFlapID {
            selection = FlapSelection(sheetID: created.id, flapID: main)
        }
        return ok
    }

    func createFlap(named name: String, from reference: String?, checkout: Bool) -> Bool {
        guard let sheet = selectedSheet else { return false }
        var created: Flap?
        let ok = perform("Création de la branche impossible") { origamist in
            created = try origamist.createFlap(named: name, in: sheet, from: reference)
            if checkout { try origamist.checkout(name, in: sheet) }
        }
        if let created { selection = FlapSelection(sheetID: sheet.id, flapID: created.id) }
        return ok
    }

    func checkout(_ flap: Flap) {
        guard let sheet = sheets.first(where: { $0.id == flap.sheetID }) else { return }
        perform("Changement de branche impossible") { try $0.checkout(flap.name, in: sheet) }
    }

    func setProtected(_ flap: Flap, _ protected: Bool) async {
        guard let sheet = sheets.first(where: { $0.id == flap.sheetID }) else { return }
        if !protected, !(await authorize(flap, "Retirer la protection")) { return }
        perform("Modification de la protection impossible") { try $0.protect(flap.name, in: sheet, protected) }
    }

    func rename(_ flap: Flap, to newName: String) async {
        guard let sheet = sheets.first(where: { $0.id == flap.sheetID }), await authorize(flap, "Renommer") else { return }
        perform("Renommage impossible") { try $0.renameFlap(flap.name, to: newName, in: sheet, confirmed: true) }
    }

    func delete(_ flap: Flap) async {
        guard let sheet = sheets.first(where: { $0.id == flap.sheetID }), await authorize(flap, "Supprimer") else { return }
        perform("Suppression impossible") { try $0.deleteFlap(flap.name, in: sheet, confirmed: true) }
    }

    /// Message proposé pour la configuration éditée (résumé de ce qui change), nil si rien ne change
    /// ou si le texte n'est pas encore valide.
    func suggestedMessage(_ text: String, on flap: Flap) -> String? {
        guard let origamist, let sheet = sheets.first(where: { $0.id == flap.sheetID }),
              let sketch = try? CanonicalJSON.decode(Sketch.self, from: Data(text.utf8)),
              let head = try? origamist.pattern(at: flap.name, in: sheet),
              let pattern = try? sketch.crease(kind: sheet.kind, previous: head) else { return nil }
        return Diagrammer.diagram(from: head, to: pattern).suggestedMessage()
    }

    /// Enregistre une nouvelle version. Retourne le message d'erreur à afficher dans l'éditeur, s'il y en a un.
    func commit(_ text: String, message: String, on flap: Flap) -> String? {
        guard let origamist, let sheet = selectedSheet else { return nil }
        let sketch: Sketch
        do {
            sketch = try CanonicalJSON.decode(Sketch.self, from: Data(text.utf8))
        } catch {
            return "La configuration n'est pas un JSON valide au format attendu ({ \"facets\": [ … ] })."
        }
        do {
            let crease = try origamist.crease(sketch, on: flap.name, in: sheet, message: message)
            lastCreatedID = crease.id
            reload()
            selectedCreaseID = crease.id
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    func interlock(_ source: String, into target: String, mends: [String: Mend]) async -> Bool {
        guard let sheet = selectedSheet else { return false }
        let targetFlap = flaps(of: sheet).first { $0.name == target }
        guard await authorize(targetFlap, "Fusionner") else { return false }
        var crease: Crease?
        let ok = perform("Merge impossible") {
            crease = try $0.interlock(source, into: target, in: sheet, mends: mends, confirmed: true)
        }
        if let crease {
            lastCreatedID = crease.id
            selectedCreaseID = crease.id
        }
        return ok
    }

    func revert(_ crease: Crease, on flap: Flap) async {
        guard let sheet = selectedSheet, await authorize(flap, "Annuler un commit") else { return }
        perform("Annulation impossible") { origamist in
            do {
                let created = try origamist.revert(crease.id.uuidString, on: flap.name, in: sheet, confirmed: true)
                lastCreatedID = created.id
                selectedCreaseID = created.id
            } catch let error as UnmendedTears {
                throw OrigamiError.invalidResolution(
                    "les changements de ce commit ont été modifiés depuis (\(error.tears.map(\.id).joined(separator: ", "))). Modifiez la configuration à la main."
                )
            }
        }
    }

    func restore(_ crease: Crease, on flap: Flap) async {
        guard let sheet = selectedSheet, await authorize(flap, "Restaurer une version") else { return }
        perform("Restauration impossible") { origamist in
            let created = try origamist.restore(crease.id.uuidString, on: flap.name, in: sheet, confirmed: true)
            lastCreatedID = created.id
            selectedCreaseID = created.id
        }
    }

    /// Versionne une stack relevée sur le moteur : nouveau projet, ou nouvelle version
    /// de la branche active si le projet existe déjà.
    @discardableResult
    func importStack(_ sketch: Sketch, named name: String) -> Bool {
        var target: FlapSelection?
        let ok = perform("Versionnement de la stack impossible") { origamist in
            let sheet = try origamist.portfolio.sheet(named: name) ?? origamist.createSheet(named: name, kind: .full)
            let flap = try origamist.activeFlap(of: sheet)
            let crease = try origamist.crease(sketch, on: flap.name, in: sheet, message: "Relevé de la stack en marche")
            lastCreatedID = crease.id
            target = FlapSelection(sheetID: sheet.id, flapID: flap.id)
        }
        if let target {
            selection = target
            selectedCreaseID = lastCreatedID
            place = .project
        }
        return ok
    }

    // MARK: - Demandes de fusion

    func requests(of sheet: Sheet) -> [InterlockRequest] {
        cachedByRevision(&requestsCache, sheet.id) { (try? origamist?.requests(in: sheet)) ?? [] }
    }
    @ObservationIgnored private var requestsCache: [UUID: (revision: Int, value: [InterlockRequest])] = [:]

    func openRequestCount(of sheet: Sheet) -> Int {
        requests(of: sheet).filter { $0.status == .open }.count
    }

    func flapNames(of request: InterlockRequest) -> (source: String, target: String) {
        let (source, target) = (try? origamist?.flaps(of: request)) ?? (nil, nil)
        return (source?.name ?? "branche supprimée", target?.name ?? "branche supprimée")
    }

    func timeline(of request: InterlockRequest) -> (notes: [Note], reviews: [Review]) {
        _ = revision
        return ((try? origamist?.portfolio.notes(requestID: request.id)) ?? [], (try? origamist?.portfolio.reviews(requestID: request.id)) ?? [])
    }

    func checks(of request: InterlockRequest) -> [RequestCheck] {
        _ = revision
        guard let origamist, let sheet = selectedSheet else { return [] }
        return origamist.checks(for: request, in: sheet)
    }

    /// Vrai si la cible de la demande (ouverte) déclare une base Postgres : la ligne « Schéma des bases » s'affiche.
    func hasSchemaCheck(_ request: InterlockRequest) -> Bool {
        _ = revision
        guard let origamist, let sheet = selectedSheet else { return false }
        return SchemaCheck.services(origamist, sheet, request) != nil
    }

    /// Diff de schéma des bases d'une demande, calculé à la demande : même code que la CLI
    /// (services de la cible admise, secrets retirés, lecture bornée). Nil sans base Postgres.
    func schemaDiagram(of request: InterlockRequest, engine: (any ContainerEngine)?) async -> SchemaDiagram? {
        guard let origamist, let sheet = selectedSheet, let faces = SchemaCheck.faces(origamist, sheet, request) else { return nil }
        return await SchemaCheck.diagram(project: sheet.name, sheetID: sheet.id, target: faces.target, source: faces.source,
                                         secrets: KeychainSecretStore(), engine: engine)
    }

    func plan(of request: InterlockRequest, mends: [String: Mend]) -> Result<InterlockPlan, Error> {
        guard let origamist, let sheet = selectedSheet else { return .failure(OrigamiError.notFound("projet")) }
        return Result { try origamist.plan(of: request, in: sheet, mends: mends) }
    }

    /// Lance l'essai d'exécution d'une demande et enregistre son résultat.
    func runTrial(_ request: InterlockRequest, engine: any ContainerEngine) async {
        guard let origamist, let sheet = selectedSheet else { return }
        let (source, target) = (try? origamist.flaps(of: request)) ?? (nil, nil)
        guard let source, let target, case .success(let plan) = self.plan(of: request, mends: [:]), plan.result.isClean else {
            failure = Failure(title: "Essai impossible", message: "Résolvez d'abord les conflits de la demande.")
            return
        }
        let baseline = try? origamist.pattern(at: target.name, in: sheet)
        let outcome = await Trial(engine: engine).run(project: sheet.name, id: UUID(), pattern: plan.result.pattern, baseline: baseline,
                                                      secrets: KeychainSecretStore())
        perform("Enregistrement de l'essai impossible") {
            _ = try $0.recordInspection(request.number, in: sheet, passed: outcome.passed, detail: outcome.detail,
                                        source: source.headCreaseID, target: target.headCreaseID)
        }
    }

    func openRequest(_ source: String, into target: String, title: String, body: String) -> Bool {
        guard let sheet = selectedSheet else { return false }
        var number: Int?
        let ok = perform("Ouverture de la demande impossible") {
            number = try $0.openRequest(source, into: target, in: sheet, title: title, body: body).number
        }
        if let number {
            selectedRequest = number
            place = .requests
        }
        return ok
    }

    func comment(on request: InterlockRequest, _ body: String) -> Bool {
        guard let sheet = selectedSheet else { return false }
        return perform("Commentaire impossible") { _ = try $0.comment(on: request.number, in: sheet, body) }
    }

    func review(_ request: InterlockRequest, verdict: Review.Verdict, _ body: String) {
        guard let sheet = selectedSheet else { return }
        perform("Revue impossible") { _ = try $0.review(request.number, in: sheet, verdict: verdict, body) }
    }

    func setOpen(_ request: InterlockRequest, _ open: Bool) {
        guard let sheet = selectedSheet else { return }
        perform(open ? "Réouverture impossible" : "Fermeture impossible") {
            if open { try $0.reopen(request: request.number, in: sheet) } else { try $0.close(request: request.number, in: sheet) }
        }
    }

    /// Fusionne une demande ; confirmation par Touch ID si la cible est protégée ou si des changements ont été demandés.
    func merge(_ request: InterlockRequest, mends: [String: Mend]) async -> Bool {
        guard let origamist, let sheet = selectedSheet else { return false }
        let target = flaps(of: sheet).first { $0.id == request.targetFlapID }
        let blockers = (try? origamist.changesRequested(request)) ?? []
        if target?.protected == true || !blockers.isEmpty {
            let reason = blockers.isEmpty ? "Fusionner dans la branche protégée « \(target?.name ?? "") »"
                : "Fusionner malgré les changements demandés par \(blockers.joined(separator: ", "))"
            guard await ProtectionGate.authorize(reason) else { return false }
        }
        var crease: Crease?
        let ok = perform("Fusion impossible") { crease = try $0.merge(request: request.number, in: sheet, mends: mends, confirmed: true) }
        if let crease { lastCreatedID = crease.id }
        return ok
    }

    func tag(_ crease: Crease, named name: String) {
        guard let sheet = selectedSheet else { return }
        perform("Création du tag impossible") { _ = try $0.tag(name, at: crease.id.uuidString, in: sheet) }
    }
}
