---
description: Les données de chaque branche - volumes copie-à-l'écriture (btrfs), instantanés liés aux commits, restauration et nouvelle branche sur des données figées, volumes épinglés, diff de schéma Postgres dans les demandes de fusion.
---

# Données par branche

Une branche d'environnement n'a d'intérêt que si ses **données** suivent : une migration essayée sur `feature/billing` ne doit pas toucher la base de `main`, et repartir d'un jeu de données de recette ne doit pas demander de recharger une sauvegarde. Origami traite les volumes comme les branches de code, à la manière de Guepard ou de Neon : brancher une base, c'est en faire un instantané copie-à-l'écriture.

| Besoin | Commande |
|---|---|
| Nouvelle branche avec les données de `main` | `origami up main feature/x` |
| Figer les données d'une branche à son commit | `origami snapshot main -m …` |
| Remettre configuration et données d'un commit | `origami restore <réf> --with-data` |
| Nouvelle branche sur des données figées | `origami checkout -b <branche> <réf> --with-data` |
| Essayer une demande de fusion sur les données de la cible | `origami request test <n> --with-data` |
| Bac à sable sur les données d'une branche | `origami sandbox up <réf> --with-data <branche>` |
| Comparer les schémas Postgres de deux branches | vérification **Schéma des bases** d'une demande |

Brancher, figer ou restaurer des volumes prend moins d'une seconde, quelle que soit la taille des données.

## Volumes copie-à-l'écriture

Avec un moteur à jour, chaque volume d'Origami est un **sous-volume btrfs** du disque des volumes de la VM (`~/.origami/data/volumes.img`, voir [Réglages](/engine/settings#disque-de-donnees)). Quand une branche démarre et qu'un service avec état doit être dupliqué ([règles des plis](/concepts/plies#regles-de-partage)), son volume part d'un **instantané** de celui de la branche qui tournait déjà :

```text
  données branchées par instantané : origami-shop-main-pgdata → origami-shop-feature-cache-pgdata
```

L'opération ne dépend pas de la taille de la base, et le disque ne paie ensuite que les blocs que chaque branche modifie. Si une base Postgres de la branche source tourne, Origami y lance d'abord un `CHECKPOINT` ; pour les autres bases, l'instantané est cohérent comme après un arrêt brutal (la base rejoue son journal).

Sans disque des volumes (moteur ancien) ou pour un volume créé avant, les données sont copiées par un conteneur éphémère, comme décrit dans [Plis et mutualisation](/concepts/plies#volumes-dupliques).

## Instantanés liés aux commits

`origami snapshot` fige les volumes d'une branche en marche (instantanés btrfs en lecture seule) et les rattache à son **commit courant**. Un tag ou un commit désigne alors une configuration **et** des données :

```bash
origami snapshot main -m "jeu de données de recette"
origami tag recette-1                              # sur le même commit
origami snapshot list                              # ce que chaque instantané occupe en propre

origami restore recette-1 --with-data              # sur la branche active : configuration et données
origami checkout -b essai recette-1 --with-data    # nouvelle branche sur ces données
```

Dans l'app, le bouton **Figer les données** du bandeau d'une branche en marche fait la même prise ; l'onglet **Données** d'un commit liste ses instantanés et permet de les restaurer, d'en partir pour une nouvelle branche ou de les supprimer ([visite de l'app](/guide/app-tour#instantanes-de-donnees)).

La taille affichée par `snapshot list` est ce que l'instantané occupe **en propre** : les blocs qui ne sont plus partagés avec la branche. Avec `restore --with-data`, un volume partagé avec une autre branche n'est jamais touché, et c'est signalé. Détail des options : [restore et snapshot](/reference/history#origami-snapshot), [checkout](/reference/project#origami-checkout).

Un agent IA dispose de [`snapshot_create`, `snapshot_list` et `snapshot_restore`](/ai/tools#instantanes-de-donnees), par exemple pour remettre une base à zéro entre deux tests e2e. La restauration est toujours refusée sur une branche protégée, et aucun outil MCP ne supprime d'instantané : c'est réservé à l'humain ([garde-fous](/ai/guardrails#instantanes-de-donnees)).

## Volumes épinglés {#volumes-epingles}

D'ordinaire, deux branches dont un volume a la même configuration peuvent le partager (s'il n'a aucun consommateur divergent). Mais quand les données d'une branche viennent d'un instantané (`restore --with-data`, `checkout -b … --with-data`), elles ont divergé de celles des autres branches, même si la configuration est identique. Ces volumes sont donc **épinglés** à leur branche :

- le volume Docker porte l'étiquette `dev.origami.pinned` ;
- le planificateur des plis ne le mutualise jamais avec une autre branche, même à configuration identique (règle « données épinglées » de [Plis et mutualisation](/concepts/plies#regles-de-partage)) ;
- ses services consommateurs restent donc propres à la branche, eux aussi.

Sans cette règle, démarrer `main` à côté d'une branche restaurée sur `recette-1` pourrait faire servir les deux par la même base, et l'une verrait les données de l'autre.

## Essais et bacs à sable sur les vraies données

`origami request test <n> --with-data` et `origami sandbox up --with-data <branche>` partent d'un instantané des volumes d'une branche en marche, sans toucher à ses données. Cette copie n'est accordée que si la configuration essayée est **identique** à celle de la branche : sinon, un service ou un réseau nouveau pourrait lire les données réelles, et l'essai se fait sur des volumes neufs (le résultat le précise). Voir [request test](/reference/request#origami-request-test) et [sandbox](/reference/sandbox).

## Diff de schéma dans les demandes de fusion

Quand la configuration cible a une base Postgres et que les deux branches d'une demande tournent, la vérification informative **Schéma des bases** compare leurs schémas (`pg_dump --schema-only` dans chaque base, normalisé) et liste les instructions ajoutées et retirées :

```text
ℹ Schéma des bases — db : +1 / −0 instruction(s)

Schéma des bases (cible → source)
  db
  + CREATE TABLE public.sessions ( id integer, token text );
```

- Elle ne bloque jamais la fusion : les données ne sont ni lues ni fusionnées.
- Seules les bases Postgres de la configuration **cible**, identiques dans la source, sont comparées ; l'image est revérifiée avant d'exécuter `pg_dump`, la sortie et la durée sont bornées.
- Si une des branches est arrêtée, le service est « non comparé ».

Un agent IA lit le même diff avec l'outil MCP [`request_schema`](/ai/tools#request-schema). Voir [Demandes de fusion](/collaboration/requests).

## Espace disque

Supprimer un volume avec `docker volume rm` laisse son sous-volume btrfs dans la VM. `origami prune` (avec `--dry-run` pour voir d'abord) libère ces données orphelines, sans jamais toucher aux instantanés. Voir [origami prune](/reference/history#origami-prune).

## Pour aller plus loin

- [Pliage profond](/concepts/deep-folding) : la même idée côté mémoire et CPU.
- [Plis et mutualisation](/concepts/plies)
- L'étude est au [§23.2 du PRD](https://github.com/cyprienbrisset/origami/blob/main/docs/PRD.md#232-données-par-branche-à-la-guepard).
