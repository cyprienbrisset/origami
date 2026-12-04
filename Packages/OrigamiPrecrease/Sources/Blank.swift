import Foundation
import OrigamiCore

/// Un flan : le service tel qu'on l'a lu, avant d'en faire une face de la configuration.
/// Les noms (dépendances, volumes, réseaux) y sont encore **locaux** à son fichier d'origine.
struct Blank {
    struct Build: Hashable {
        /// Contexte relatif à la racine du dépôt.
        var context: String
        /// Dockerfile relatif au contexte.
        var dockerfile: String = "Dockerfile"
        var args: [String: String] = [:]
        var target: String?
        /// Dockerfile généré par Origami (dépôt sans Dockerfile), jamais écrit dans le dépôt.
        var inline: String?
        /// Dépôt voisin qui porte le contexte (`context: ../token-service` dans le Compose d'un dépôt
        /// d'outils) ; nil : le dépôt du service.
        var repository: String?
    }

    /// Variable voisine d'une variable d'hôte (`DB_PASSWORD` à côté de `DB_HOST`).
    struct CredentialLink: Hashable {
        var kit: Kit
        var role: Kit.Credential
    }

    var name: String
    var repository: String
    /// Fichier d'origine, relatif au dépôt (ou `déduit`).
    var source: String
    /// Portée des noms locaux : services, volumes et réseaux d'un même fichier se voient entre eux.
    var scope: String
    /// Dossier d'origine dans le dépôt (sert de préfixe en cas de collision dans un monorepo).
    var folder: String

    var image: String?
    var build: Build?
    var ports: [String] = []
    var env: [String: String] = [:]
    var command: [String]?
    var entrypoint: [String]?
    var restart: String?
    var healthcheck: JSONValue?
    /// `spec.resources` : `memory`, `cpu`.
    var resources: [String: String] = [:]
    /// Profils Compose du service : il est proposé mais pas importé par défaut.
    var profiles: [String] = []
    /// Point de montage → volume local.
    var volumeMounts: [String: String] = [:]
    /// Point de montage → (chemin absolu dans le dépôt, lecture seule).
    var bindMounts: [String: (path: String, readOnly: Bool)] = [:]
    var networks: [String] = []
    var dependsOn: [String] = []
    /// Variables à relier à un service standard (`DATABASE_URL` → postgres), remplies à l'assemblage.
    var links: [String: Kit] = [:]
    /// Valeur d'exemple de chaque variable reliée (`DATABASE_URL=…/credits?schema=public`) : seule sa base et
    /// ses paramètres sont repris dans l'adresse du service (voir `Kit.keepingDatabase`), jamais écrite telle quelle.
    var linkExamples: [String: String] = [:]
    /// Variables d'hôte (`DB_HOST`) à relier au nom d'un service standard.
    var hostLinks: [String: Kit] = [:]
    /// Variables voisines d'une variable d'hôte, remplies avec les identifiants du service standard.
    var credentialLinks: [String: CredentialLink] = [:]
    var inferred = false
    /// Pile technique lue dans les manifestes (package.json, pyproject.toml…), si elle est connue.
    var fiber: Fiber?
    /// Les adresses `localhost:<port>` de l'environnement viennent d'un fichier d'exemple écrit pour
    /// le Mac : elles peuvent être redirigées vers le service qui écoute sur ce port.
    var rewritesLocalhost = false
    /// Fichier d'exemple dont viennent les variables (`apps/api/.env.example`).
    var exampleFile: String?
}

/// Ensemble des flans d'un fichier (ou d'un dépôt sans compose) et des volumes/réseaux qu'il déclare.
struct BlankSet {
    var blanks: [Blank] = []
    var volumes: Set<String> = []
    var networks: Set<String> = []
}

enum ShellWords {
    /// Découpe une commande comme le fait Compose (guillemets simples et doubles, `\`), sans rien interpréter.
    static func split(_ text: String) -> [String] {
        var words: [String] = []
        var current = ""
        var inWord = false
        var quote: Character?
        var escaped = false
        for character in text {
            if escaped {
                current.append(character)
                escaped = false
                continue
            }
            if character == "\\" && quote != "'" {
                escaped = true
                inWord = true
                continue
            }
            if let open = quote {
                if character == open { quote = nil } else { current.append(character) }
                continue
            }
            if character == "\"" || character == "'" {
                quote = character
                inWord = true
            } else if character.isWhitespace {
                if inWord { words.append(current) }
                current = ""
                inWord = false
            } else {
                current.append(character)
                inWord = true
            }
        }
        if inWord { words.append(current) }
        return words
    }
}
