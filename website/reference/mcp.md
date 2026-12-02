---
description: Référence de la commande origami mcp, le serveur Model Context Protocol pour les agents IA.
---

# mcp

`origami mcp` lance le serveur [Model Context Protocol](/ai/mcp) d'Origami : un agent IA y trouve 35 outils pour gérer projets, branches, commits, demandes de fusion, bacs à sable, sommeil des branches et instantanés de données.

```text
USAGE: origami mcp [--portfolio <portfolio>]
```

| Option | Rôle | Défaut |
|---|---|---|
| `--portfolio <portfolio>` | Catalogue SQLite (ou `ORIGAMI_PORTFOLIO`) | `~/Library/Application Support/Origami/portfolio.sqlite` |

Pas d'option `--project` : chaque outil reçoit le projet en argument.

## Transport

| Propriété | Valeur |
|---|---|
| Transport | stdio : JSON-RPC 2.0, un message par ligne sur l'entrée standard, une réponse par ligne sur la sortie standard |
| Version du protocole | `2025-06-18` (le serveur reprend celle que demande le client) |
| Méthodes | `initialize`, `ping`, `tools/list`, `tools/call` ; les notifications sont ignorées |
| Serveur | `{"name": "origami", "title": "Origami", "version": "0.1.0"}` |

```bash
printf '%s\n' \
  '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18"}}' \
  '{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"list_projects","arguments":{}}}' \
  | origami mcp
```

Une ligne qui n'est pas du JSON reçoit une erreur `-32700` (« JSON invalide ») ; une méthode inconnue, `-32601`.

## Identité de l'agent

Tout ce que fait le serveur est signé `agent:<nom>` dans l'historique, les commentaires et l'audit, où `<nom>` vient de la variable `ORIGAMI_ACTOR` (par défaut `mcp`) :

```bash
ORIGAMI_ACTOR=claude origami mcp      # actions signées agent:claude
```

## Déclaration dans un client

```bash
claude mcp add origami -- /chemin/vers/origami mcp
```

Le moteur doit être démarré pour les outils qui font tourner des conteneurs. La configuration des clients, la liste des outils et les garde-fous sont détaillés dans :

- [Serveur MCP](/ai/mcp)
- [Outils MCP](/ai/tools)
- [Garde-fous](/ai/guardrails)
