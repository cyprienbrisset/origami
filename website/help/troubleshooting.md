---
description: Résoudre les problèmes courants - moteur qui ne démarre pas, port occupé, secrets manquants, confirmation requise, conflits, lien Git.
---

# Dépannage

Les messages d'Origami disent en général quoi faire. Cette page les reprend, classés par symptôme, avec la cause et la correction.

## Le moteur

### Le moteur Origami n'est pas démarré

```text
Error: Le moteur Origami n'est pas démarré (origami-engine run).
```

Les commandes qui démarrent des conteneurs (`up`, `down`, `plies`, `sandbox`, `request test`) et les outils MCP correspondants ont besoin du socket `~/.origami/run/docker.sock`. Ouvrez l'app Origami, ou lancez le moteur au premier plan :

```bash
origami-engine run
```

Les commandes de versionnement (`commit`, `diff`, `merge`, `request open`…) fonctionnent sans moteur.

### Le moteur ne démarre pas

Commencez par vérifier la configuration :

```bash
origami-engine config
```

La dernière ligne dit `Configuration valide.` ou explique le problème :

| Message | Cause | Correction |
|---|---|---|
| `Configuration incomplète : Introuvable : /Users/vous/.origami/guest/vmlinuz` | Le système invité n'a pas été construit | `./scripts/build-guest.sh` |
| `… nombre de processeurs 32 hors limites (1 à …)` | `cpus` trop élevé | Corrigez `cpus` dans `~/.origami/engine.json` |
| `… mémoire 300 Mio hors limites (512 Mio à …)` | `memoryMiB` trop faible ou trop élevé | Au moins 512, multiple de 4 |
| `… disque de données 1 Gio hors limites (4 à 2048)` | `dataDiskGiB` hors bornes | Entre 4 et 2048 |
| `… la racine du disque ne peut pas être partagée avec la VM` | Un partage vise `/` | Retirez-le de `shares` |

Si la configuration est valide, regardez la console de la VM :

```bash
origami-engine console -l 100
```

Une erreur de signature ou d'entitlement (`com.apple.security.virtualization`) signifie que le binaire n'a pas été signé : relancez `./scripts/build-engine.sh`, ou utilisez celui embarqué dans `build/Origami.app`.

::: tip Premier démarrage
Le premier démarrage formate les disques de la VM, sans rien télécharger ni installer : le système invité est complet, l'API Docker répond en quelques secondes, même hors ligne. Si `~/.origami/guest/rootfs.img` manque, construisez le système invité (`./scripts/build-guest.sh`) ou relancez le moteur de l'app, qui l'installe.
:::

### Deux moteurs en même temps

Ne lancez qu'un moteur à la fois : deux moteurs se disputeraient le disque de données et le socket. Le PID du moteur en marche est dans `~/.origami/run/engine.pid` ; l'app s'en sert pour retrouver un moteur lancé depuis le terminal et l'arrêter (signal `SIGTERM`, arrêt propre). Dans un terminal, `Ctrl-C` fait de même. Voir [Arrêt et cycle de vie](/engine/lifecycle).

