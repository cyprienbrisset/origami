import Foundation

public enum Naming {
    private nonisolated(unsafe) static let segment = /[a-z0-9][a-z0-9._-]*/

    /// Noms de branches : segments en minuscules séparés par `/` (`feature/auth`).
    public static func isValidBranchName(_ name: String) -> Bool {
        guard !name.isEmpty, name.count <= 100 else { return false }
        return name.split(separator: "/", omittingEmptySubsequences: false)
            .allSatisfy { $0.wholeMatch(of: segment) != nil }
    }

    /// Noms de projets, de tags et de ressources : un seul segment.
    public static func isValidResourceName(_ name: String) -> Bool {
        name.count <= 63 && name.wholeMatch(of: segment) != nil
    }

    /// Libellé DNS d'une branche : `feature/auth` → `feature-auth`.
    public static func dnsLabel(forBranch name: String) -> String {
        name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ".", with: "-")
    }
}
