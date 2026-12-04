---
description: Configurer le serveur MCP d'Origami dans Claude Code ou un autre client, signer les actions d'un agent, et comprendre le protocole.
---

# Serveur MCP

`origami mcp` expose Origami comme une boîte à outils pour un agent IA, selon le Model Context Protocol : JSON-RPC 2.0 sur l'entrée et la sortie standard, une requête par ligne. Le client MCP lance la commande comme un sous-processus ; il n'y a ni port réseau ni démon.

## Claude Code

```bash
claude mcp add origami -- /chemin/vers/origami mcp
```

Depuis une copie du dépôt compilée avec `swift build` :

```bash
claude mcp add origami -- "$(pwd)/.build/debug/origami" mcp
```

Pour nommer l'agent dans l'historique, passez `ORIGAMI_ACTOR` :

```bash
claude mcp add origami -e ORIGAMI_ACTOR=claude -- /chemin/vers/origami mcp
```

## Fichier .mcp.json

Pour partager la configuration avec un projet, ou pour un autre client MCP (Claude Desktop, éditeurs compatibles…) :

```json
{
  "mcpServers": {
    "origami": {
      "command": "/chemin/vers/origami",
      "args": ["mcp"],
      "env": { "ORIGAMI_ACTOR": "claude" }
    }
  }
}
```

Le chemin doit être absolu : le client ne lance pas la commande depuis votre shell.

## Variables d'environnement

| Variable | Effet |
|---|---|
| `ORIGAMI_ACTOR` | Nom de l'agent. Ses actions sont signées `agent:<nom>` ; sans la variable, `agent:mcp` |
| `ORIGAMI_PORTFOLIO` | Catalogue SQLite à utiliser (par défaut celui de l'app) ; équivaut à `origami mcp --portfolio <chemin>` |

`ORIGAMI_PROJECT` n'est pas lu : chaque outil reçoit le projet en argument (`project`).

::: tip Un catalogue à part
Pour laisser un agent expérimenter sans toucher à vos projets, donnez-lui un catalogue dédié : `"args": ["mcp", "--portfolio", "/Users/vous/agent.sqlite"]`. Les conteneurs restent dans le même moteur.
:::

## Signature des actions

Tout ce que fait le serveur porte l'auteur `agent:<nom>` : commits, branches, demandes de fusion, commentaires et entrées d'audit. Un agent n'est donc jamais confondu avec un relecteur humain, et l'on retrouve facilement ses actions :

```text
$ origami log feature/redis
4b9e02a1 (feature/redis) Ajout de Redis — agent:claude, 1 déc. 2026 à 17:02
```

Le nom est nettoyé (caractères de contrôle et sauts de ligne retirés).

## Prérequis

- Le moteur doit être démarré (app Origami ou `origami-engine run`) pour les outils qui touchent aux conteneurs : `engine_status`, `start_branches`, `stop_branches`, `sandbox_*`, `containers`, `logs`, `request_test`. Sinon ils renvoient `Le moteur Origami n'est pas démarré : lancez l'application Origami ou origami-engine run.`
- Les secrets référencés par une branche doivent être dans le trousseau (`origami secret set`), ce que seul l'utilisateur peut faire.

## Le protocole

Le serveur répond aux méthodes `initialize`, `ping`, `tools/list` et `tools/call`. Les notifications (messages sans `id`, comme `notifications/initialized`) sont ignorées. Une méthode inconnue renvoie l'erreur `-32601`, une ligne qui n'est pas du JSON l'erreur `-32700`.

### Initialisation

```json
{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18"}}
```

```json
{
  "id": 1, "jsonrpc": "2.0",
  "result": {
    "capabilities": { "tools": {} },
    "instructions": "Origami fait tourner des environnements (conteneurs) sur ce Mac et les versionne comme du code : projets, branches, commits de configuration, diff, demandes de fusion. Pour des tests e2e : sandbox_create démarre une copie isolée d'une branche et renvoie les URL de ses services ; lancez vos tests contre ces URL, puis sandbox_destroy. sandbox_check dit d'avance ce qui bloquerait (secrets, références) ; tous ses secrets sont générés (le trousseau n'est jamais lu), services construit un service depuis un worktree ou une branche locale, only réduit le bac à sable. sandbox_exec (migrations, seed) et sandbox_http (en-têtes de confiance ajoutés par Origami) agissent seulement dans un bac à sable. Pour repartir de données connues entre deux tests sur une branche en marche : snapshot_create une fois, puis snapshot_restore avant chaque test (jamais sur une branche protégée). Les branches protégées (souvent main) ne peuvent pas recevoir de fusion par ce serveur : ouvrez une demande de fusion et laissez un humain fusionner.",
    "protocolVersion": "2025-06-18",
    "serverInfo": { "name": "origami", "title": "Origami", "version": "0.1.0" }
  }
}
```

Le serveur reprend la version de protocole demandée par le client (`2025-06-18` par défaut). Le champ `instructions` est le résumé que le client transmet au modèle.

### Liste des outils

`tools/list` renvoie les 38 outils avec leur schéma d'entrée :

```json
{"jsonrpc":"2.0","id":2,"method":"tools/list"}
```

```json
{"id":2,"jsonrpc":"2.0","result":{"tools":[
  {"name":"engine_status","description":"État du moteur Origami (version, ressources).",
   "inputSchema":{"type":"object","properties":{},"required":[]}},
  {"name":"create_project","description":"Créer un projet (branche main vide).",
   "inputSchema":{"type":"object","properties":{
     "kind":{"type":"string","description":"full (défaut) ou kubernetes"},
     "name":{"type":"string","description":"Nom du projet (minuscules, chiffres, -)"}},
   "required":["name"]}},
  …
]}}
```

### Appel d'un outil

```json
{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"list_branches","arguments":{"project":"shop"}}}
```

Le résultat est toujours un texte JSON dans `content[0].text` :

```json
{"id":3,"jsonrpc":"2.0","result":{"content":[{"type":"text","text":"[{\"active\":true,\"head\":\"d0ad5eed\",\"name\":\"main\",\"protected\":false,\"running\":false}]"}],"isError":false}}
```

En cas d'erreur, `isError` vaut `true` et le texte dit quoi corriger :

```json
{"id":4,"jsonrpc":"2.0","result":{"content":[{"type":"text","text":"Refusé : un agent ne peut pas ajouter de montage du Mac (/Users). Demandez à l'utilisateur de l'ajouter lui-même."}],"isError":true}}
```

### Essayer à la main

```bash
printf '%s\n' \
  '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}' \
  '{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"list_projects","arguments":{}}}' \
  | origami mcp
```

Chaque outil est décrit dans [Outils MCP](/ai/tools) ; les refus volontaires dans [Garde-fous](/ai/guardrails). Référence de la commande : [`origami mcp`](/reference/mcp).
