import Foundation
import OrigamiCore
import OrigamiDomain
import Testing
@testable import OrigamiPrecrease

extension Precrease {
    /// Dockerfile généré d'un service (nil : recette du dépôt ou image).
    func inline(_ name: String) -> String? {
        spec(name)["build"]?.objectValue?["dockerfileInline"]?.stringValue
    }
    func stack(_ name: String) -> PrecreaseReport.Stack? {
        report.stacks.first { $0.service == name }
    }
    var containerNames: [String] {
        sketch.facets.filter { $0.kind == .container }.map(\.name)
    }
}

/// Contenu et dates de modification de tous les fichiers d'un dossier : l'analyse ne doit rien y écrire.
func snapshot(_ root: String) -> [String: Date] {
    var result: [String: Date] = [:]
    let enumerator = FileManager.default.enumerator(atPath: root)
    while let path = enumerator?.nextObject() as? String {
        let attributes = try? FileManager.default.attributesOfItem(atPath: (root as NSString).appendingPathComponent(path))
        result[path] = attributes?[.modificationDate] as? Date
    }
    return result
}

// MARK: - Node.js

@Test func nextAppWithoutDockerfileGetsAGeneratedRecipeAndTheFolderIsUntouched() throws {
    let fixture = try Fixture([
        "package.json": #"{"name": "boutique", "scripts": {"dev": "next dev", "build": "next build"}, "dependencies": {"next": "15.0.0", "react": "19.0.0"}, "engines": {"node": ">=20"}}"#,
        "pnpm-lock.yaml": "lockfileVersion: '9.0'\n",
        ".env.example": "JWT_SECRET=supersecretvalue123\nSITE_NAME=Boutique\n",
    ])
    let before = snapshot(fixture.root)
    let result = try Precreaser.analyze([fixture.stock("boutique")])
    #expect(snapshot(fixture.root) == before)
    #expect(result.containerNames == ["boutique"])
    let dockerfile = try #require(result.inline("boutique"))
    #expect(dockerfile.contains("FROM node:22-slim\n"))
    #expect(dockerfile.contains("RUN corepack enable\n"))
    #expect(dockerfile.contains("RUN pnpm install --frozen-lockfile\n"))
    #expect(dockerfile.contains("ENV HOST=0.0.0.0 PORT=3000\n"))
    #expect(dockerfile.contains(#"CMD ["pnpm", "run", "dev"]"#))
    #expect(!dockerfile.contains("supersecretvalue123"))
    let build = try #require(result.spec("boutique")["build"]?.objectValue)
    #expect(build["context"] == "." && build["dockerfile"] == "Dockerfile.origami")
    #expect(result.spec("boutique")["ports"] == .array(["3000:3000/tcp"]))
    #expect(result.env("boutique")["JWT_SECRET"] == "secret:jwt-secret")
    let stack = try #require(result.stack("boutique"))
    #expect(stack.framework == "Next.js" && stack.language == "Node.js" && stack.packageManager == "pnpm")
    #expect(stack.recipe == "Dockerfile généré (node:22-slim)")
    #expect(stack.evidence.contains("package.json : dependencies.next"))
    #expect(stack.evidence.contains("pnpm-lock.yaml → pnpm"))
    #expect(result.report.repositories.first?.generated == ["."])
    #expect(result.report.services.first?.build == "boutique:. (Dockerfile généré)")
    #expect(!result.everything.contains("supersecretvalue123"))
}

@Test func viteListensOnAllInterfacesAndScriptPortWins() throws {
    let fixture = try Fixture([
        "front/package.json": #"{"scripts": {"dev": "vite --port 5180"}, "devDependencies": {"vite": "5.4.0"}}"#,
        "front/package-lock.json": "{}",
        "front/.nvmrc": "v20.11.0\n",
    ])
    let result = try Precreaser.analyze([fixture.stock("site")])
    let dockerfile = try #require(result.inline("front"))
    #expect(dockerfile.contains("FROM node:20-slim\n"))
    #expect(dockerfile.contains("RUN npm ci\n"))
    #expect(dockerfile.contains(#"CMD ["npm", "run", "dev", "--", "--host", "0.0.0.0"]"#))
    #expect(result.spec("front")["ports"] == .array(["5180:5180/tcp"]))
    #expect(result.spec("front")["build"]?.objectValue?["context"] == "front")
}

