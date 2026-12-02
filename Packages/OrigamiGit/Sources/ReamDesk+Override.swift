import Foundation
import OrigamiCore
import OrigamiDomain

extension ReamDesk {
    /// SHA d'une référence trouvée dans le dépôt local seulement, sans jamais de `fetch` : branche
    /// locale d'abord (une branche non poussée, ou en avance sur `origin`), puis tag, SHA (complet ou
    /// abrégé), et enfin branche distante déjà récupérée.
    public func resolveLocal(_ ref: String, in ream: Ream) throws -> String {
        guard Ream.isValidRef(ref) else { throw OrigamiError.invalidName("référence Git « \(ref) »") }
        var candidates = ["refs/heads/\(ref)", "refs/tags/\(ref)", "refs/remotes/origin/\(ref)"]
        if ref.count >= 7, ref.count <= 64, ref.allSatisfy(\.isHexDigit) { candidates.insert(ref, at: 0) }
        for candidate in candidates {
            if let sha = try? GitRepository.git(["rev-parse", "--verify", "--quiet", "\(candidate)^{commit}"], in: ream.path)
                .trimmingCharacters(in: .whitespacesAndNewlines), Ream.isSHA(sha) {
                return sha
            }
        }
        throw OrigamiError.notFound("référence \(ref) dans \(ream.name)")
    }

    /// Source de remplacement d'un service construit (`--service <service>=<valeur>`), pour un bac à
    /// sable seulement. `value` est soit un dossier (absolu, `~/…`, ou relatif à `directory` ; sous le
    /// dossier personnel, sans `..`, liens résolus), soit une référence Git résolue dans le dépôt
    /// local du service (voir `resolveLocal`). Rien n'est jamais écrit dans le dossier.
    /// - Parameter directory: dossier courant pour un chemin relatif (nil : chemins relatifs refusés).
    public func sourceOverride(service: String, recipe: BuildRecipe, value: String, home: String,
                               directory: String?) throws -> SourceOverride {
        let ream = try ream(recipe.repository)
        if Self.looksLikePath(value) {
            return .folder(try Self.validatedFolder(value, home: home, directory: directory, ream: ream))
        }
        do {
            return .commit(try resolveLocal(value, in: ream))
        } catch {
            throw SourceOverrideError(
                .refNotFound,
                "\(service) : référence « \(value) » introuvable dans le dépôt local \(ream.name) (ni branche locale, ni tag, ni commit).",
                fix: ["git branch --list (dans le dépôt \(ream.name)) pour voir les branches locales",
                      "origami sandbox up --service \(service)=<dossier du worktree>"])
        }
    }

    /// Une valeur de `--service` désigne-t-elle un dossier plutôt qu'une référence Git ?
    public static func looksLikePath(_ value: String) -> Bool {
        value.hasPrefix("/") || value.hasPrefix("~") || value.hasPrefix("./") || value.hasPrefix("../") || value == "." || value == ".."
    }

    /// Dossier existant sous le dossier personnel, chemin réel (liens résolus). Pour un dépôt lié qui
    /// est un sous-dossier d'un dépôt Git (monorepo), le même sous-dossier du dossier fourni est
    /// retenu s'il existe : on peut donner la racine d'un worktree.
    static func validatedFolder(_ value: String, home: String, directory: String?, ream: Ream) throws -> String {
        func refuse(_ reason: String) -> SourceOverrideError {
            SourceOverrideError(.invalidFolder, "Dossier « \(value) » refusé : \(reason).",
                                fix: ["indiquer le chemin absolu d'un dossier existant sous \(home)"])
        }
        var path = value
        if path == "~" { path = home } else if path.hasPrefix("~/") { path = home + path.dropFirst(1) }
        if path.split(separator: "/").contains("..") { throw refuse("« .. » interdit dans le chemin") }
        if !path.hasPrefix("/") {
            guard let directory else { throw refuse("chemin absolu attendu") }
            path = directory + "/" + path
        }
        let real = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
        let realHome = URL(fileURLWithPath: home).resolvingSymlinksInPath().standardizedFileURL.path
        guard real.hasPrefix(realHome + "/") else { throw refuse("hors du dossier personnel (liens résolus)") }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: real, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw refuse("ce n'est pas un dossier existant")
        }
        // Monorepo : le dépôt lié est un sous-dossier de son dépôt Git.
        if let top = try? GitRepository(path: ream.path).root {
            let topReal = URL(fileURLWithPath: top).resolvingSymlinksInPath().standardizedFileURL.path
            let reamReal = URL(fileURLWithPath: ream.path).resolvingSymlinksInPath().standardizedFileURL.path
            if reamReal.hasPrefix(topReal + "/") {
                let nested = real + "/" + reamReal.dropFirst(topReal.count + 1)
                var nestedIsDirectory: ObjCBool = false
                if FileManager.default.fileExists(atPath: nested, isDirectory: &nestedIsDirectory), nestedIsDirectory.boolValue {
                    return nested
                }
            }
        }
        return real
    }

    /// Le dossier est-il un dossier de travail (ou un worktree) du même dépôt Git que le dépôt lié ?
    /// Règle des agents (MCP) : ils ne donnent qu'un worktree du dépôt du service.
    public static func sharesRepository(_ folder: String, with ream: Ream) -> Bool {
        func common(_ path: String) -> String? {
            guard let text = try? GitRepository.git(["rev-parse", "--path-format=absolute", "--git-common-dir"], in: path) else { return nil }
            return URL(fileURLWithPath: text.trimmingCharacters(in: .whitespacesAndNewlines)).resolvingSymlinksInPath().standardizedFileURL.path
        }
        guard let mine = common(folder), let theirs = common(ream.path) else { return false }
        return mine == theirs
    }
}
