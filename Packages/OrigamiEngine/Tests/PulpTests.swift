import Foundation
import Testing
@testable import OrigamiEngine

private func folder(_ files: [String: String]) throws -> String {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("origami-pulp-\(UUID().uuidString)").path
    for (path, content) in files {
        let full = root + "/" + path
        try FileManager.default.createDirectory(atPath: (full as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try content.write(toFile: full, atomically: true, encoding: .utf8)
    }
    return root
}

@Test func manifestsSkipInstalledPackagesAndKeepYarnReleases() throws {
    let root = try folder([
        "package.json": "{}", "pnpm-lock.yaml": "lock", "pnpm-workspace.yaml": "packages: [apps/*]",
        "apps/web/package.json": "{}", "apps/web/src/index.ts": "code",
        "node_modules/next/package.json": "{}", ".yarn/releases/yarn-4.cjs": "yarn", "patches/next+15.patch": "diff",
    ])
    let manifests = Pulp.manifests(in: root)
    #expect(Set(manifests.keys) == ["package.json", "pnpm-lock.yaml", "pnpm-workspace.yaml", "apps/web/package.json",
                                    ".yarn/releases/yarn-4.cjs", "patches/next+15.patch"])
    #expect(Pulp.packageFolders(manifests) == [".", "apps/web"])
}

@Test func extrasListTheReferenceManifestsTheBranchDropped() {
    let base = ["package.json": Data("a".utf8), "apps/old/package.json": Data("o".utf8)]
    let branch = ["package.json": Data("b".utf8)]
    let files = Pulp.extras(base: base, branch: branch)
    #expect(files[".origami/pulp/base/package.json"] == Data("a".utf8))
    #expect(files[".origami/pulp/base/apps/old/package.json"] != nil)
    #expect(files[".origami/pulp/branch/package.json"] == Data("b".utf8))
    #expect(String(decoding: files[".origami/pulp/branch/.origami-pulp-stale"]!, as: UTF8.self) == "apps/old/package.json\n")
    // Sans référence : la branche des deux côtés, rien de périmé.
    let alone = Pulp.extras(base: nil, branch: branch)
    #expect(alone[".origami/pulp/base/package.json"] == Data("b".utf8))
    #expect(alone[".origami/pulp/branch/.origami-pulp-stale"]?.isEmpty == true)
}

private let generated = """
# Dockerfile généré par Origami pour web (Next.js, node).
# Le dépôt n'en contient pas : ce texte vit dans la configuration du projet, pas dans le dépôt.
FROM node:22-slim
WORKDIR /app
COPY . .
RUN npm ci
RUN npx prisma generate
ENV HOST=0.0.0.0 PORT=3000
EXPOSE 3000
CMD ["npm", "run", "dev"]

"""

@Test func earlierGeneratedRecipesAreLayered() throws {
    let layered = try #require(Pulp.layered(generated, manifests: ["package.json": Data(#"{"scripts":{"prepare":"husky"}}"#.utf8)]))
    #expect(layered.contains("""
    COPY .origami/pulp/base/ ./
    RUN npm ci
    COPY .origami/pulp/branch/ ./
    RUN while IFS= read -r f; do rm -f -- "$f"; done < .origami-pulp-stale && rm -f .origami-pulp-stale && npm install --no-audit --no-fund
    COPY . .
    RUN npx prisma generate
    """))
    #expect(Pulp.isLayered(layered))
    #expect(Pulp.layered(layered, manifests: [:]) == nil)
    // Un script d'installation qui lit le code garde l'installation après la copie.
    #expect(Pulp.layered(generated, manifests: ["package.json": Data(#"{"scripts":{"postinstall":"node scripts/setup.js"}}"#.utf8)]) == nil)
    // Un Dockerfile du dépôt n'est jamais réécrit.
    #expect(Pulp.layered("FROM node\nCOPY . .\nRUN npm ci", manifests: [:]) == nil)
}

@Test func liveRecipeDropsTheCodeAndKeepsWhatFollowsAsStartup() throws {
    let layered = try #require(Pulp.layered(generated, manifests: [:]))
    let parts = try #require(Pulp.dependencyRecipe(layered))
    #expect(!parts.dockerfile.contains("COPY . ."))
    #expect(parts.dockerfile.contains("RUN npm ci"))
    #expect(parts.dockerfile.contains("CMD [\"npm\", \"run\", \"dev\"]"))
    #expect(parts.setup == ["npx prisma generate"])
    #expect(parts.command == ["npm", "run", "dev"])
    #expect(Pulp.dependencyRecipe(generated) == nil)
}

@Test func frameworksAreFoundByTheirConfiguration() throws {
    let root = try folder(["apps/web/next.config.mjs": "", "apps/api/nest-cli.json": "{}", "node_modules/x/next.config.js": ""])
    let found = Pulp.frameworks(in: root)
    #expect(found.next == ["apps/web"])
    #expect(found.nest == ["apps/api"])
}

@Test func extrasJoinTheArchiveAndTheFingerprint() throws {
    let root = try folder(["Dockerfile": "FROM node", "src/a.js": "x"])
    let plain = try BuildContext(directory: root).fingerprint(dockerfile: "Dockerfile")
    let context = try BuildContext(directory: root, extras: [".origami/pulp/base/package.json": Data("{}".utf8)])
    #expect(try context.fingerprint(dockerfile: "Dockerfile") != plain)
    let codeless = try BuildContext(directory: root, inline: "FROM node", extras: [".origami/pulp/base/package.json": Data("{}".utf8)], codeless: true)
    #expect(codeless.entries.isEmpty)
    // Sans code, l'empreinte ne dépend pas du dossier : deux branches au même verrou partagent l'image.
    let other = try folder(["Dockerfile": "FROM node", "src/a.js": "changed"])
    let twin = try BuildContext(directory: other, inline: "FROM node", extras: [".origami/pulp/base/package.json": Data("{}".utf8)], codeless: true)
    #expect(try codeless.fingerprint(dockerfile: "Dockerfile") == twin.fingerprint(dockerfile: "Dockerfile"))
}