@Test func prismaProviderAndDependenciesBringTheirServices() throws {
    let fixture = try Fixture([
        "package.json": #"{"scripts": {"start:dev": "nest start --watch"}, "dependencies": {"@nestjs/core": "10.0.0", "@prisma/client": "5.0.0", "ioredis": "5.0.0", "kafkajs": "2.0.0", "@elastic/elasticsearch": "8.0.0", "minio": "8.0.0"}, "devDependencies": {"prisma": "5.0.0"}}"#,
        "yarn.lock": "",
        "prisma/schema.prisma": "datasource db {\n  provider = \"mysql\"\n  url = env(\"DATABASE_URL\")\n}\n",
    ])
    let result = try Precreaser.analyze([fixture.stock("api")])
    #expect(result.containerNames == ["api", "elasticsearch", "kafka", "minio", "mysql", "redis"])
    let dockerfile = try #require(result.inline("api"))
    #expect(dockerfile.contains("apt-get install -y --no-install-recommends openssl"))
    #expect(dockerfile.contains("RUN yarn prisma generate\n"))
    #expect(dockerfile.contains(#"CMD ["yarn", "run", "start:dev"]"#))
    let env = result.env("api")
    #expect(env["DATABASE_URL"] == "mysql://root:secret:mysql-root-password@mysql:3306/app")
    #expect(env["REDIS_URL"] == "redis://redis:6379")
    #expect(env["KAFKA_BROKERS"] == "kafka:9092")
    #expect(env["ELASTICSEARCH_URL"] == "http://elasticsearch:9200")
    #expect(env["S3_ENDPOINT"] == "http://minio:9000")
    #expect(result.env("kafka")["KAFKA_ADVERTISED_LISTENERS"] == "PLAINTEXT://kafka:9092")
    #expect(result.spec("minio")["command"] == .array(["server", "/data", "--console-address", ":9001"]))
    #expect(result.env("minio")["MINIO_ROOT_PASSWORD"] == "secret:minio-root-password")
    #expect(result.spec("kafka")["mounts"] == nil)
    let mysql = try #require(result.report.datastores.first { $0.service == "mysql" })
    #expect(mysql.inferred && mysql.usedBy == ["api"])
    #expect(mysql.evidence.contains("prisma/schema.prisma : provider mysql"))
    let dependencies = Set(result.facet(.container, "api")?.dependsOn ?? [])
    #expect(dependencies.isSuperset(of: ["container/mysql", "container/redis", "container/kafka"]))
}

// MARK: - Monorepo

@Test func pnpmTurboMonorepoSeparatesAppsFromLibrariesAndWiresFrontToApi() throws {
    let fixture = try Fixture([
        "package.json": #"{"name": "acme", "private": true, "devDependencies": {"turbo": "2.0.0"}}"#,
        "pnpm-workspace.yaml": "packages:\n  - \"apps/*\"\n  - \"packages/*\"\n",
        "pnpm-lock.yaml": "",
        "turbo.json": "{}",
        "apps/web/package.json": #"{"name": "@acme/web", "scripts": {"dev": "next dev"}, "dependencies": {"next": "15.0.0", "@acme/ui": "workspace:*"}}"#,
        "apps/web/.env.example": "NEXT_PUBLIC_API_URL=http://localhost:4000\nAPI_INTERNAL_URL=http://localhost:4000/v1\n",
        "apps/api/package.json": #"{"name": "@acme/api", "scripts": {"dev": "tsx watch src/main.ts"}, "dependencies": {"express": "4.0.0", "pg": "8.0.0"}}"#,
        "apps/api/.env.example": "PORT=4000\nCORS_ORIGIN=http://localhost:3000\nFRONTEND_INTERNAL_URL=http://localhost:3000\n",
        "packages/ui/package.json": #"{"name": "@acme/ui", "main": "dist/index.js", "scripts": {"build": "tsup", "dev": "tsup --watch"}, "dependencies": {"react": "19.0.0"}}"#,
        "packages/config/package.json": #"{"name": "@acme/config"}"#,
    ])
    let result = try Precreaser.analyze([fixture.stock("acme")])
    #expect(result.containerNames == ["api", "postgres", "web"])
    let repository = try #require(result.report.repositories.first)
    #expect(repository.layout.contains("espaces de travail pnpm (pnpm-workspace.yaml)"))
    #expect(repository.layout.contains("Turborepo (turbo.json)"))
    #expect(Set(result.report.libraries.map(\.folder)) == ["packages/ui", "packages/config"])

    // Installation à la racine de l'espace de travail, lancement dans le dossier de l'application.
    let api = try #require(result.inline("api"))
    #expect(api.contains("COPY .origami/pulp/base/ ./\nRUN pnpm install --frozen-lockfile\n"))
    #expect(api.contains("&& pnpm install --frozen-lockfile\nCOPY . .\nWORKDIR /app/apps/api\n"))
    #expect(result.spec("api")["build"]?.objectValue?["context"] == ".")
    #expect(result.spec("api")["ports"] == .array(["4000:4000/tcp"]))
    #expect(result.env("api")["DATABASE_URL"] == "postgres://postgres:secret:postgres-password@postgres:5432/app")

    // Le navigateur garde l'adresse publiée sur le Mac ; le serveur appelle l'API par son nom.
    #expect(result.env("web")["NEXT_PUBLIC_API_URL"] == "http://localhost:4000")
    #expect(result.env("web")["API_INTERNAL_URL"] == "http://api:4000/v1")
    #expect(result.report.links.contains(.init(from: "web", to: "api", variable: "NEXT_PUBLIC_API_URL", browser: true)))
    #expect(result.report.links.contains(.init(from: "web", to: "api", variable: "API_INTERNAL_URL", browser: false)))
    #expect(result.facet(.container, "web")?.dependsOn == ["container/api"])
    // Une origine CORS est l'adresse du front vue par le navigateur : elle n'est pas réécrite.
    #expect(result.env("api")["CORS_ORIGIN"] == "http://localhost:3000")
    #expect(result.report.links.contains(.init(from: "api", to: "web", variable: "CORS_ORIGIN", browser: true)))
    // Une variable interne vise le conteneur du front ; la dépendance circulaire n'est pas ajoutée.
    #expect(result.env("api")["FRONTEND_INTERNAL_URL"] == "http://web:3000")
    #expect(result.report.links.contains(.init(from: "api", to: "web", variable: "FRONTEND_INTERNAL_URL")))
    #expect(result.facet(.container, "api")?.dependsOn == ["container/postgres"])
    let postgres = try #require(result.report.datastores.first)
    #expect(postgres.service == "postgres" && postgres.usedBy == ["api"])
    #expect(postgres.evidence.contains("dépendance pg (apps/api/package.json)"))
}

