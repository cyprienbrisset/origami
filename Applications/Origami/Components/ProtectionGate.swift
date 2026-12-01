import LocalAuthentication

/// Confirmation des opérations sur une branche protégée : Touch ID, ou mot de passe
/// de la session sur les Mac sans capteur (PRD §11.1, mode Local).
enum ProtectionGate {
    nonisolated static func authorize(_ reason: String) async -> Bool {
        await withCheckedContinuation { continuation in
            let context = LAContext()
            var error: NSError?
            guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
                continuation.resume(returning: false)
                return
            }
            context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { granted, _ in
                continuation.resume(returning: granted)
            }
        }
    }
}
