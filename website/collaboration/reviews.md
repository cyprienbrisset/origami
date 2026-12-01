---
description: Approuver une demande de fusion ou demander des changements, et comment une revue bloque la fusion.
---

# Revues

Un relecteur donne son avis sur une demande de fusion ouverte : il l'approuve, ou il demande des changements. Des changements demandés bloquent la fusion tant qu'ils ne sont pas levés.

## Approuver

```bash
origami request approve 1 -m "OK pour moi"
```

```text
Demande #1 approuvée.
```

Le message est facultatif.

## Demander des changements

```bash
origami request request-changes 1 -m "Fixer redis:7.4 plutôt que redis:7."
```

```text
Changements demandés sur la demande #1.
```

Le message est obligatoire : il dit quoi changer.

## Quand une revue bloque

Origami retient le **dernier avis de chaque relecteur**. Une demande est bloquée si au moins un relecteur a, comme dernier avis, demandé des changements. Pour lever le blocage, ce même relecteur approuve la demande après correction.

| Avis successifs de Camille | Avis de Lou | Vérification « Revue » |
|---|---|---|
| changements demandés | — | `✗ Changements demandés par Camille.` |
| changements demandés, puis approuvé | — | `✓ Aucune demande de changements en attente.` |
| approuvé | changements demandés | `✗ Changements demandés par Lou.` |

Tant que le blocage dure, `origami request merge` échoue :

```text
Error: Confirmation requise : des changements ont été demandés par Camille
```

Un humain peut passer outre avec `--yes`. Le serveur MCP ne confirme jamais : un agent ne fusionne pas une demande sur laquelle des changements ont été demandés.

## Commentaires et discussion

Les revues s'affichent avec les commentaires dans la section « Discussion » de `origami request show`, par ordre chronologique :

```text
Discussion
  Cyprien sur container/redis :
      Fixer la version de Redis.
  Cyprien a approuvé :
      OK pour moi
```

Un commentaire peut viser une ressource (`--facet container/redis`). Les textes stockés sont nettoyés à l'affichage (caractères de contrôle retirés, lignes indentées) : un commentaire ne peut pas imiter une ligne de sortie d'Origami.

## Identité des relecteurs

L'auteur d'une revue est l'utilisateur macOS qui lance la commande. Un agent passant par MCP signe `agent:<nom>` : il n'est jamais confondu avec un relecteur humain. Voir [Serveur MCP](/ai/mcp).

::: info Mode équipe
Les rôles (administrateur, développeur, relecteur…) et les approbations obligatoires par un rôle habilité sont prévus pour un mode équipe ; aujourd'hui, Origami fonctionne pour un seul utilisateur du Mac.
:::

Chaque revue est inscrite dans l'[audit](/collaboration/audit) (`request.review`, avec le verdict `approved` ou `changesRequested`).