@Test func frontFolderFindsAComposeApiOfAnotherRepositoryByItsPublishedPort() throws {
    let back = try Fixture([
        "compose.yaml": "services:\n  api:\n    build: .\n    ports:\n      - \"4000:8080\"\n",
        "Dockerfile": "FROM golang:1.23\n",
    ])
    let front = try Fixture([
        "package.json": #"{"scripts": {"dev": "vite"}, "devDependencies": {"vite": "5.0.0"}}"#,
        ".env.example": "VITE_API_URL=http://localhost:4000\nSSR_API_URL=http://localhost:4000/v1\nANALYTICS_URL=http://localhost:9999\n",
    ])
    let result = try Precreaser.analyze([back.stock("back"), front.stock("front")])
    // Le navigateur tourne sur le Mac : il garde le port publié. Le serveur appelle le conteneur.
    #expect(result.env("front")["VITE_API_URL"] == "http://localhost:4000")
    #expect(result.env("front")["SSR_API_URL"] == "http://api:8080/v1")
    #expect(result.env("front")["ANALYTICS_URL"] == "http://localhost:9999")
    #expect(result.report.links == [
        .init(from: "front", to: "api", variable: "SSR_API_URL"),
        .init(from: "front", to: "api", variable: "VITE_API_URL", browser: true),
    ])
    #expect(result.facet(.container, "front")?.dependsOn == ["container/api"])
    #expect(result.report.inferred.contains("front.SSR_API_URL : localhost:4000 → api:8080"))
}

@Test func selfOrAmbiguousLocalhostAddressesAreLeftAlone() throws {
    let fixture = try Fixture([
        "web/package.json": #"{"scripts": {"dev": "next dev"}, "dependencies": {"next": "15.0.0"}}"#,
        "web/.env.example": "NEXT_PUBLIC_SITE_URL=http://localhost:3000\nAPI_URL=http://localhost:3001\n",
        "api/package.json": #"{"scripts": {"dev": "node --watch server.js"}, "dependencies": {"fastify": "4.0.0"}}"#,
        "api/.env.example": "PORT=3001\n",
        "admin/package.json": #"{"scripts": {"dev": "next dev -p 3001"}, "dependencies": {"next": "15.0.0"}}"#,
    ])
    // admin et api publient tous deux 3001 : on ne devine pas lequel est visé.
    let result = try Precreaser.analyze([fixture.stock("shop")])
    #expect(result.env("web")["API_URL"] == "http://localhost:3001")
    #expect(result.env("web")["NEXT_PUBLIC_SITE_URL"] == "http://localhost:3000")
    #expect(result.report.links.isEmpty)
}

