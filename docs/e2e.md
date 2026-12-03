# Tests e2e avec Origami

Origami donne à un agent IA ou à un script de test un environnement complet, isolé et jetable, construit à partir de n'importe quelle branche, tag ou commit. Il ne gêne en rien l'environnement de travail de l'utilisateur.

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

## Ce que garantit un bac à sable

| Propriété | Comment |
|---|---|
| Isolation | Réseau propre et volumes neufs : aucune donnée de la branche de l'utilisateur n'est lue ni modifiée |
| Pas de collision de ports | Chaque port déclaré est publié sur un port libre du Mac, les variables `localhost:<port>` sont réécrites en conséquence, et l'URL est renvoyée |
| Parallélisme | Autant de bacs à sable que nécessaire, chacun avec son identifiant |
| Fidélité | Même configuration que la référence demandée, secrets compris (lus dans le trousseau) |
| Nettoyage complet | `down` supprime conteneurs, réseau et volumes ; `down --all` supprime tout |

## Avec un agent IA (MCP)

1. Démarrer le moteur : ouvrir l'application Origami, ou lancer `origami-engine run`.
2. Déclarer le serveur MCP dans l'agent :

   ```bash
   claude mcp add origami -- "$(pwd)/.build/debug/origami" mcp
   ```

   ou, dans un fichier `.mcp.json` :

   ```json
   { "mcpServers": { "origami": { "command": "/chemin/vers/origami", "args": ["mcp"], "env": { "ORIGAMI_ACTOR": "claude" } } } }
   ```

3. Demander par exemple : « Teste la branche feature/checkout de shop dans un bac à sable avec Playwright, puis ouvre une demande de fusion si tout passe. »

L'agent enchaîne `sandbox_check` si besoin, `sandbox_create` (avec `devSecrets`, `services` ou `only` au besoin), `sandbox_exec` pour une migration ou un seed, ses tests (`sandbox_http` pour une route interne), `logs` si nécessaire, `sandbox_destroy`, puis éventuellement `request_open` et `request_test`. Pour des tests qui tournent sur une branche de travail en marche plutôt que dans un bac à sable, `snapshot_create` fige une base de référence et `snapshot_restore` la remet en place avant chaque test (jamais sur une branche protégée). La fusion dans une branche protégée reste réservée à un humain.

La référence complète des outils se trouve dans [llm.md](llm.md).

## Dans un script ou en CI locale

```bash
#!/bin/sh
set -eu
SANDBOX=$(origami sandbox up --project shop feature/checkout --json)
ID=$(echo "$SANDBOX" | jq -r .id)
trap 'origami sandbox down "$ID"' EXIT

API=$(echo "$SANDBOX" | jq -r '.services[] | select(.name=="api") | .urls["80/tcp"]')
# Laisser au service le temps d'accepter les connexions.
for i in $(seq 1 30); do curl -fs "$API/health" >/dev/null && break; sleep 1; done

BASE_URL="$API" npx playwright test
```

Exemple de sortie de `origami sandbox up --json` :

```json
{
  "id" : "F32C9C9B-DA2D-493F-A685-908B5ED32C80",
  "project" : "shop",
  "ref" : "feature/checkout",
  "services" : [
    { "name" : "api", "container" : "origami-shop-sandbox-f32c9c-api", "state" : "running",
      "urls" : { "80/tcp" : "http://localhost:32768" } },
    { "name" : "db", "container" : "origami-shop-sandbox-f32c9c-db", "state" : "running", "urls" : { } }
  ]
}
```

## Essai d'exécution d'une demande de fusion

`origami request test <n>` (outil MCP `request_test`) est le « check CI » des demandes de fusion. Il calcule l'environnement **fusionné** (source + cible), le démarre à part, vérifie que tous les services restent en marche et en bonne santé pendant 10 s, puis supprime tout. Le résultat est rattaché aux deux commits testés : un nouveau commit sur l'une des branches remet la vérification « à lancer ».

L'essai refuse de démarrer une configuration qui ajoute un montage du Mac ou un secret que la branche cible n'utilise pas déjà : une demande venue d'ailleurs ne peut pas lire vos fichiers ni vos secrets à votre insu.

## Bonnes pratiques

- Toujours détruire le bac à sable, y compris en cas d'échec (`trap … EXIT`, ou un bloc `finally`).
- Prévoir une attente active de 30 s environ avant le premier appel : `running` ne veut pas dire que le service accepte déjà les connexions.
- Ajouter un `healthcheck` dans l'image : l'essai d'exécution s'en sert.
- `origami sandbox list --json` permet de retrouver et nettoyer des bacs à sable oubliés.
