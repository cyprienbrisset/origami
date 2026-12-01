import Foundation
import OrigamiEngine
import OrigamiPress
import UserNotifications

/// Notifications macOS sur ce qui change sans qu'on le demande : un service d'une branche qui se met à
/// échouer (redémarre en boucle, sort en erreur, devient malade) ou une branche endormie par le moteur.
/// Désactivables dans Réglages › Machine (`notifications` dans les préférences de l'app).
@MainActor
final class Notifier {
    static let enabledKey = "notifications"
    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true
    }

    private var failing: Set<String> = []
    private var asleep: Set<String> = []
    private var primed = false
    private var authorized = false

    /// Compare l'état courant au précédent et notifie les nouveaux échecs et endormissements.
    /// Le premier relevé sert de référence : rien n'est notifié au lancement de l'app.
    init() {
        // Catégorie à aperçu masqué enregistrée avant toute notification : sur l'écran verrouillé,
        // seul le titre générique apparaît, jamais les noms de services ou de branches.
        if Bundle.main.bundleIdentifier != nil {
            UNUserNotificationCenter.current().setNotificationCategories([UNNotificationCategory(
                identifier: "origami", actions: [], intentIdentifiers: [],
                hiddenPreviewsBodyPlaceholder: "Origami", options: [.hiddenPreviewsShowTitle])])
        }
    }

    /// - Parameter sheets: projets du catalogue de l'app : seuls leurs conteneurs sont observés.
    func observe(_ containers: [Container], sheets: Set<UUID>) {
        // Seulement les conteneurs posés par la presse pour un projet connu (empreinte présente).
        let branchContainers = containers.filter {
            $0.labels["dev.origami.sheet"].flatMap(UUID.init(uuidString:)).map(sheets.contains) == true
                && $0.labels["dev.origami.fingerprint"] != nil
        }
        let nowFailing = Set(branchContainers.filter(\.vitality.isFailing).map(\.name))
        let nowAsleep = Set(branchContainers.filter { $0.state == .paused }.map(\.name))
        defer {
            failing = nowFailing
            asleep = nowAsleep
            primed = true
        }
        guard primed, Self.isEnabled else { return }
        for container in branchContainers where nowFailing.contains(container.name) && !failing.contains(container.name) {
            post(title: "Un service est en échec",
                 body: "\(service(container)) (branche \(branch(container))) : \(container.vitality.label). Ouvrez le schéma pour ses journaux.",
                 urgent: true)
        }
        let newlyAsleep = nowAsleep.subtracting(asleep)
        if !newlyAsleep.isEmpty {
            let names = Set(branchContainers.filter { newlyAsleep.contains($0.name) }.map(branch)).sorted()
            post(title: names.count > 1 ? "Branches endormies" : "Branche endormie",
                 body: "\(names.joined(separator: ", ")) : inactive depuis un moment, sa mémoire est rendue. Une connexion sur un de ses ports la réveille.",
                 urgent: false)
        }
    }

    private func service(_ container: Container) -> String {
        PressPlan.displayLabel(container.labels["dev.origami.service"] ?? container.name)
    }

    private func branch(_ container: Container) -> String {
        PressPlan.displayLabel(container.labels["dev.origami.branch.names"] ?? "inconnue")
    }

    /// Les noms (services, branches) ne sont que dans le corps : masqué sur l'écran verrouillé
    /// (catégorie à aperçu masqué), seul le titre générique apparaît.
    private func post(title: String, body: String, urgent: Bool) {
        // Hors d'un bundle .app (swift run), le centre de notifications n'est pas disponible.
        guard Bundle.main.bundleIdentifier != nil else { return }
        Task {
            let center = UNUserNotificationCenter.current()
            if !authorized {
                authorized = (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
            }
            guard authorized else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            content.categoryIdentifier = "origami"
            content.interruptionLevel = urgent ? .active : .passive
            try? await center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
        }
    }
}
