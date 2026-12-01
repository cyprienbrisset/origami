---
description: Référence de la commande origami request - ouvrir, afficher, tester, commenter, relire, fusionner, fermer une demande de fusion.
---

# request

`origami request` gère les demandes de fusion, l'équivalent des pull requests pour les environnements. Seul `request test` a besoin du moteur. Les options communes `--portfolio` et `-p, --project` sont décrites dans [CLI origami](/reference/cli).

```text
USAGE: origami request <subcommand>
```

| Sous-commande | Rôle |
|---|---|
| `list` (défaut) | Lister les demandes |
| `open` | Ouvrir une demande |
| `show` | Changements, vérifications, discussion |
| `test` | Essai d'exécution de l'environnement fusionné |
| `comment` | Commenter |
| `approve` | Approuver |
| `request-changes` | Demander des changements |
| `merge` | Fusionner |
| `close` | Fermer sans fusionner |
| `reopen` | Rouvrir |

Une demande est désignée par son numéro (`1`, `2`…), propre au projet.

## origami request list

Liste les demandes ouvertes, ou toutes.

```text
USAGE: origami request list [--portfolio <portfolio>] [--project <project>] [--all]
```

| Option | Rôle |
|---|---|
| `--all` | Inclure les demandes fusionnées et fermées |

```text
#1  Cache Redis  feature/cache → main  ouverte
```

Sans demande : `Aucune demande ouverte.`

## origami request open

Ouvre une demande de fusion d'une branche source vers une branche cible.

```text
USAGE: origami request open [--portfolio <portfolio>] [--project <project>] <source> [--into <into>] [--title <title>] [--message <message>]
```

| Argument ou option | Rôle | Défaut |
|---|---|---|
| `<source>` | Branche à fusionner | obligatoire |
| `--into <into>` | Branche cible | la branche active |
| `-t, --title <title>` | Titre | `Fusionner <source> dans <cible>` |
| `-m, --message <message>` | Description | vide |

```bash
origami request open feature/cache --into main --title "Cache Redis"
```

```text
Demande #1 ouverte : Cache Redis
```

Une seule demande ouverte peut exister par couple source et cible (`Existe déjà : demande #1 de feature/cache vers main`). Source et cible doivent être différentes.

## origami request show

Affiche une demande : auteur, description, changements sur la cible, conflits, vérifications et discussion.

```text
USAGE: origami request show [--portfolio <portfolio>] [--project <project>] <number>
```

```bash
origami request show 1
```

```text
#1 Cache Redis  ouverte
Camille veut fusionner feature/cache dans main

Changements
~ container/api
    spec.env.CACHE_URL: ∅ → "redis://redis:6379"
+ container/redis

Vérifications
✓ Aucun conflit — Les deux branches s'emboîtent sans conflit.
✓ Configuration fusionnée valide — Noms, dépendances et références de secrets cohérents.
… Essai d'exécution — À lancer : démarre l'environnement fusionné à part pour vérifier qu'il fonctionne.
✓ Revue — Aucune demande de changements en attente.

Discussion
  Camille sur container/redis :
      Fixer la version de Redis.
  Dominique a approuvé :
      OK pour moi
```

Les vérifications (`✓` réussie, `✗` échouée, `…` en attente, `ℹ` information) sont recalculées à chaque lecture.

Quand la configuration a une base Postgres et que les deux branches tournent, la vérification informative **Schéma des bases** compare leurs schémas (`pg_dump --schema-only` dans chaque base, normalisé) et liste les instructions ajoutées et retirées. Elle ne bloque jamais la fusion ; les données ne sont ni lues ni fusionnées. Si une des branches est arrêtée, le service est « non comparé ». Seules les bases déclarées par la cible sont comparées, et seulement si la demande ne les modifie pas (image, nom, spécification et dépendances identiques) ; le texte affiché est nettoyé des valeurs secrètes du projet. L'app montre la même vérification dans la page de la demande, avec le bouton « Comparer les schémas » et le détail dépliable de chaque service (même code que la CLI).

```text
ℹ Schéma des bases — db : +1 / −0 instruction(s)

Schéma des bases (cible → source)
  db
  + CREATE TABLE public.sessions ( id integer, token text );
```

