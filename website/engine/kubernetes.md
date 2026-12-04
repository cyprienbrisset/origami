---
description: Un cluster Kubernetes (k3s) dans la VM d'Origami, sur les images de Docker, et les branches d'un projet déployées chacune dans son namespace.
---

# Kubernetes

Origami peut faire tourner un cluster **Kubernetes** (k3s, une seule machine) dans sa VM, à côté de Docker. Deux usages :

- **le cluster seul**, avec `kubectl` et vos propres manifestes ou charts Helm : les images construites ou téléchargées avec `docker` servent directement aux pods, sans registre, et un service `LoadBalancer` répond sur `localhost` du Mac ;
- **les branches d'un projet Origami**, déployées chacune dans son namespace (`origami kube up`) : même configuration versionnée, mêmes secrets, mêmes images que `origami up`.

Il est désactivé par défaut : il prend environ 500 Mio de mémoire dans la VM.

## Activer

**Réglages › Kubernetes** (⌘,), case **Activer Kubernetes**, puis **Enregistrer et redémarrer**. Ou, dans `~/.origami/engine.json` :

```json
"kubernetes": true
```

Au démarrage suivant du moteur, k3s démarre dans la VM (le cluster est prêt en une vingtaine de secondes) et le moteur ajoute le contexte **`origami`** à `~/.kube/config` (ou au premier fichier de `KUBECONFIG`). Les autres contextes ne sont pas touchés ; `origami` ne devient le contexte courant que s'il n'y en avait aucun.

```bash
kubectl config use-context origami
kubectl get nodes
```

```text
NAME      STATUS   ROLES           AGE   VERSION        CONTAINER-RUNTIME
origami   Ready    control-plane   8s    v1.37.2+k3s1   docker://28.5.2
```

`kubectl` et `helm` ne sont pas fournis : `brew install kubectl helm`.

## Le cluster

| | |
|---|---|
| Distribution | k3s (canal stable, v1.37.2+k3s1), embarqué dans le système invité, empreinte vérifiée |
| Runtime | Docker du moteur (`--docker`) : les pods sont des conteneurs Docker, les images sont partagées |
| API | `https://127.0.0.1:26443`, relayée sur le Mac comme un port publié |
| Services `LoadBalancer` | joignables sur `localhost:<port>` du Mac (servicelb) |
| Stockage | `local-path` (classe par défaut), sur le disque de données de la VM |
| Données | `/var/lib/origami/k3s`, sur le disque de données : le cluster survit aux redémarrages |
| Retirés | traefik (ingress) et metrics-server, pour la mémoire |

### Une image locale, sans registre

```bash
docker build -t hello-local:1 .
kubectl create deployment web --image=hello-local:1
kubectl expose deployment web --type=LoadBalancer --port=8080 --target-port=80
curl http://localhost:8080
```

Une étiquette autre que `latest` est cherchée d'abord dans Docker (`imagePullPolicy: IfNotPresent` par défaut) : rien à pousser. Pour `latest`, précisez `imagePullPolicy: IfNotPresent`.

Les pods apparaissent aussi dans **Conteneurs** (préfixe `k8s_`), masqués par défaut : **Afficher les conteneurs gérés par Kubernetes**.

## Les branches d'un projet

```bash
origami kube up                    # la branche active
origami kube up main feature/auth  # plusieurs branches, chacune dans son namespace
origami kube status feature/auth
origami kube down feature/auth     # namespace et données de ses volumes supprimés
```

```text
main → namespace origami-shop-main
  11 objet(s) appliqué(s)
  web : http://localhost:43241
  ✓ 3 service(s) prêt(s)
feature/auth → namespace origami-shop-feature-auth
  11 objet(s) appliqué(s)
  web : http://localhost:8080
  ✓ 3 service(s) prêt(s)
```

Dans l'app : menu **Branches › Déployer « … » sur Kubernetes** (et **Retirer de Kubernetes**), quand Kubernetes est activé.

La configuration est celle de `origami up`, traduite ainsi :

| Origami | Kubernetes |
|---|---|
| branche | namespace `origami-<projet>-<branche>`, étiquettes `origami.dev/project` et `origami.dev/branch` |
| service | Deployment (stratégie `Recreate`), ou **Job** s'il ne redémarre pas (`restart: no` : migrations, initialisations) |
| nom du service | Service sans adresse virtuelle (headless) du même nom : les autres services l'appellent comme sur un réseau Compose, sur tous ses ports |
| variables et secrets | un Secret par service (`<service>-env`), jamais dans le Deployment ; son empreinte est dans le modèle de pod, une nouvelle version relance le service |
| image construite depuis un dépôt | construite par le moteur (même cache que Docker), utilisée telle quelle |
| volume | PersistentVolumeClaim (`local-path`) |
| dossier du Mac monté | volume `hostPath`, même chemin dans la VM (dossiers partagés) |
| healthcheck | sonde de disponibilité (`readinessProbe`) |
| ports publiés | Service `LoadBalancer` `<service>-public`, sur `localhost` : ports canoniques pour la **branche active**, sinon un port stable entre 40000 et 49999 tiré du namespace (affiché par `kube up`) |
| limites | `resources.limits` |

Un nouveau `kube up` applique les objets (server-side apply) et retire ceux que la configuration n'a plus (service supprimé ou renommé). `dependsOn` n'ordonne pas le démarrage sur Kubernetes : un service doit savoir attendre ses dépendances (la plupart réessaient).

### Bacs à sable

```bash
origami kube sandbox up feature/auth   # namespace jetable, secrets générés
origami kube sandbox list
origami kube sandbox down 767c0b
```

Comme un [bac à sable](/ai/sandboxes) Docker : tous les secrets sont générés pour lui (le trousseau n'est jamais lu), ses ports publiés lui sont propres. Il vit dans `origami-sandbox-<id>`, jusqu'à `sandbox down`.

## Ce qui reste propre à Docker

Les fonctions suivantes ne s'appliquent pas encore aux branches déployées sur Kubernetes : volumes copie-à-l'écriture et instantanés de données (`origami snapshot`), pliage profond (branches endormies), coût par branche, schéma animé par le trafic, mode direct (`spec.build.live` : l'image complète est construite), et les outils MCP des bacs à sable (`sandbox_exec`, `sandbox_http`). Le versionnement (commits, diff, fusion, demandes) est le même : il porte sur la configuration, pas sur le moteur qui l'exécute.

## Désactiver ou réinitialiser

Décochez **Activer Kubernetes** et redémarrez le moteur : k3s ne démarre plus, ses données restent sur le disque. Pour repartir d'un cluster vierge, supprimez-les dans la VM avant de le réactiver :

```bash
docker run --rm --privileged -v /var/lib/origami:/data alpine rm -rf /data/k3s
```
