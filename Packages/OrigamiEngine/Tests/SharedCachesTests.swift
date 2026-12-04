import Foundation
import Testing
@testable import OrigamiEngine

@Test func packageInstallsGetASharedCacheMount() throws {
    let dockerfile = """
    FROM node:22-alpine AS builder
    RUN corepack enable && corepack prepare pnpm@10.24.0 --activate
    WORKDIR /app
    COPY package.json pnpm-lock.yaml ./
    RUN pnpm install --frozen-lockfile
    COPY . .
    RUN pnpm run build
    FROM node:22-alpine AS production
    RUN rm -rf /usr/local/lib/node_modules/npm /usr/local/bin/yarn /usr/local/bin/yarnpkg
    USER nestjs
    RUN npm ci
    """
    let enriched = try #require(SharedCaches.enrich(dockerfile, scope: "Shop"))
    let runs = enriched.split(separator: "\n").filter { $0.hasPrefix("RUN") }
    #expect(runs[1] == "RUN --mount=type=cache,id=origami-shop-pnpm,target=/root/.local/share/pnpm/store,sharing=shared pnpm install --frozen-lockfile")
    // Ni corepack, ni pnpm run, ni un chemin qui contient « yarn » ; rien sous un autre utilisateur.
    #expect(!runs[0].contains("--mount") && !runs[2].contains("--mount") && !runs[3].contains("--mount"))
    #expect(runs[4] == "RUN npm ci")
}

@Test func multilineInstructionsAndExistingMountsAreHandled() throws {
    let dockerfile = "FROM python:3.12\nRUN apt-get update && \\\n    pip install -r requirements.txt\nRUN --mount=type=cache,target=/root/.npm npm ci\n"
    let enriched = try #require(SharedCaches.enrich(dockerfile, scope: "Shop"))
    #expect(enriched.contains("RUN --mount=type=cache,id=origami-shop-pip,target=/root/.cache/pip,sharing=shared apt-get update && \\\n    pip install"))
    #expect(enriched.contains("RUN --mount=type=cache,target=/root/.npm npm ci"))
    #expect(SharedCaches.enrich("FROM alpine\nRUN echo bonjour\n", scope: "shop") == nil)
}

@Test func baseImagesSkipStagesScratchAndArguments() {
    let dockerfile = """
    FROM node:22-alpine AS builder
    FROM --platform=linux/amd64 node:22-trixie-slim AS production
    FROM builder AS tests
    FROM scratch
    FROM node:${VERSION}
    FROM node:22-alpine
    """
    #expect(SharedCaches.baseImages(dockerfile) == ["node:22-alpine", "node:22-trixie-slim"])
}

@Test func applicationBuildsKeepTheirCompilerCacheAcrossBranches() throws {
    let dockerfile = """
    FROM node:22-alpine AS builder
    WORKDIR /srv
    COPY package.json pnpm-lock.yaml ./
    RUN pnpm install --frozen-lockfile
    COPY . .
    RUN pnpm run build
    RUN echo fin
    """
    let tools = SharedCaches.BuildTools(next: ["apps/web"], turbo: true, unit: "origami/shop-web")
    let enriched = try #require(SharedCaches.enrich(dockerfile, scope: "Shop", tools: tools))
    let runs = enriched.split(separator: "\n").filter { $0.hasPrefix("RUN") }
    #expect(runs[0].contains("id=origami-shop-pnpm") && !runs[0].contains(".next"))
    #expect(runs[1] == "RUN --mount=type=cache,id=origami-shop-shop-web-next-apps-web,target=/srv/apps/web/.next/cache,sharing=locked "
        + "--mount=type=cache,id=origami-shop-shop-web-turbo,target=/srv/.turbo/cache,sharing=locked pnpm run build")
    #expect(runs[2] == "RUN echo fin")
    // Sans outil reconnu, une construction reste telle quelle.
    #expect(SharedCaches.enrich("FROM node\nRUN npm run build\n", scope: "shop") == nil)
}

@Test func theOfficialSyntaxDirectiveIsLeftToTheBuiltInFrontend() {
    #expect(SharedCaches.withoutOfficialSyntax("# syntax=docker/dockerfile:1.7\nFROM node:22\n") == "FROM node:22\n")
    #expect(SharedCaches.withoutOfficialSyntax("# escape=`\n# syntax = docker.io/docker/dockerfile:1\nFROM alpine") == "# escape=`\nFROM alpine")
    // Frontend tiers, directive après une instruction, ou pas de directive : rien à retirer.
    #expect(SharedCaches.withoutOfficialSyntax("# syntax=example.com/custom:1\nFROM alpine") == nil)
    #expect(SharedCaches.withoutOfficialSyntax("FROM alpine\n# syntax=docker/dockerfile:1.7") == nil)
    #expect(SharedCaches.withoutOfficialSyntax("FROM alpine") == nil)
}
