import Foundation
import OrigamiEngine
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
    func observe(_ containers: [Container]) {
        let branchContainers = containers.filter { $0.labels["dev.origami.sheet"] != nil }
        let nowFailing = Set(branchContainers.filter(\.vitality.isFailing).map(\.name))
        let nowAsleep = Set(branchContainers.filter { $0.state == .paused }.map(\.name))
        defer {
            failing = nowFailing
            asleep = nowAsleep
            primed = true
        }
        guard primed, Self.isEnabled else { return }
        for container in branchContainers where nowFailing.contains(container.name) && !failing.contains(container.name) {
            post(title: "\(service(container)) : \(container.vitality.label)",
                 body: "Branche \(branch(container)) — ouvrez le schéma pour ses journaux.")
        }
        let newlyAsleep = nowAsleep.subtracting(asleep)
        if !newlyAsleep.isEmpty {
            let names = Set(branchContainers.filter { newlyAsleep.contains($0.name) }.map(branch)).sorted()
            post(title: "Branche\(names.count > 1 ? "s" : "") endormie\(names.count > 1 ? "s" : "") : \(names.joined(separator: ", "))",
                 body: "Inactive depuis un moment : sa mémoire est rendue. Une connexion sur un de ses ports la réveille.")
        }
    }

    private func service(_ container: Container) -> String {
        container.labels["dev.origami.service"] ?? container.name
    }

    private func branch(_ container: Container) -> String {
        container.labels["dev.origami.branch.names"] ?? "inconnue"
    }

    private func post(title: String, body: String) {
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
            try? await center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
        }
    }
}