@Test func npmWorkspacesWithoutLockfileBuildFromTheRoot() throws {
    let fixture = try Fixture([
        "package.json": #"{"workspaces": ["services/*"]}"#,
        "services/billing/package.json": #"{"scripts": {"start": "node index.js"}, "dependencies": {"amqplib": "0.10.0"}}"#,
    ])
    let result = try Precreaser.analyze([fixture.stock("platform")])
    #expect(result.containerNames == ["billing", "rabbitmq"])
    #expect(result.spec("billing")["build"]?.objectValue?["context"] == ".")
    #expect(try #require(result.inline("billing")).contains("RUN npm install\n# Dépendances de cette branche"))
    #expect(try #require(result.inline("billing")).contains("COPY . .\nWORKDIR /app/services/billing\n"))
    #expect(result.env("billing")["RABBITMQ_URL"] == "amqp://guest:guest@rabbitmq:5672")
    #expect(result.report.repositories.first?.layout == ["espaces de travail npm (package.json : workspaces)"])
}

@Test func onlyLibrariesIsStillNothingToImport() throws {
    let fixture = try Fixture([
        "package.json": #"{"name": "lib", "main": "index.js", "scripts": {"build": "tsc"}}"#,
        "pyproject.toml": "[project]\nname = \"outil\"\ndependencies = [\"requests\"]\n",
    ])
    #expect(throws: PrecreaseError.self) { try Precreaser.analyze([fixture.stock("lib")]) }
}

// MARK: - Python

@Test func fastapiAppFindsItsModuleAndNativeDependencies() throws {
    let fixture = try Fixture([
        "requirements.txt": "fastapi==0.115.0\nuvicorn[standard]\npsycopg2==2.9.9\nredis>=5\n",
        "app/main.py": "from fastapi import FastAPI\n\napp = FastAPI(title=\"api\")\n",
        ".python-version": "3.11.9\n",
        ".env.example": "DATABASE_URL=postgresql://user:pass@localhost:5432/api\n",
    ])
    let result = try Precreaser.analyze([fixture.stock("api")])
    #expect(result.containerNames == ["api", "postgres", "redis"])
    let dockerfile = try #require(result.inline("api"))
    #expect(dockerfile.contains("FROM python:3.11-slim\n"))
    #expect(dockerfile.contains("build-essential libpq-dev"))
    #expect(dockerfile.contains("RUN pip install --no-cache-dir -r requirements.txt\n"))
    #expect(dockerfile.contains(#"CMD ["uvicorn", "app.main:app", "--host", "0.0.0.0", "--port", "8000", "--reload"]"#))
    #expect(result.spec("api")["ports"] == .array(["8000:8000/tcp"]))
    #expect(result.env("api")["REDIS_URL"] == "redis://redis:6379")
    #expect(result.stack("api")?.evidence.contains("app/main.py : application FastAPI") == true)
    // La base de l'exemple de l'application est gardée, pas celle du conteneur.
    #expect(result.env("api")["DATABASE_URL"]?.hasSuffix("@postgres:5432/api") == true)
}

@Test func djangoReadsItsDatabaseEngineAndDbHostVariables() throws {
    let fixture = try Fixture([
        "backend/pyproject.toml": "[project]\nname = \"site\"\nrequires-python = \">=3.10\"\ndependencies = [\"django>=5\", \"psycopg[binary]\"]\n",
        "backend/uv.lock": "",
        "backend/manage.py": "import django\n",
        "backend/site/settings.py": "DATABASES = {'default': {'ENGINE': 'django.db.backends.postgresql', 'HOST': os.environ['DB_HOST']}}\n",
        "backend/.env.example": "DB_HOST=localhost\nDB_PORT=5432\nDB_NAME=site\nDB_USER=site\nDB_PASSWORD=Sup3rS3cret!\nDEBUG=true\nLEGACY_CONN=Sup3rS3cret!\n",
    ])
    let result = try Precreaser.analyze([fixture.stock("site")])
    #expect(result.containerNames == ["backend", "postgres"])
    let dockerfile = try #require(result.inline("backend"))
    #expect(dockerfile.contains("FROM python:3.12-slim\n"))
    #expect(dockerfile.contains("uv sync --frozen"))
    #expect(dockerfile.contains("UV_PROJECT_ENVIRONMENT=/usr/local"))
    #expect(dockerfile.contains(#"CMD ["python", "manage.py", "runserver", "0.0.0.0:8000"]"#))
    let env = result.env("backend")
    #expect(env["DB_HOST"] == "postgres")
    #expect(env["DB_PORT"] == "5432")
    #expect(env["DB_NAME"] == "app")
    #expect(env["DB_USER"] == "postgres")
    #expect(env["DB_PASSWORD"] == "secret:postgres-password")
    #expect(env["DEBUG"] == "true")
    #expect(env["DATABASE_URL"] == nil)
    // Le mot de passe d'exemple n'est pas repris, et sa recopie reste masquée.
    #expect(env["LEGACY_CONN"] == "secret:db-password")
    #expect(!result.everything.contains("Sup3rS3cret!"))
    #expect(result.report.links.contains(.init(from: "backend", to: "postgres", variable: "DB_HOST")))
    let postgres = try #require(result.report.datastores.first)
    #expect(postgres.evidence.contains("backend/site/settings.py : django.db.backends.postgresql"))
}

