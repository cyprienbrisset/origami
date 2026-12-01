---
description: Les limites qu'Origami impose à un agent IA passant par MCP, et pourquoi elles existent.
---

# Garde-fous

Un agent IA peut être trompé, par exemple par une injection de prompt cachée dans un fichier ou une page web. Origami part donc du principe qu'un agent ne doit pouvoir ni décider seul d'un changement important, ni faire sortir vos fichiers ou vos secrets. Ces règles sont appliquées par le serveur `origami mcp` lui-même : elles ne dépendent pas de la bonne volonté du modèle.

## En résumé

| Règle | Ce que l'agent ne peut pas faire | Message |
|---|---|---|
| Branches protégées | Fusionner dans une branche protégée | `Confirmation requise : merge sur la branche protégée « main »` |
| Revues | Fusionner malgré des changements demandés | `Confirmation requise : des changements ont été demandés par …` |
| Montages du Mac | Ajouter un montage d'un dossier du Mac | `Refusé : un agent ne peut pas ajouter de montage du Mac (…)` |
| Secrets | Ajouter une référence `secret:<nom>` | `Refusé : un agent ne peut pas ajouter de référence de secret (…)` |
| Services sensibles | Créer ou modifier un service qui reçoit un secret ou monte un dossier du Mac | `Refusé : un agent ne peut pas créer ni modifier un service qui reçoit un secret ou monte un dossier du Mac (…)` |
| Données | Restaurer un instantané sur une branche protégée, ou l'instantané d'un autre projet ; supprimer un instantané | `Refusé : la branche « main » est protégée ; …`, `Refusé : l'instantané … appartient au projet …` ; pas d'outil de suppression |
| Journaux | Lire une valeur secrète dans un journal | valeurs remplacées par `•••` |
| Traçabilité | Agir anonymement | tout est signé `agent:<nom>` |

## Branches protégées

Le serveur MCP appelle toujours la fusion sans confirmation. Sur une branche [protégée](/collaboration/protected-branches), `request_merge` échoue donc, et c'est voulu : l'agent ouvre la demande, lance l'essai, commente, puis s'arrête. Un humain fusionne avec `origami request merge <n> --yes` ou depuis l'app.

`commit_config` sur une branche protégée échoue de la même façon : une branche protégée ne reçoit jamais de commit direct.

`snapshot_restore` va plus loin : sur une branche protégée, il est refusé **toujours**, sans demande de confirmation et quel que soit un éventuel argument `confirmed` (`Refusé : la branche « main » est protégée ; un agent ne peut pas y restaurer de données.`). Écraser les données d'une branche protégée reste une décision humaine (`origami restore <réf> --with-data` ou l'app).

## Montages du Mac, secrets et services sensibles

Sans ces règles, un agent (ou une injection de prompt) pourrait commiter un montage de `/Users`, ou une variable `secret:db-password`, démarrer un bac à sable, puis lire le résultat dans les journaux.

Le serveur compare chaque configuration que l'agent veut commiter (`commit_config`) ou obtenir par fusion (`request_merge`, résolutions comprises) à la version déjà admise par un humain : la tête de la branche pour un commit, la **cible** pour une fusion. Il refuse :

1. tout montage d'un dossier du Mac (`bind`) absent de la version admise ;
2. toute référence `secret:<nom>` absente de la version admise ;
3. toute création ou modification d'un **service sensible** : un service qui reçoit un secret, monte un dossier du Mac, ou monte un volume utilisé par un tel service. Pour être accepté, un service sensible doit être strictement identique (même identité, même `spec`, mêmes dépendances) à un service de la version admise.

La troisième règle ferme les détours : recopier `secret:x` dans une commande, changer l'image d'un service qui reçoit un secret, ou rattacher un volume de base de données à un nouveau service suffirait sinon à faire fuir des données.

Les autres services se modifient librement. Exemple accepté : changer l'image de `api` qui ne reçoit aucun secret. Exemple refusé :

```json
{"name":"commit_config","arguments":{"project":"shop","branch":"feature/x","message":"debug",
 "config":{"facets":[{"kind":"container","name":"x","spec":{"image":"alpine","mounts":{"/h":{"bind":"/Users"}}}}]}}}
```

```json
{"content":[{"type":"text","text":"Refusé : un agent ne peut pas ajouter de montage du Mac (/Users). Demandez à l'utilisateur de l'ajouter lui-même."}],"isError":true}
```

Si un test a réellement besoin d'un montage ou d'un secret, l'agent doit le demander à l'utilisateur, qui fait le changement lui-même en ligne de commande ou dans l'app.

## Essai d'exécution

Indépendamment de l'auteur, l'[essai d'exécution](/collaboration/checks) d'une demande refuse de démarrer une configuration qui ajoute un montage du Mac ou un secret que la branche cible n'utilise pas déjà. Le détail conservé est expurgé des valeurs secrètes.

## Journaux expurgés

L'outil `logs` remplace par `•••` toute valeur de secret référencée par **n'importe quel** commit de n'importe quel projet : un conteneur peut tourner sur une version ancienne. Si une valeur ne peut pas être lue (trousseau verrouillé), l'outil refuse de répondre plutôt que de renvoyer un journal qu'il n'a pas pu expurger :

```text
Journaux non affichés : impossible de lire les secrets de shop pour les masquer (…)
```

## Bacs à sable

Un bac à sable ne publie rien sur les ports canoniques et n'utilise que des volumes neufs : les tests d'un agent ne lisent ni ne modifient les données de la branche active de l'utilisateur.

## Instantanés de données

Un agent peut figer les données d'une branche en marche (`snapshot_create`) et les y remettre (`snapshot_restore`), typiquement pour repartir d'une base connue entre deux tests e2e. Quatre limites :

1. **Jamais sur une branche protégée**, même avec `confirmed` (voir plus haut) ;
2. **seulement les instantanés du projet visé** : un identifiant d'instantané d'un autre projet est refusé (`Refusé : l'instantané 3f9a1c2e appartient au projet blog, pas à shop.`) ;
3. **seulement un instantané pris sur la branche elle-même** : celui d'une autre branche est refusé (`Refusé : l'instantané 3f9a1c2e n'a pas été pris sur « e2e »…`), sinon un agent pourrait faire passer les données d'une branche protégée dans une branche dont il règle la configuration ;
4. **jamais un volume partagé** avec d'autres branches : il est laissé de côté et signalé dans `skipped`.

Chaque prise et chaque restauration est inscrite à l'audit (`imprint`, `imprint.restore`) au nom de l'agent. Il n'existe **pas** d'outil `snapshot_delete` : supprimer un instantané détruit des données sans retour, c'est à l'humain de le faire (`origami snapshot delete` ou l'app).

## Traçabilité

Toutes les actions passées par MCP sont signées `agent:<nom>` (`ORIGAMI_ACTOR`, sinon `agent:mcp`) dans les commits, les demandes, les commentaires et l'[audit](/collaboration/audit). L'historique étant en ajout seul, tout ce qu'a fait un agent reste visible et se défait par `revert` ou `restore`.

::: danger Ce que les garde-fous ne couvrent pas
Ces règles s'appliquent au serveur MCP. Un agent qui dispose aussi d'un terminal peut lancer directement la CLI `origami` ou `docker` avec vos droits : la CLI suppose un humain. Limitez les commandes shell autorisées à votre agent si vous voulez que seules les règles MCP s'appliquent.
:::

Voir aussi [Sécurité](/help/security).
