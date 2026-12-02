---
description: Ce qu'un agent IA peut faire avec Origami, comment il s'y connecte, et les limites qui protègent votre Mac.
---

# IA et tests : vue d'ensemble

Origami donne à un agent IA, ou à un script de test, des environnements complets qu'il peut créer, modifier, tester et détruire sans jamais toucher à votre environnement de travail. Tout ce qu'il fait est versionné, signé et réversible.

```
            ┌────────────── Mac ──────────────────────────────────────────┐
 agent IA ──┤ origami mcp ─┐                                              │
 script   ──┤ origami CLI ─┴─► catalogue (branches, commits)              │
            │                  │                                          │
            │                  ▼                                          │
            │            moteur Origami ── vsock ──► VM Linux + Docker    │
            │   localhost:32768 ◄── relais ──────── bac à sable feature/x │
            │   localhost:8080  ◄── relais ──────── branche active (main) │
            └─────────────────────────────────────────────────────────────┘
```

## Ce que peut faire un agent

| Besoin | Outils MCP | Équivalent CLI |
|---|---|---|
| Comprendre un environnement | `list_projects`, `list_branches`, `show_config`, `history`, `diff` | `project list`, `branch`, `show`, `log`, `diff` |
| Proposer un changement | `create_branch`, `commit_config`, `request_open` | `branch create`, `commit`, `request open` |
| Tester une branche de bout en bout | `sandbox_check`, `sandbox_create`, `sandbox_exec`, `sandbox_http`, `sandbox_destroy`, `logs` | `sandbox check`, `sandbox up`, `sandbox exec`, `sandbox http`, `sandbox down` |
| Vérifier une demande de fusion | `request_test`, `request_show` | `request test`, `request show` |
| Démarrer ou arrêter des branches | `start_branches`, `stop_branches` | `up`, `down` |
| Endormir ou réveiller des branches | `branch_sleep`, `branch_wake`, `branch_cost` | `sleep`, `wake`, `cost` |
| Réinitialiser des données entre deux tests | `snapshot_create`, `snapshot_list`, `snapshot_restore` | `snapshot`, `snapshot list`, `restore --with-data` |
| Observer le moteur | `engine_status`, `containers`, `logs` | `docker ps`, `docker logs` |

La liste complète, avec arguments et résultats, est dans [Outils MCP](/ai/tools).

## Deux façons de se connecter

- **Par MCP** (recommandé) : `origami mcp` est un serveur Model Context Protocol sur l'entrée et la sortie standard. Claude Code, Claude Desktop et tout client MCP le lancent comme un sous-processus. Voir [Serveur MCP](/ai/mcp).
- **Par la CLI** : toutes les opérations existent en ligne de commande ; `origami sandbox up --json` et `sandbox list --json` donnent une sortie JSON stable pour les scripts. Voir [Tests e2e en script et en CI](/ai/e2e).

Dans les deux cas, le moteur doit être démarré (app Origami, ou `origami-engine run`) pour tout ce qui fait tourner des conteneurs. Les opérations de versionnement (branches, commits, diff, demandes) fonctionnent sans lui.

## Le bac à sable, cœur des tests e2e

Un [bac à sable](/ai/sandboxes) est une copie isolée et jetable d'une branche, d'un tag ou d'un commit : réseau propre, volumes neufs, ports libres choisis par le moteur et renvoyés sous forme d'URL. Plusieurs bacs à sable tournent en parallèle sans se gêner, et sans gêner la branche active de l'utilisateur.

```bash
origami sandbox up --project shop feature/checkout --json
# { "id": "F32C9C9B-…", "services": [ { "name": "api", "urls": { "80/tcp": "http://localhost:32768" } } ] }
origami sandbox down F32C9C9B-DA2D-493F-A685-908B5ED32C80
```

## Un exemple de session

> « Teste la branche feature/checkout de shop dans un bac à sable avec Playwright, puis ouvre une demande de fusion si tout passe. »

L'agent enchaîne :

1. `sandbox_create {project: "shop", ref: "feature/checkout"}` et note `id` et `urls` ;
2. lance Playwright contre l'URL de `api`, en réessayant une trentaine de secondes le temps que le service accepte les connexions ;
3. en cas d'échec, lit `logs` pour chaque service du bac à sable ;
4. appelle **toujours** `sandbox_destroy {id}` ;
5. si tout passe, `request_open` vers `main`, puis `request_test` ;
6. s'arrête là si `main` est protégée : la fusion revient à un humain.

## Garde-fous

Un agent ne fusionne jamais dans une branche protégée, ne peut ni ajouter de montage du Mac ni de référence de secret, ni modifier un service qui en utilise, et les journaux qu'il lit sont expurgés des valeurs secrètes. Ses actions sont signées `agent:<nom>` dans l'historique et l'audit. Le détail est dans [Garde-fous](/ai/guardrails).

## Pour les modèles

Un index au format [llms.txt](/ai/llms-txt) résume Origami pour un modèle de langage et pointe vers les pages utiles ; `llms-full.txt` contient toute la documentation dans un seul fichier.