@Test func flaskWithPoetry() throws {
    let fixture = try Fixture([
        "pyproject.toml": "[tool.poetry.dependencies]\npython = \"^3.12\"\nflask = \"^3.0\"\npymongo = \"^4\"\n",
        "poetry.lock": "",
        "server.py": "from flask import Flask\napp = Flask(__name__)\n",
    ])
    let result = try Precreaser.analyze([fixture.stock("notes")])
    #expect(result.containerNames == ["mongo", "notes"])
    let dockerfile = try #require(result.inline("notes"))
    #expect(dockerfile.contains("poetry install --no-root"))
    #expect(dockerfile.contains(#"CMD ["flask", "--app", "server:app", "run", "--host", "0.0.0.0", "--port", "5000", "--debug"]"#))
    #expect(result.env("notes")["MONGODB_URI"] == "mongodb://mongo:27017/app")
}

// MARK: - Go, Ruby, PHP, Java, Rust

@Test func goModuleWithSeveralCommands() throws {
    let fixture = try Fixture([
        "go.mod": "module github.com/acme/orders\n\ngo 1.22.3\n\nrequire (\n\tgithub.com/gin-gonic/gin v1.10.0\n\tgithub.com/jackc/pgx/v5 v5.6.0\n)\n",
        "cmd/api/main.go": "package main\n",
        "cmd/worker/main.go": "package main\n",
        "internal/store/store.go": "package store\n",
    ])
    let result = try Precreaser.analyze([fixture.stock("orders")])
    #expect(result.containerNames == ["api", "postgres", "worker"])
    let api = try #require(result.inline("api"))
    #expect(api.contains("FROM golang:1.22\n"))
    #expect(api.contains("RUN go build -o /usr/local/bin/api ./cmd/api\n"))
    #expect(api.contains(#"CMD ["api"]"#))
    #expect(result.spec("api")["ports"] == .array(["8080:8080/tcp"]))
    #expect(result.spec("worker")["ports"] == nil)
    #expect(result.stack("api")?.framework == "Gin")
    #expect(result.env("worker")["DATABASE_URL"] != nil)
}

@Test func railsAndLaravel() throws {
    let rails = try Fixture([
        "Gemfile": "source 'https://rubygems.org'\nruby \"3.2.2\"\ngem 'rails', '~> 7.1'\ngem \"pg\"\ngem 'sidekiq'\n",
        "bin/rails": "#!/usr/bin/env ruby\n",
        "package.json": #"{"scripts": {"build": "esbuild app/javascript/*.*"}, "devDependencies": {"esbuild": "0.20.0"}}"#,
    ])
    let result = try Precreaser.analyze([rails.stock("blog")])
    #expect(result.containerNames == ["blog", "postgres", "redis"])
    let dockerfile = try #require(result.inline("blog"))
    #expect(dockerfile.contains("FROM ruby:3.2-slim\n"))
    #expect(dockerfile.contains("libpq-dev"))
    #expect(dockerfile.contains(#"CMD ["bin/rails", "server", "-b", "0.0.0.0", "-p", "3000"]"#))

    let laravel = try Fixture([
        "composer.json": #"{"require": {"php": "^8.2", "laravel/framework": "^11.0", "predis/predis": "^2.0"}}"#,
        ".env.example": "APP_KEY=\nDB_CONNECTION=pgsql\nDB_HOST=127.0.0.1\nDB_PORT=5432\nDB_DATABASE=laravel\nDB_USERNAME=root\nDB_PASSWORD=\nREDIS_HOST=127.0.0.1\n",
        "package.json": #"{"scripts": {"dev": "vite"}, "devDependencies": {"vite": "5.0.0"}}"#,
    ])
    let php = try Precreaser.analyze([laravel.stock("crm")])
    #expect(php.containerNames == ["crm", "postgres", "redis"])
    let recipe = try #require(php.inline("crm"))
    #expect(recipe.contains("FROM php:8.2-cli\n"))
    #expect(recipe.contains("COPY --from=composer:2 /usr/bin/composer /usr/bin/composer\nRUN docker-php-ext-install zip pdo_pgsql\n"))
    #expect(recipe.contains(#"CMD ["php", "artisan", "serve", "--host=0.0.0.0", "--port=8000"]"#))
    let env = php.env("crm")
    #expect(env["DB_HOST"] == "postgres" && env["DB_DATABASE"] == "app" && env["DB_USERNAME"] == "postgres")
    #expect(env["DB_PASSWORD"] == "secret:postgres-password")
    #expect(env["REDIS_HOST"] == "redis")
    #expect(env["APP_KEY"] == "secret:app-key")
    #expect(php.stack("crm")?.evidence.contains("package.json : outils front (Vite) de l'application") == true)
}