Pour essayer un autre système invité à côté du moteur de tous les jours, lancez un second moteur dans son propre dossier, avec ses propres disques et son propre socket : voir `ORIGAMI_ENGINE_ROOT` dans [Variables d'environnement](/reference/environment#moteur).

## Docker

### docker ne voit pas les conteneurs d'Origami

Le CLI `docker` parle au moteur de son contexte actif. Pointez-le vers Origami :

```bash
docker context create origami --docker host=unix://$HOME/.origami/run/docker.sock
docker context use origami
```

ou, pour un seul terminal :

```bash
export DOCKER_HOST=unix://$HOME/.origami/run/docker.sock
```

Voir [Docker et Compose](/engine/docker).

### Un montage -v ~/projet:/app est vide

Seul le dossier personnel est partagé avec la VM. Un chemin hors de `~` (par exemple `/Volumes/Données/projet`) n'existe pas dans la VM. Déplacez le projet dans votre dossier personnel. Voir [Partage de fichiers](/engine/file-sharing).

## Ports

### Le port est déjà utilisé sur le Mac

Dans la sortie du moteur :

```text
port 8080 déjà utilisé sur le Mac : non relayé
```

Un programme du Mac écoute déjà sur `127.0.0.1:8080` ou `[::1]:8080`. Origami ne le relaie pas pour ne pas détourner son trafic. Trouvez le programme, puis arrêtez-le ou changez le port publié :

```bash
lsof -nP -iTCP:8080 -sTCP:LISTEN
```

Le moteur réessaie toutes les deux secondes : dès que le port se libère, il est relayé.

### Le service ne répond pas sur localhost

| Cause | Vérification |
|---|---|
| La branche n'est pas la branche active | Seule la branche active publie les ports canoniques. `origami checkout <branche>` puis `origami up`. |
| Le port est publié sur l'adresse de boucle locale de la VM (`-p 127.0.0.1:8080:80`) | Seuls les ports publiés sur toutes les interfaces de la VM sont relayés. Utilisez `-p 8080:80`. |
| Le port est en UDP | Seul TCP est relayé. |
| Le service démarre encore | `running` ne veut pas dire « prêt » : attendez, ou ajoutez un `healthcheck` à l'image. |

## Démarrer des branches

### Secrets à renseigner avant de démarrer

```text
Secrets à renseigner avant de démarrer : db-password
Renseignez-les avec : origami secret set <nom>
```

La configuration référence `secret:db-password` mais le trousseau n'a pas de valeur pour ce projet. Enregistrez-la :

```bash
origami secret set db-password -p shop
```

Les secrets sont rangés par projet : une valeur enregistrée pour `shop` ne sert pas à un autre projet. Voir [Secrets](/concepts/secrets).

### Lecture du secret dans le Keychain impossible

Le trousseau est verrouillé ou l'accès a été refusé. Déverrouillez la session, puis relancez. Le serveur MCP refuse alors aussi de renvoyer des journaux (`Journaux non affichés : impossible de lire les secrets de shop pour les masquer`), car il ne pourrait pas les expurger.

## Versionnement

### Aucun projet, ou plusieurs projets

```text
Error: Aucun projet. Créer un projet avec `origami project create <nom>`.
Error: Plusieurs projets : préciser --project (shop, billing).
```

Passez `-p <projet>`, ou exportez `ORIGAMI_PROJECT=shop`.

### Introuvable : référence HEAD

`HEAD` n'existe pas dans Origami. Une référence est un nom de branche, un tag, ou un identifiant de commit (8 premiers caractères acceptés). `origami log` affiche les identifiants.

### Aucune modification à commiter

La configuration du fichier est identique à la tête de la branche. Rien n'est créé.

### Nom invalide

Les noms sont en minuscules : segments `[a-z0-9][a-z0-9._-]*`, séparés par `/` pour les branches (`feature/auth`). Projets, tags et ressources n'ont qu'un segment. Voir [Projets et références](/concepts/projects).

### Manifest invalide

La configuration est refusée avant tout commit. Les causes les plus fréquentes :

| Message | Correction |
|---|---|
| `dépendance inconnue « cache »` | `dependsOn` cite un nom absent de la configuration |
| `dépendance ambiguë « api », utiliser type/nom` | Deux ressources portent ce nom : écrivez `container/api` |
| `nom dupliqué container/api` | Deux ressources de même type et de même nom |
| `dépendance circulaire : container/a → container/b → container/a` | Cassez le cycle |
| `secretReference/db ne doit pas contenir de valeur secrète (« value »)` | Ne mettez que `ref`, jamais la valeur |

Voir [Format de configuration](/concepts/configuration).

## Fusion

### La branche est protégée

```text
Error: La branche « main » est protégée
```

On ne commite pas directement sur une branche protégée. Créez une branche, commitez-y, puis fusionnez (de préférence par une demande de fusion). Voir [Branches protégées](/collaboration/protected-branches).

### Confirmation requise

```text
Error: Confirmation requise : merge sur la branche protégée « main »
```

La cible est protégée, ou un relecteur a demandé des changements. Dans un terminal interactif, la CLI demande de saisir le nom de la branche ; dans un script, ajoutez `--yes` si la décision est la vôtre. Un agent MCP reçoit toujours ce refus : c'est voulu, la décision revient à un humain.

### Conflits à résoudre

```text
1 conflit(s) à résoudre :
  container/api:spec.image  [valueConflict]
    base   : "ghcr.io/acme/api:1.5"
    source : "ghcr.io/acme/api:2.0"
    cible  : "ghcr.io/acme/api:1.6"
Résoudre avec --resolve <id>=source|target|<valeur JSON>
```

Relancez avec une résolution par conflit :

```bash
origami merge feature/logs --resolve container/api:spec.image=source
origami merge feature/logs --resolve 'container/api:spec.image="ghcr.io/acme/api:2.0"'
```

Pour un conflit `deleteModify` ou `duplicateName`, seules `source` et `target` sont acceptées. Voir [Fusion et conflits](/collaboration/merge).

### Déjà à jour

La cible contient déjà tous les changements de la source, ou `restore` vise une configuration identique à la tête. Il n'y a rien à faire.

## Essais d'exécution et bacs à sable

| Message | Cause | Correction |
|---|---|---|
| `Essai refusé : nouveau(x) montage(s) de l'hôte (…)` | La source ajoute un montage du Mac | Retirez-le, ou démarrez la branche vous-même (`origami up`) |
| `Essai refusé : secret(s) absent(s) de la branche cible (…)` | La source introduit un secret | Ajoutez d'abord le secret sur la cible, par un humain |
| `api s'est arrêté (code 1). Journal : …` | Un service a quitté au démarrage | Lisez le journal, corrigez l'image ou la configuration |
| `api est en mauvaise santé (healthcheck en échec).` | Le healthcheck de l'image échoue | Vérifiez le service et le healthcheck |
| `Les services ne sont pas devenus stables à temps.` | 240 s écoulées, tirage des images compris | Tirez les images à l'avance, vérifiez les redémarrages en boucle |
| `le bac à sable n'a pas démarré à temps` | Idem pour un bac à sable | Idem ; tout ce qui a été créé est supprimé |

Des bacs à sable oubliés ? `origami sandbox list` puis `origami sandbox down --all`.

## Lien Git

| Message | Cause | Correction |
|---|---|---|
| `Introuvable : lien Git du projet shop (origami git link <dépôt>)` | Le projet n'est pas relié | `origami git link ~/code/shop` |
| `core.hooksPath est défini (…) : ajoutez vous-même « origami git sync --quiet » à vos hooks` | Vos hooks vivent ailleurs | Ajoutez la ligne à vos hooks |
| `post-checkout existe déjà : non modifié. Ajoutez-y la ligne :` | Un hook étranger existe | Ajoutez la ligne affichée à ce hook |
| `ignorée (branche protégée : passer par une demande de fusion)` | Le fichier a changé sur une branche protégée | Importez sur une autre branche et ouvrez une demande |
| `invalide` dans `origami git status` | `origami.json` ne se lit pas ou est invalide | Corrigez le fichier ; le motif est affiché |

Voir [Lien Git](/collaboration/git).

## Encore bloqué

Ouvrez une issue sur [GitHub](https://github.com/cyprienbrisset/origami/issues) avec la commande, sa sortie complète, `origami-engine config` et les dernières lignes de `origami-engine console`.
