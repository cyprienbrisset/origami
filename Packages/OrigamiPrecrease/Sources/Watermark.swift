import Foundation

/// Filigrane : reconnaît ce qui ressemble à un secret (nom de variable, mot de passe dans une URL)
/// pour qu'aucune valeur sensible lue dans un dépôt ne soit copiée dans une configuration.
public enum Watermark {
    /// Segments de nom (séparés par `_`, `-` ou `.`) qui signalent une valeur sensible.
    static let sensitiveSegments: Set<String> = [
        "PASSWORD", "PASSWD", "PASS", "PWD", "SECRET", "SECRETS", "TOKEN", "TOKENS", "KEY", "APIKEY",
        "CREDENTIAL", "CREDENTIALS", "PRIVATE", "SALT", "DSN", "PASSPHRASE", "COOKIE", "SIGNATURE",
    ]

    /// Vrai si le nom de la variable désigne probablement un secret (`POSTGRES_PASSWORD`,
    /// `JWT_SECRET`, `STRIPE_API_KEY`, `GITHUB_TOKEN`…). Un nom qui désigne un **fichier**
    /// (`POSTGRES_PASSWORD_FILE`) ou une **URL publique** n'en est pas un.
    public static func isSensitive(_ name: String) -> Bool {
        let segments = name.uppercased().split { $0 == "_" || $0 == "-" || $0 == "." }.map(String.init)
        guard let last = segments.last, !["FILE", "PATH", "DIR", "URL", "ENDPOINT", "HOST", "PORT"].contains(last) else { return false }
        // CORS_CREDENTIALS est un interrupteur du navigateur, pas un identifiant.
        if segments == ["CORS", "CREDENTIALS"] { return false }
        if segments.contains(where: sensitiveSegments.contains) { return true }
        // Noms collés : SECRETKEY, APITOKEN, DBPASSWORD.
        let joined = segments.joined()
        return ["PASSWORD", "SECRET", "TOKEN", "APIKEY", "PRIVATEKEY", "ACCESSKEY"].contains { joined.contains($0) }
    }

