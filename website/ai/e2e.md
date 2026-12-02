---
description: Lancer des tests e2e contre un bac à sable Origami depuis un script shell, avec jq et Playwright, sur un poste ou un runner macOS.
---

# Tests e2e en script et en CI

Pas besoin d'agent IA pour profiter des bacs à sable : un script shell suffit. Le schéma est toujours le même : créer le bac à sable, récupérer les URL, attendre que les services répondent, lancer les tests, et supprimer le bac à sable quoi qu'il arrive.

## Le script de référence

```sh
#!/bin/sh
# e2e.sh <référence> : teste une branche, un tag ou un commit de shop dans un bac à sable.
set -eu
REF=${1:-main}

SANDBOX=$(origami sandbox up --project shop "$REF" --json)
ID=$(echo "$SANDBOX" | jq -r .id)
trap 'origami sandbox down "$ID"' EXIT        # nettoyage, même en cas d'échec

API=$(echo "$SANDBOX" | jq -r '.services[] | select(.name=="api") | .urls["80/tcp"]')

# Laisser au service le temps d'accepter les connexions.
for i in $(seq 1 30); do
  curl -fs "$API/health" >/dev/null && break
  sleep 1
done

BASE_URL="$API" npx playwright test
```

```bash
./e2e.sh feature/checkout
```

| Ligne | Pourquoi |
|---|---|
| `--json` | Sortie stable, lisible par `jq` |
| `trap … EXIT` | Le bac à sable est supprimé même si un test échoue ou si le script est interrompu |
| `.urls["80/tcp"]` | La clé est le port **du conteneur** déclaré dans `ports` ; la valeur, l'adresse sur le Mac |
| Boucle `curl` | `running` ne veut pas dire prêt : on attend que `/health` réponde, 30 s au plus |

## Sans tous les secrets, depuis un worktree

Sur un poste où le trousseau n'a pas tous les secrets, ou pour tester une branche pas encore poussée :

```sh
origami sandbox check -p shop "$REF" --dev-secrets --only api --json   # ce qui bloquerait, sans rien démarrer
SANDBOX=$(origami sandbox up -p shop "$REF" --dev-secrets --only api \
          --service api="$PWD" --json) || { echo "$SANDBOX" | jq .error; exit 1; }
ID=$(echo "$SANDBOX" | jq -r .id)
trap 'origami sandbox down "$ID"' EXIT
origami sandbox exec "$ID" api -- npx prisma migrate deploy   # base prête
origami sandbox http "$ID" api GET /internal/health --internal
```

En cas d'échec, `sandbox up --json` sort avec un code non nul et écrit `{"ok": false, "error": {kind, message, details, fix}}` : `fix` donne les commandes qui règlent le problème. Voir [Bacs à sable](/ai/sandboxes#construire-depuis-un-dossier-ou-une-branche-locale).

## Un test Playwright minimal

`playwright.config.ts` lit l'URL fournie par le script :

```ts
import { defineConfig } from '@playwright/test'

export default defineConfig({
  testDir: './e2e',
  use: { baseURL: process.env.BASE_URL ?? 'http://localhost:8080' },
})
```

`e2e/health.spec.ts` :

```ts
import { test, expect } from '@playwright/test'

test('l\'API répond', async ({ request }) => {
  const response = await request.get('/health')
  expect(response.ok()).toBeTruthy()
})

test('la page d\'accueil s\'affiche', async ({ page }) => {
  await page.goto('/')
  await expect(page).toHaveTitle(/Shop/)
})
```

Le même script fonctionne avec curl, k6, Cypress ou tout outil qui accepte une URL de base.

## Plusieurs services, plusieurs bacs à sable

Chaque bac à sable a ses propres ports : on peut en lancer plusieurs en parallèle, par exemple pour comparer deux versions.

```sh
A=$(origami sandbox up --project shop main --json)
B=$(origami sandbox up --project shop feature/checkout --json)
trap 'origami sandbox down "$(echo "$A" | jq -r .id)"; origami sandbox down "$(echo "$B" | jq -r .id)"' EXIT

URL_A=$(echo "$A" | jq -r '.services[] | select(.name=="api") | .urls["80/tcp"]')
URL_B=$(echo "$B" | jq -r '.services[] | select(.name=="api") | .urls["80/tcp"]')
BASE_URL="$URL_A" npx playwright test & BASE_URL="$URL_B" npx playwright test & wait
```

Pour récupérer toutes les URL d'un coup :

```bash
echo "$SANDBOX" | jq -r '.services[] | .name as $n | .urls | to_entries[] | "\($n) \(.key) \(.value)"'
# api 80/tcp http://localhost:32768
```

## En cas d'échec

Les journaux des services restent lisibles tant que le bac à sable existe. Récupérez-les avant le `trap` :

```sh
export DOCKER_HOST=unix://$HOME/.origami/run/docker.sock
for c in $(echo "$SANDBOX" | jq -r '.services[].container'); do
  echo "== $c"; docker logs --tail 50 "$c"
done
```

## Intégration continue

Origami fait tourner les conteneurs dans une VM de Virtualization.framework : **le moteur doit tourner sur la machine qui exécute les tests**. Les runners Linux hébergés de GitHub Actions, GitLab ou autres ne peuvent donc pas utiliser Origami, et les runners macOS hébergés n'ont pas Origami installé ni démarré.

Deux usages fonctionnent :

- **CI locale** : un hook Git, une tâche `make e2e` ou un agent IA lance `e2e.sh` sur le Mac du développeur, moteur démarré.
- **Runner macOS auto-hébergé** : un Mac dédié, avec Origami installé, le moteur démarré en permanence (`origami-engine run` sous launchd, par exemple), et les secrets nécessaires dans le trousseau de l'utilisateur du runner.

```yaml
# Exemple pour un runner auto-hébergé, à adapter : le moteur doit déjà tourner sur ce Mac.
jobs:
  e2e:
    runs-on: [self-hosted, macOS]
    steps:
      - uses: actions/checkout@v4
      - run: npm ci
      - run: ./e2e.sh "${{ github.head_ref || github.ref_name }}"
```

::: warning Le catalogue et les branches
`sandbox up` lit la configuration dans le catalogue Origami de la machine, pas dans le dépôt cloné. Sur un runner, importez d'abord la branche avec le [lien Git](/collaboration/git) (`origami git pull`), ou utilisez le catalogue partagé de la machine. Un runner auto-hébergé exécute le code des branches testées sur ce Mac : réservez-le à des dépôts de confiance.
:::

## Bonnes pratiques

- Toujours détruire le bac à sable, y compris en cas d'échec ; `origami sandbox list --json` retrouve les oubliés, `origami sandbox down --all` les supprime.
- Attendre activement une trentaine de secondes avant le premier appel.
- Ajouter un `HEALTHCHECK` aux images : l'[essai d'exécution](/collaboration/checks) des demandes de fusion s'en sert.
- Tester un tag (`v1.0`) ou un commit pour reproduire exactement une version passée.
