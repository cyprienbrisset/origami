import Foundation
import OrigamiCore
import Testing
@testable import OrigamiPrecrease

@Test func scalarsStayText() throws {
    let value = try FoldingPaper.load(Data("a: 22:22\nb: yes\nc: ~\nd: 'null'\ne: 010\n".utf8))
    #expect(value == .object(["a": "22:22", "b": "yes", "c": .null, "d": "null", "e": "010"]))
}

@Test func mergeKeysAreApplied() throws {
    let value = try FoldingPaper.load(Data("""
    base: &b {x: 1, y: 2}
    more: &m {z: 3}
    use:
      <<: [*b, *m]
      y: 9
    """.utf8))
    #expect(value.objectValue?["use"] == .object(["x": "1", "y": "9", "z": "3"]))
}

@Test func billionLaughsIsRefused() throws {
    var yaml = "a0: &a0 [x, x, x, x, x, x, x, x, x, x]\n"
    for level in 1...8 {
        let refs = Array(repeating: "*a\(level - 1)", count: 10).joined(separator: ", ")
        yaml += "a\(level): &a\(level) [\(refs)]\n"
    }
    #expect(throws: FoldingPaper.Failure.tooComplex) { try FoldingPaper.load(Data(yaml.utf8)) }
}

@Test func selfReferencingAliasIsRefused() throws {
    #expect(throws: FoldingPaper.Failure.self) { try FoldingPaper.load(Data("a: &a [*a]\n".utf8)) }
}

@Test func hugeFilesAndDeepNestingAreRefused() throws {
    #expect(throws: FoldingPaper.Failure.tooLarge(FoldingPaper.maxBytes + 1)) {
        try FoldingPaper.load(Data(repeating: 0x20, count: FoldingPaper.maxBytes + 1))
    }
    let deep = String(repeating: "[", count: 100) + String(repeating: "]", count: 100)
    #expect(throws: FoldingPaper.Failure.tooDeep) { try FoldingPaper.load(Data(deep.utf8)) }
}

@Test func invalidYAMLErrorDoesNotQuoteTheLine() throws {
    do {
        _ = try FoldingPaper.load(Data("ok: 1\npassword: \"hunter2\n  bad: [".utf8))
        Issue.record("YAML invalide accepté")
    } catch {
        #expect(!error.localizedDescription.contains("hunter2"))
        #expect(error.localizedDescription.contains("YAML invalide"))
    }
}

@Test func dotenvParsing() {
    let env = Dotenv(parsing: "# c\nA=1\nexport B=\"deux mots\"\nC='x # y'\nD=val # commentaire\n1BAD=x\nA=3\n")
    #expect(env.keys == ["B", "C", "D", "A"])
    #expect(env["A"] == "3" && env["B"] == "deux mots" && env["C"] == "x # y" && env["D"] == "val")
}

@Test func interpolationForms() {
    let interpolator = Interpolator(values: Dotenv(entries: [("A", "a"), ("EMPTY", "")])) { $0 == "TOKEN" ? "token" : nil }
    #expect(interpolator.interpolate("${A}-$A-${B:-def}-${EMPTY:-vide}-${EMPTY-garde}-$$A").text == "a-a-def-vide--$A")
    let outcome = interpolator.interpolate("Bearer ${TOKEN} ${MISSING}")
    #expect(outcome.text == "Bearer secret:token ")
    #expect(outcome.missing == ["MISSING"])
}

@Test func sensitiveNames() {
    for name in ["POSTGRES_PASSWORD", "JWT_SECRET", "STRIPE_API_KEY", "GITHUB_TOKEN", "SECRETKEY", "SENTRY_DSN", "db_pass", "AWS_SECRET_ACCESS_KEY"] {
        #expect(Watermark.isSensitive(name), "\(name)")
    }
    for name in ["POSTGRES_PASSWORD_FILE", "DATABASE_URL", "LOG_LEVEL", "KEYCLOAK_URL", "PORT", "TOKEN_URL", "MONKEY"] {
        #expect(!Watermark.isSensitive(name), "\(name)")
    }
    #expect(Watermark.secretName("POSTGRES_PASSWORD") == "postgres-password")
}

@Test func shellWordsSplitting() {
    #expect(ShellWords.split(#"sh -c "echo 'a b'" c\ d"#) == ["sh", "-c", "echo 'a b'", "c d"])
}