Voir [Vérifications et essais d'exécution](/collaboration/checks).

## origami request test

Essai d'exécution : démarre l'environnement fusionné à part, vérifie qu'il est stable, puis le supprime.

```text
USAGE: origami request test [--portfolio <portfolio>] [--project <project>] <number> [--with-data]
```

Avec `--with-data`, l'essai part d'un instantané des données de la branche cible en marche (copie à l'écriture, sans toucher à ses données). Cette copie n'est accordée que si la configuration essayée est identique à celle de la cible : sinon, un service ou un réseau nouveau pourrait lire les données réelles, et l'essai se fait sur des volumes neufs (le résultat le précise).

```bash
origami request test 1
```

```text
Essai de la demande #1 (feature/cache → main)…
✓ réussi — 3 services stables pendant 10 s.
```

L'essai réussit quand tous les services tournent, sans healthcheck en échec, pendant 10 secondes (délai maximal 240 s, tirage des images compris). Aucun port n'est publié. Le résultat est rattaché aux têtes des deux branches : un nouveau commit sur l'une d'elles remet la vérification à lancer. La commande sort avec le code `1` si l'essai échoue ou si la demande a des conflits.

L'essai est refusé si la configuration fusionnée ajoute un montage du Mac ou un secret que la cible n'utilise pas déjà :

```text
✗ échoué — Essai refusé : nouveau(x) montage(s) de l'hôte (/Users/camille/data). Démarrez la branche vous-même pour l'essayer.
```

## origami request comment

Ajoute un commentaire, éventuellement rattaché à une ressource.

```text
USAGE: origami request comment [--portfolio <portfolio>] [--project <project>] <number> --message <message> [--facet <facet>]
```

| Argument ou option | Rôle |
|---|---|
| `<number>` | Numéro de la demande |
| `-m, --message <message>` | Texte du commentaire (obligatoire, non vide) |
| `--facet <facet>` | Ressource visée, sous la forme `type/nom` (`container/redis`) |

```bash
origami request comment 1 --message "Fixer la version de Redis." --facet container/redis
```

```text
Commentaire ajouté à la demande #1.
```

## origami request approve

Approuve une demande ouverte.

```text
USAGE: origami request approve [--portfolio <portfolio>] [--project <project>] <number> [--message <message>]
```

| Argument ou option | Rôle |
|---|---|
| `<number>` | Numéro de la demande |
| `-m, --message <message>` | Commentaire facultatif |

```bash
origami request approve 1 -m "OK pour moi"
```

```text
Demande #1 approuvée.
```

Une approbation lève les changements que le même relecteur avait demandés.

## origami request request-changes

Demande des changements avant fusion. Tant que le dernier avis d'un relecteur est une demande de changements, la vérification « Revue » échoue et la fusion exige une confirmation.

```text
USAGE: origami request request-changes [--portfolio <portfolio>] [--project <project>] <number> --message <message>
```

| Argument ou option | Rôle |
|---|---|
| `<number>` | Numéro de la demande |
| `-m, --message <message>` | Explication (obligatoire) |

```text
Changements demandés sur la demande #1.
```

## origami request merge

Fusionne la demande : crée le commit de fusion sur la cible et marque la demande fusionnée.

```text
USAGE: origami request merge [--portfolio <portfolio>] [--project <project>] <number> [--resolve <resolve> ...] [--yes]
```

| Argument ou option | Rôle |
|---|---|
| `<number>` | Numéro de la demande |
| `--resolve <id>=<choix>` | Résolution d'un conflit : `source`, `target`, `delete` ou valeur JSON (voir [merge](/reference/history)) |
| `-y, --yes` | Confirmer (branche protégée, changements demandés) |

```bash
origami request merge 1
```

```text
Error: Confirmation requise : merge sur la branche protégée « main »
```

```bash
origami request merge 1 --yes
```

```text
Demande #1 fusionnée : 1ea46198 Merge de feature/cache dans main
```

Contrairement à `origami merge`, `request merge` ne propose pas de saisie interactive : la confirmation passe uniquement par `--yes`. Des changements demandés bloquent aussi la fusion sans `--yes` (`Confirmation requise : des changements ont été demandés par …`). En cas de conflit non résolu, les conflits sont affichés et la commande sort avec le code `1`.

## origami request close

Ferme une demande ouverte sans la fusionner.

```text
USAGE: origami request close [--portfolio <portfolio>] [--project <project>] <number>
```

```text
Demande #1 fermée.
```

## origami request reopen

Rouvre une demande fermée.

```text
USAGE: origami request reopen [--portfolio <portfolio>] [--project <project>] <number>
```

```text
Demande #1 rouverte.
```

Une demande fusionnée ne peut être ni fermée ni rouverte. Voir [Demandes de fusion](/collaboration/requests) et [Revues](/collaboration/reviews).