@Test func springBootAndRust() throws {
    let spring = try Fixture([
        "pom.xml": "<project><properties><java.version>17</java.version></properties><dependencies><dependency><artifactId>spring-boot-starter-web</artifactId></dependency><dependency><groupId>org.postgresql</groupId><artifactId>postgresql</artifactId></dependency><dependency><artifactId>spring-kafka</artifactId></dependency></dependencies></project>",
        "src/main/resources/application.properties": "server.port=8081\n",
    ])
    let java = try Precreaser.analyze([spring.stock("billing")])
    #expect(java.containerNames == ["billing", "kafka", "postgres"])
    let recipe = try #require(java.inline("billing"))
    #expect(recipe.contains("FROM maven:3.9-eclipse-temurin-17\n"))
    #expect(recipe.contains(#"CMD ["mvn", "-q", "spring-boot:run"]"#))
    #expect(java.spec("billing")["ports"] == .array(["8081:8081/tcp"]))

    let crate = try Fixture([
        "Cargo.toml": "[package]\nname = \"gateway\"\nversion = \"0.1.0\"\n\n[dependencies]\naxum = \"0.7\"\nredis = \"0.25\"\n",
        "Cargo.lock": "",
        "src/main.rs": "fn main() {}\n",
    ])
    let rust = try Precreaser.analyze([crate.stock("gateway")])
    #expect(rust.containerNames == ["gateway", "redis"])
    #expect(try #require(rust.inline("gateway")).contains(#"CMD ["cargo", "run"]"#))
    #expect(rust.spec("gateway")["ports"] == .array(["3000:3000/tcp"]))
}

// MARK: - Dockerfile non standard, Dockerfile et manifestes mêlés

@Test func dockerfileVariantsAndNamedDockerfiles() throws {
    let fixture = try Fixture([
        "Dockerfile.dev": "FROM node:22\nEXPOSE 3000\n",
        "Dockerfile.prod": "FROM node:22\nEXPOSE 80\n",
        "api.Dockerfile": "FROM golang:1.22\nEXPOSE 8080\n",
        "worker.dockerfile": "FROM python:3.12\n",
    ])
    let result = try Precreaser.analyze([fixture.stock("app")])
    #expect(result.containerNames == ["api", "app", "worker"])
    #expect(result.spec("app")["build"]?.objectValue?["dockerfile"] == "Dockerfile.dev")
    #expect(result.spec("api")["build"]?.objectValue?["dockerfile"] == "api.Dockerfile")
    #expect(result.spec("api")["ports"] == .array(["8080:8080/tcp"]))
    #expect(result.report.ignored.contains { $0.file == "app/Dockerfile.prod" && $0.reason.contains("Dockerfile.dev retenu") })
}

@Test func dockerfileFolderKeepsItsRecipeAndOtherAppsAreGenerated() throws {
    let fixture = try Fixture([
        "api/Dockerfile": "FROM node:22\n",
        "api/package.json": #"{"scripts": {"start": "node main.js"}, "dependencies": {"express": "4.0.0", "mongoose": "8.0.0"}}"#,
        "web/package.json": #"{"scripts": {"dev": "vite"}, "dependencies": {"vite": "5.0.0"}}"#,
    ])
    let result = try Precreaser.analyze([fixture.stock("app")])
    #expect(result.containerNames == ["api", "mongo", "web"])
    #expect(result.inline("api") == nil)
    #expect(result.inline("web") != nil)
    #expect(result.stack("api")?.recipe == "Dockerfile du dépôt (api/Dockerfile)")
    #expect(result.stack("api")?.framework == "Express")
    // Sans EXPOSE, le port vient du framework ; la base vient de la dépendance mongoose.
    #expect(result.spec("api")["ports"] == .array(["3000:3000/tcp"]))
    #expect(result.env("api")["MONGODB_URI"] == "mongodb://mongo:27017/app")
}

// MARK: - Compose

