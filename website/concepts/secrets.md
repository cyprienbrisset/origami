---
description: Les configurations ne contiennent que des noms de secrets ; les valeurs vivent dans le trousseau macOS.
---

# Secrets

Une configuration Origami ne contient jamais de mot de passe ni de jeton. Elle fait référence à un secret par son **nom** (`secret:db-password`), et la valeur est rangée dans le **trousseau macOS**. Elle n'apparaît donc ni dans le catalogue, ni dans un commit, ni dans un diff, ni dans l'audit, ni dans `origami.json`.

## Référencer un secret

Écrivez `secret:<nom>` dans une variable d'environnement ou un argument de commande :

```json
{ "kind": "container", "name": "db",
  "spec": {
    "image": "postgres:17-alpine",
    "env": { "POSTGRES_PASSWORD": "secret:db-password" }
  } }
```

La référence est remplacée **au démarrage**, y compris au milieu d'une chaîne :

```json
"env": { "DATABASE_URL": "postgres://postgres:secret:db-password@db:5432/postgres" },
"command": ["serve", "--admin-token=secret:admin-token"]
```

Le nom s'arrête au premier caractère qui n'est ni une lettre, ni un chiffre, ni `.`, `_` ou `-` : dans l'URL ci-dessus, `@` termine le nom `db-password`.

| Où | `secret:<nom>` remplacé |
|---|---|
| `spec.env` | oui |
| `spec.command` | oui |
| autres champs | non |

## Enregistrer la valeur

```bash
origami secret set db-password
```

```text
Valeur de « db-password » : 
Secret « db-password » enregistré dans le Keychain.
```

La valeur est lue sans écho dans un terminal, ou sur l'entrée standard dans un script :

```bash
printf '%s\n' "$DB_PASSWORD" | origami secret set db-password -p shop
op read op://dev/shop/db | origami secret set db-password    # depuis un gestionnaire
```

Une valeur vide est refusée. Relancer la commande remplace la valeur.

## Où sont rangées les valeurs

Tous les secrets d'un projet tiennent dans **un seul élément** du trousseau macOS :

| Attribut du trousseau | Valeur |
|---|---|
| Type | mot de passe générique |
| Service | `dev.origami.vault` |
| Compte | nom du projet |
| Libellé | `Origami — secrets de <projet>` |
| Contenu | les secrets du projet (nom → valeur), jamais écrits ailleurs |

macOS demande l'autorisation d'accès par élément et par programme. Un seul élément par projet, lu une fois puis gardé en mémoire par le programme, évite une fenêtre par secret et par action. À sa création, l'élément autorise d'emblée l'app Origami et sa commande `origami` intégrée : ni l'une ni l'autre n'a de fenêtre à afficher. Un autre programme (une CLI recompilée, par exemple) le demande une fois ; « Toujours autoriser » s'en souvient.

Les secrets sont propres à un projet, et partagés par toutes ses branches. Les secrets de l'ancien format (un élément par secret, service `dev.origami.secrets.<projet>`) sont encore lus, puis recopiés dans l'élément du projet.

## Renseigner les secrets d'un coup

`origami secret import <fichier .env>` renseigne tous les secrets du projet depuis un fichier `.env` (par exemple celui d'un lanceur local existant) : chaque secret prend la valeur de la variable qui l'utilise dans la configuration, sinon celle de son nom en majuscules. Voir [origami secret import](/reference/run#origami-secret-import).

## Secrets refusés à un programme

Le trousseau n'autorise sans demande que l'app Origami et sa commande intégrée. Une autre version de la commande (compilée à part, par exemple) se voit refuser l'accès : Origami le dit (`Le trousseau refuse l'accès aux secrets de « shop » à ce programme…`) au lieu de présenter des secrets existants comme vides.

## Secrets manquants

Avant de créer le moindre conteneur, `origami up` résout toutes les références. S'il en manque, rien ne démarre et toutes les valeurs absentes sont listées :

```text
Secrets à renseigner avant de démarrer : admin-token, db-password
Renseignez-les avec : origami secret set <nom>
```

Les bacs à sable et les essais d'exécution échouent de la même façon.

## Documenter avec `secretReference`

Le type de ressource `secretReference` décrit un secret dans la configuration (par exemple pour le rendre visible dans un diff) :

```json
{ "kind": "secretReference", "name": "db-password",
  "spec": { "ref": "keychain://origami/shop/db-password" } }
```

`spec.ref` est obligatoire, et les clés `value`, `data` et `stringData` y sont interdites. Ce type est versionné mais ne conditionne pas l'injection : c'est `secret:<nom>` qui la déclenche.

## Protections

- **Journaux expurgés.** Les journaux renvoyés au serveur MCP et le détail conservé d'un essai d'exécution remplacent chaque valeur secrète connue par `•••`. Si le trousseau ne peut pas être lu pour expurger, les journaux ne sont pas renvoyés.
- **Agents.** Un agent MCP ne peut pas ajouter de référence de secret, ni modifier un service qui en reçoit un. Voir [Garde-fous](/ai/guardrails).
- **Demandes de fusion.** Un essai d'exécution refuse une configuration qui utilise un secret absent de la branche cible : une demande venue d'ailleurs ne peut pas lire vos secrets à votre insu.

::: tip
Le passage de secrets par fichiers montés en `tmpfs` (`/run/secrets`) et les politiques par branche (`inherit`, `isolated`, `regenerate`) sont prévus. Aujourd'hui, l'injection se fait par variables d'environnement et arguments.
:::
