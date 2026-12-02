---
description: Le dossier personnel du Mac est partagé avec la VM en virtiofs, au même chemin, pour que les montages fonctionnent comme sur Docker Desktop.
---

# Partage de fichiers

Le moteur partage votre **dossier personnel** avec la VM grâce à virtiofs, et le monte **au même chemin** dans l'invité. Un montage `-v ~/projet:/app` ou `./src:/app` fonctionne donc exactement comme avec Docker Desktop ou les autres moteurs : le chemin que voit Docker dans la VM est celui de votre Mac.

```bash
cd ~/code/shop
docker run --rm -v "$PWD":/app -w /app node:22-alpine npm test
```

## Ce qui est partagé

| Élément | Valeur par défaut |
|---|---|
| Dossier partagé | `$HOME` (par exemple `/Users/me`) |
| Étiquette virtiofs | `home` |
| Point de montage dans la VM | le même chemin, transmis au noyau par `origami.home=/Users/me` |
| Accès | lecture et écriture |

Au démarrage, la console de la VM le confirme :

```text
origami[boot]: dossier personnel monté sur /Users/me
```

Un dossier **hors** des dossiers partagés (`/opt`, `/Volumes/…`, `/tmp` côté Mac, avec le partage par défaut) n'est pas visible dans la VM. Docker y créerait un dossier vide au lieu de vos fichiers : Origami refuse donc de démarrer un service qui monte un tel chemin, avec un message qui nomme le service, le chemin et les dossiers partagés. Déplacez le projet dans l'un d'eux, ou ajoutez un partage ([Réglages](/engine/settings#dans-l-app)).

::: tip
Placez vos projets sous votre dossier personnel. C'est aussi la convention de Docker Desktop et des autres moteurs.
:::

## Montages dans une configuration Origami

Dans une [configuration](/concepts/configuration#mounts), un dossier du Mac se déclare dans `spec.mounts` :

```json
"mounts": {
  "/app/src": { "bind": "/Users/me/code/shop/src" },
  "/app/config": { "bind": "/Users/me/code/shop/config", "readOnly": true }
}
```

| Forme | Accès |
|---|---|
| `{"bind": "<chemin>"}` | lecture et écriture |
| `{"bind": "<chemin>", "readOnly": true}` | lecture seule (`:ro` pour Docker) |
| `"bind:<chemin>"` | lecture et écriture, aucun suffixe interprété |

Utilisez des chemins absolus : la configuration est versionnée et peut être démarrée depuis n'importe quel dossier.

Un dossier monté en écriture rend le service **avec état** : il ne sera pas partagé entre branches à la légère (voir [Plis et mutualisation](/concepts/plies)). En lecture seule, il n'empêche pas le partage.

::: warning Montages et sécurité
Un montage du Mac donne au conteneur accès à vos fichiers. C'est pourquoi un agent MCP ne peut pas en ajouter, et qu'un essai d'exécution refuse un montage que la branche cible n'a pas déjà (« Essai refusé : nouveau(x) montage(s) de l'hôte »). Voir [Garde-fous](/ai/guardrails).
:::

## Volumes Docker

Les volumes nommés (`"volume:pgdata"`, `docker volume create`) ne passent pas par le partage : ils vivent sur le disque de données de la VM, `~/.origami/data/disk.img`. Ils sont plus rapides que les montages du Mac pour les bases de données et les dépendances (`node_modules`).

```json
"mounts": {
  "/app": { "bind": "/Users/me/code/shop" },
  "/app/node_modules": "volume:node-modules"
}
```

## Modifier le partage

Le partage est décrit par la liste `shares` de `~/.origami/engine.json` :

```json
"shares": [
  { "path": "/Users/me", "readOnly": false, "tag": "home" }
]
```

| Règle de validation | Message |
|---|---|
| étiquette en minuscules, chiffres et `-`, 36 caractères au plus | `étiquette de partage invalide « … »` |
| étiquettes uniques | `partage « … » en double` |
| la racine du disque ne peut pas être partagée | `la racine du disque ne peut pas être partagée avec la VM` |
| le dossier doit exister | `Introuvable : <chemin>` |

Passer `readOnly` à `true` protège vos fichiers des écritures des conteneurs. Seul le partage étiqueté `home` est monté automatiquement par l'invité, au chemin transmis par `origami.home` ; les changements prennent effet au prochain démarrage du moteur. Voir [Réglages](/engine/settings).