@Test func composeLinksFromVariablesAndWhatItLeavesOut() throws {
    let fixture = try Fixture([
        "compose.yaml": """
        services:
          api:
            build: ./api
            environment:
              DATABASE_URL: postgres://app:app@db:5432/app
          worker:
            build: ./worker
            environment:
              API_URL: http://api:8080
              QUEUE_HOST: db
          db:
            image: postgres:16
        """,
        "api/Dockerfile": "FROM node:22\n",
        "api/package.json": #"{"scripts": {"dev": "nest start --watch"}, "dependencies": {"@nestjs/core": "10.0.0"}}"#,
        "worker/Dockerfile": "FROM node:22\n",
        "admin/Dockerfile": "FROM nginx\n",
        "docs-site/package.json": #"{"scripts": {"dev": "astro dev"}, "dependencies": {"astro": "4.0.0"}}"#,
    ])
    let result = try Precreaser.analyze([fixture.stock("shop")])
    #expect(result.containerNames == ["api", "db", "worker"])
    #expect(result.facet(.container, "api")?.dependsOn == ["container/db"])
    #expect(result.facet(.container, "worker")?.dependsOn == ["container/api", "container/db"])
    #expect(result.report.links.map { "\($0.from)→\($0.to):\($0.variable)" } == ["api→db:DATABASE_URL", "worker→api:API_URL", "worker→db:QUEUE_HOST"])
    #expect(result.report.stacks.map(\.service) == ["api"])
    #expect(result.stack("api")?.recipe == "Compose (compose.yaml)")
    let db = try #require(result.report.datastores.first)
    #expect(db.service == "db" && db.kind == "postgres" && !db.inferred && db.usedBy == ["api", "worker"])
    #expect(result.report.ignored.contains { $0.file == "shop/admin/Dockerfile" && $0.reason.hasPrefix("Dockerfile non utilisé") })
    #expect(result.report.warnings.contains("shop/docs-site (Astro) n'est pas construit par le fichier Compose : non importé"))
    // Aucun Dockerfile généré quand un Compose décrit déjà le projet.
    #expect(result.inline("api") == nil)
}

@Test func editsFollowTheArchitecture() throws {
    let fixture = try Fixture([
        "web/package.json": #"{"scripts": {"dev": "next dev"}, "dependencies": {"next": "15.0.0"}}"#,
        "web/.env.example": "API_URL=http://localhost:8080\n",
        "api/go.mod": "module api\n\ngo 1.23\n\nrequire github.com/redis/go-redis/v9 v9.0.0\n",
        "api/main.go": "package main\n",
    ])
    let result = try Precreaser.analyze([fixture.stock("app")])
    #expect(result.env("web")["API_URL"] == "http://api:8080")
    let edited = try result.editing(PrecreaseEdits(renamed: ["api": "backend"]))
    #expect(edited.env("web")["API_URL"] == "http://backend:8080")
    #expect(edited.report.links.contains(.init(from: "web", to: "backend", variable: "API_URL")))
    #expect(edited.report.stacks.map(\.service).sorted() == ["backend", "web"])
    #expect(edited.report.datastores.first?.usedBy == ["backend"])
    let without = try result.editing(PrecreaseEdits(excluded: ["web"]))
    #expect(without.report.stacks.map(\.service) == ["api"])
    #expect(!without.report.links.contains { $0.from == "web" })
}

// MARK: - Détails

@Test func workspaceGlobsAndKitVariables() {
    #expect(FiberReader.glob("apps/*", matches: "apps/web"))
    #expect(!FiberReader.glob("apps/*", matches: "apps/web/nested"))
    #expect(FiberReader.glob("./packages/**", matches: "packages/a/b"))
    #expect(FiberReader.scriptPort("next dev -p 4000") == 4000)
    #expect(FiberReader.scriptPort("PORT=4100 node server.js") == 4100)
    #expect(FiberReader.scriptPort("vite --port=5174") == 5174)
    #expect(FiberReader.scriptPort("vite build") == nil)
    #expect(Kit.wanted(key: "DATABASE_URL", value: "", preferred: [.mysql]) == .mysql)
    #expect(Kit.wanted(key: "DATABASE_URL", value: "file:./dev.db") == nil)
    #expect(Kit.wanted(key: "S3_ENDPOINT", value: "https://s3.eu-west-3.amazonaws.com") == nil)
    #expect(Kit.wanted(key: "KAFKA_BOOTSTRAP_SERVERS", value: "localhost:9092") == .kafka)
    #expect(Kit.wantedHost(key: "DB_HOST", values: Dotenv(parsing: "DB_CONNECTION=sqlite\n")) == nil)
    #expect(Kit.wantedHost(key: "DB_HOST", values: Dotenv(parsing: "DB_PORT=3306\n")) == .mysql)
    #expect(Kit.wantedHost(key: "SMTP_HOST", values: Dotenv()) == nil)
    #expect(DockerfileName.matches("api.Dockerfile") && DockerfileName.matches("Dockerfile.dev") && !DockerfileName.matches("Dockerfile.dockerignore"))
}

