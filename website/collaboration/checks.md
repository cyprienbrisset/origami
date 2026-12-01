---
description: Les quatre vérifications d'une demande de fusion et l'essai d'exécution, le « check CI » qui démarre l'environnement fusionné à part.
---

# Vérifications et essais d'exécution

Chaque demande de fusion ouverte porte quatre vérifications, recalculées à chaque lecture. Trois sont calculées instantanément à partir de l'historique ; la quatrième, l'essai d'exécution, démarre réellement l'environnement fusionné dans le moteur.

## Les quatre vérifications

| Identifiant | Titre | Réussie quand | En échec quand |
|---|---|---|---|
| `conflicts` | Aucun conflit | la fusion à trois voies ne laisse aucun conflit | il reste des conflits (`2 conflit(s) à résoudre avant de fusionner.`), ou la cible contient déjà la source (`Changements à fusionner`) |
| `pattern` | Configuration fusionnée valide | noms, dépendances et références cohérents | la configuration fusionnée est invalide (nom dupliqué, dépendance absente ou circulaire…) |
| `runtime` | Essai d'exécution | un essai **réussi** porte sur les têtes actuelles des deux branches | le dernier essai valable a échoué ; `pending` (« À lancer ») s'il n'y en a pas |
| `reviews` | Revue | aucun relecteur n'a de changements demandés non levés | un relecteur a demandé des changements |

Statuts : `passed`, `failed`, `pending`. En ligne de commande, ils s'affichent `✓`, `✗` et `…` :

```text
Vérifications
✓ Aucun conflit — Les deux branches s'emboîtent sans conflit.
✓ Configuration fusionnée valide — Noms, dépendances et références de secrets cohérents.
✓ Essai d'exécution — 3 services stables pendant 10 s.
✓ Revue — Aucune demande de changements en attente.
```

## L'essai d'exécution

```bash
origami request test 1
```

L'essai calcule la configuration **fusionnée** (source + cible), puis :

1. la démarre sous une étiquette de projet unique, qui l'isole complètement : réseau propre, volumes neufs, noms distincts, **aucun port publié** sur le Mac ;
2. attend que tous les services soient en marche et, s'ils ont un `healthcheck`, en bonne santé ;
3. exige qu'ils le restent **10 secondes** d'affilée ;
4. supprime tout (conteneurs, réseau, volumes), que l'essai réussisse ou non.

Le délai maximal est de **240 secondes**, tirage des images compris.

```text
$ origami request test 1
Essai de la demande #1 (feature/cache → main)…
✓ réussi — 3 services stables pendant 10 s.
```

En cas d'échec, la commande se termine avec le code 1 et le détail nomme le service, son code de sortie et les dernières lignes de son journal :

```text
✗ échoué — api s'est arrêté (code 1). Journal : Error: connect ECONNREFUSED db:5432
```

| Détail | Cause |
|---|---|
| `<n> services stables pendant 10 s.` | Réussite |
| `Aucun service à démarrer.` | Réussite : la configuration ne contient aucun conteneur |
| `<service> s'est arrêté (code <n>). Journal : …` | Un conteneur est sorti |
| `<service> est en mauvaise santé (healthcheck en échec).` | Le healthcheck de l'image échoue |
| `Les services ne sont pas devenus stables à temps.` | 240 s écoulées |
| `Secrets à renseigner avant de démarrer : …` | Valeur absente du trousseau |
| `Démarrage impossible : …` | Erreur du moteur (image introuvable, par exemple) |
| `Essai refusé : nouveau(x) montage(s) de l'hôte (…)` | Voir ci-dessous |
| `Essai refusé : secret(s) absent(s) de la branche cible (…)` | Voir ci-dessous |

Le détail conservé est expurgé des valeurs secrètes servies pendant l'essai et tronqué à 600 caractères.

### Ce que l'essai refuse de démarrer

Une demande de fusion peut venir d'une branche que vous n'avez pas écrite, par exemple celle d'un agent IA. L'essai refuse donc toute configuration qui ajoute, par rapport à la **branche cible** :

- un montage d'un dossier du Mac (`bind`) ;
- une référence `secret:<nom>` que la cible n'utilise pas déjà.

Ainsi, une demande ne peut ni lire vos fichiers ni recevoir vos secrets à votre insu. Pour essayer une telle branche, démarrez-la vous-même avec `origami up`.

### Validité de l'essai

Le résultat est rattaché aux deux commits testés (tête de la source et tête de la cible). Un nouveau commit sur l'une ou l'autre branche remet la vérification `runtime` à « À lancer » : l'essai porte toujours sur ce qui sera réellement fusionné.

::: tip Ajoutez un healthcheck
Un conteneur `running` n'est pas forcément prêt. Avec une instruction `HEALTHCHECK` dans l'image, l'essai attend que le service soit `healthy` et échoue s'il devient `unhealthy`.
:::

## Pour un agent

L'outil MCP `request_test` fait exactement la même chose et renvoie `{passed, detail}`. Il refuse de démarrer si la demande a des conflits. Voir [Outils MCP](/ai/tools) et [Garde-fous](/ai/guardrails).