    /// Vrai si la variable désigne un identifiant (`POSTGRES_USER`, `MONGO_INITDB_ROOT_USERNAME`,
    /// `KEYCLOAK_ADMIN`) : un nom, jamais un secret, même quand le mot de passe d'exemple lui est égal
    /// (`admin`/`admin`). Le remplacer par le secret le rendrait aléatoire dans un bac à sable aux
    /// secrets générés, alors que les URL de connexion gardent le nom en clair.
    /// Il faut aussi que la valeur ressemble à un nom (court, sans espace ni `:`/`@`/`{`) : une clé ou
    /// un JSON rangé dans une telle variable reste masqué.
    public static func isIdentity(_ name: String, value: String) -> Bool {
        guard !isSensitive(name) else { return false }
        let last = name.uppercased().split { $0 == "_" || $0 == "-" || $0 == "." }.last.map(String.init) ?? ""
        guard ["USER", "USERNAME", "ADMIN"].contains(last) else { return false }
        return value.range(of: #"^[A-Za-z0-9._-]{1,32}$"#, options: .regularExpression) != nil
    }

    /// Dernier segment d'un nom de réglage (durée, taille, mode, interrupteur…), jamais d'un secret.
    static let settingSuffixes: Set<String> = [
        "ENABLED", "ENABLE", "DISABLED", "DISABLE", "REQUIRED", "MODE", "TTL", "LENGTH", "DRIFT", "LIFESPAN",
        "TIMEOUT", "EXPIRY", "EXPIRES", "EXPIRATION", "INTERVAL", "DURATION", "STRICT",
    ]

    /// Interrupteur : jamais un secret, quel que soit le nom de la variable.
    public static func isBoolean(_ value: String?) -> Bool {
        guard let value = value?.trimmingCharacters(in: .whitespaces).lowercased() else { return false }
        return ["true", "false", "yes", "no", "on", "off"].contains(value)
    }

    /// Valeur de réglage : interrupteur, nombre ou durée (`true`, `0`, `15m`, `3600s`).
    public static func isTrivialValue(_ value: String?) -> Bool {
        guard let value = value?.trimmingCharacters(in: .whitespaces), !value.isEmpty else { return false }
        if isBoolean(value) { return true }
        return value.range(of: #"^-?[0-9]+(\.[0-9]+)?[a-zA-Z]{0,2}$"#, options: .regularExpression) != nil
    }

    /// Valeur d'exemple (`change-me`, `your-secret-here`, `<token>`) : on n'en déduit aucun lien
    /// entre deux variables qui la partagent.
    public static func isPlaceholder(_ value: String?) -> Bool {
        guard let value = value?.lowercased(), !value.isEmpty else { return true }
        let markers = ["change", "your", "xxx", "example", "placeholder", "replace", "todo", "dummy", "fixme", "<", "{{", "secret", "password", "default"]
        return markers.contains { value.contains($0) }
    }

    /// Variable à traiter comme un secret. Dans le doute, c'en est un : un faux secret ne coûte
    /// qu'une saisie, une fuite ne se rattrape pas. Seules exceptions : un interrupteur (`true`), et
    /// un nom de réglage (`JWT_SECRET_MIN_LENGTH`, `API_KEY_CACHE_TTL`) AVEC une valeur de réglage.
    public static func isSecret(_ name: String, value: String?) -> Bool {
        guard isSensitive(name), !isBoolean(value) else { return false }
        let last = name.uppercased().split { $0 == "_" || $0 == "-" || $0 == "." }.last.map(String.init) ?? ""
        if settingSuffixes.contains(last), isTrivialValue(value) { return false }
        return true
    }

    /// Nom de secret Origami tiré d'un nom de variable : `POSTGRES_PASSWORD` → `postgres-password`.
    public static func secretName(_ variable: String) -> String {
        let mapped = variable.lowercased().map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" }
        let name = String(mapped).split(separator: "-").joined(separator: "-")
        return String((name.isEmpty ? "secret" : name).prefix(63))
    }

    /// Mot de passe d'une URL (`postgres://user:motdepasse@db:5432/app`) : son étendue dans le texte.
    /// Une référence `secret:` déjà en place n'en est pas un.
    static func urlPassword(in text: String) -> Range<String.Index>? {
        guard let scheme = text.range(of: "://") else { return nil }
        let authorityEnd = text[scheme.upperBound...].firstIndex { $0 == "/" || $0 == "?" || $0 == "#" } ?? text.endIndex
        let authority = text[scheme.upperBound..<authorityEnd]
        guard let at = authority.lastIndex(of: "@"), let colon = authority[..<at].firstIndex(of: ":") else { return nil }
        let password = text.index(after: colon)..<at
        guard !password.isEmpty, !text[password].hasPrefix("secret:"), !text[password].hasPrefix("$") else { return nil }
        return password
    }
}

/// Registre des secrets d'une analyse. Les valeurs lues ne servent qu'à reconnaître les mêmes
/// valeurs ailleurs (un mot de passe recopié dans une URL) : elles ne sortent jamais du registre.
final class SecretLedger {
    struct Use: Hashable, Comparable {
        let name: String
        let usage: String
        static func < (lhs: Use, rhs: Use) -> Bool { (lhs.name, lhs.usage) < (rhs.name, rhs.usage) }
    }

    private var valueByName: [String: String] = [:]
    /// Secrets dont la valeur vient d'une variable sensible (PASSWORD, SECRET, TOKEN, KEY…) ou d'un
    /// mot de passe d'URL : toute recopie de cette valeur, quelle que soit sa longueur, est remplacée.
    private var sensitiveNames: Set<String> = []
    private(set) var uses: Set<Use> = []

    /// Enregistre une valeur et renvoie le nom du secret qui la remplace. Un même nom avec une autre
    /// valeur reçoit un nom distinct, préfixé par `owner`. `sensitive` : la valeur vient d'une variable
    /// sensible (cas général) ; sinon, une valeur égale ailleurs n'est pas considérée comme une fuite.
    func register(variable: String, value: String?, owner: String, usage: String, sensitive: Bool = true) -> String {
        // Même valeur déjà connue : même secret (un mot de passe recopié n'en fait pas deux),
        // sauf pour une valeur d'exemple, que des secrets distincts partagent par hasard.
        if let value, !Watermark.isPlaceholder(value), let existing = name(forValue: value) {
            if sensitive { sensitiveNames.insert(existing) }
            uses.insert(Use(name: existing, usage: usage))
            return existing
        }
        var name = Watermark.secretName(variable)
        if let value, !value.isEmpty, let known = valueByName[name], known != value {
            name = Watermark.secretName("\(owner)-\(variable)")
        }
        if let value, !value.isEmpty, valueByName[name] == nil { valueByName[name] = value }
        if sensitive { sensitiveNames.insert(name) }
        uses.insert(Use(name: name, usage: usage))
        return name
    }

    /// Retient une valeur sensible qui ne sera pas utilisée telle quelle (mot de passe d'exemple
    /// remplacé par celui d'un service ajouté) : ses recopies ailleurs restent reconnues et remplacées.
    func witness(variable: String, value: String?) {
        guard let value, !value.isEmpty, !Watermark.isPlaceholder(value), name(forValue: value) == nil else { return }
        var name = Watermark.secretName(variable)
        while valueByName[name] != nil { name += "-2" }
        valueByName[name] = value
        sensitiveNames.insert(name)
    }

    func use(_ name: String, usage: String) {
        uses.insert(Use(name: name, usage: usage))
    }

    /// Secret dont la valeur est exactement `value`, s'il existe (`sensitiveOnly` : parmi ceux qui
    /// viennent d'une variable sensible).
    func name(forValue value: String, sensitiveOnly: Bool = false) -> String? {
        guard !value.isEmpty, !Watermark.isBoolean(value) else { return nil }
        return valueByName.filter { $0.value == value && (!sensitiveOnly || sensitiveNames.contains($0.key)) }.keys.sorted().first
    }

    /// Remplace dans un texte les valeurs secrètes recopiées : valeur entière égale à un secret venu
    /// d'une variable sensible (quelle que soit sa longueur : `DB_PASS_COPY=pw1`, `--requirepass x`),
    /// et mot de passe d'une URL. La décision tient à l'origine du secret, jamais à la longueur.
    func scrub(_ text: String, variable: String, owner: String, usage: String) -> String {
        if text.hasPrefix("secret:") { return text }
        if !Watermark.isIdentity(variable, value: text), let name = name(forValue: text, sensitiveOnly: true) {
            use(name, usage: usage)
            return "secret:\(name)"
        }
        guard let range = Watermark.urlPassword(in: text) else { return text }
        let password = String(text[range])
        let name = name(forValue: password) ?? register(variable: "\(variable)_PASSWORD", value: password, owner: owner, usage: usage)
        use(name, usage: usage)
        return text.replacingCharacters(in: range, with: "secret:\(name)")
    }
}