@Test func unsafeFolderNamesAreNeverPutInAGeneratedDockerfile() throws {
    let fixture = try Fixture([
        "we b/package.json": #"{"scripts": {"dev": "next dev"}, "dependencies": {"next": "15.0.0"}}"#,
    ])
    #expect(throws: PrecreaseError.self) { try Precreaser.analyze([fixture.stock("x")]) }
}

@Test func installsBeforeTheFullCopyAreReported() {
    #expect(DockerfileReader.installsAfterFullCopy("FROM node:22\nWORKDIR /app\nCOPY . .\nRUN npm ci\nCMD [\"node\", \"main.js\"]"))
    #expect(!DockerfileReader.installsAfterFullCopy("FROM node:22\nCOPY package*.json ./\nRUN npm ci\nCOPY . .\nRUN npm run build"))
    #expect(!DockerfileReader.installsAfterFullCopy("FROM node:22\nCOPY .origami/pulp/base/ ./\nRUN npm ci\nCOPY . ."))
    #expect(!DockerfileReader.installsAfterFullCopy("FROM golang\nCOPY . .\nRUN go build"))
}

@Test func nodeRecipesInstallTheReferenceThenTheBranchBeforeTheCode() throws {
    let fixture = try Fixture([
        "package.json": #"{"scripts": {"dev": "next dev", "prepare": "husky"}, "dependencies": {"next": "15.0.0"}}"#,
        "package-lock.json": "{}",
    ])
    let dockerfile = try #require(try Precreaser.analyze([fixture.stock("web")]).inline("web"))
    #expect(dockerfile.contains("""
    WORKDIR /app
    # Dépendances de la branche de référence (main) : une couche commune à toutes les branches.
    COPY .origami/pulp/base/ ./
    RUN npm ci
    # Dépendances de cette branche : seuls les paquets qui diffèrent de la référence.
    COPY .origami/pulp/branch/ ./
    RUN while IFS= read -r f; do rm -f -- "$f"; done < .origami-pulp-stale && rm -f .origami-pulp-stale && npm install --no-audit --no-fund
    COPY . .
    """))

    // Un postinstall qui lance un fichier du dépôt : installation après la copie du code.
    let scripted = try Fixture([
        "package.json": #"{"scripts": {"dev": "next dev", "postinstall": "node scripts/setup.js"}, "dependencies": {"next": "15.0.0"}}"#,
        "package-lock.json": "{}",
    ])
    let plain = try #require(try Precreaser.analyze([scripted.stock("web")]).inline("web"))
    #expect(plain.contains("COPY . .\nRUN npm ci\n") && !plain.contains(".origami/pulp"))
}


@Test func applicationsKeepTheirOwnDatabaseAndParameters() {
    #expect(Kit.keepingDatabase("postgres://admin:secret:pw@postgres:5432/config",
                                from: "postgresql://admin:x@localhost:5432/credits?schema=public")
        == "postgres://admin:secret:pw@postgres:5432/credits?schema=public")
    #expect(Kit.keepingDatabase("postgres://admin@postgres:5432/config", from: "postgresql://admin@localhost:5432")
        == "postgres://admin@postgres:5432/config")
    #expect(Kit.keepingDatabase("postgres://admin@postgres:5432/config", from: nil) == "postgres://admin@postgres:5432/config")
    #expect(Kit.wantedHost(key: "VALKEY_HOST", values: Dotenv(entries: [])) == .redis)
}

@Test func aDockerfileInASubfolderThatCopiesRootFilesBuildsFromTheRoot() throws {
    let fixture = try Fixture([
        ".storybook/Dockerfile": "FROM node:22\nWORKDIR /app\nCOPY package.json pnpm-lock.yaml ./\nCOPY vendor/ ./vendor/\nRUN pnpm install\n",
        "vendor/lib/package.json": "{}",
        "package.json": "{}",
        "pnpm-lock.yaml": "",
    ])
    let result = try Precreaser.analyze([fixture.stock("ui")])
    let build = try #require(result.sketch.facets.first { $0.kind == .container }?.spec?.objectValue?["build"]?.objectValue)
    #expect(build["context"] == .string(".") && build["dockerfile"] == .string(".storybook/Dockerfile"))
    #expect(DockerfileReader.copiedSources("COPY --from=build /app/out ./\nCOPY ./vendor/ ./v/\nADD https://x/y z\nCOPY *.json ./") == ["vendor"])
}
