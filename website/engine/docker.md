---
description: Utiliser la CLI docker et Docker Compose avec le moteur Origami, par contexte ou par DOCKER_HOST.
---

# Docker et Compose

Le moteur expose l'API Docker Engine (Docker 28, API 1.51) sur un socket Unix du Mac. Votre CLI `docker`, Docker Compose et tout outil qui parle l'API Docker (SDK, extensions d'éditeur, Testcontainers…) fonctionnent avec lui sans modification.

```text
~/.origami/run/docker.sock
```

Le socket n'est accessible qu'à votre utilisateur (droits 600).

## Avec un contexte Docker (recommandé)

Un contexte garde vos autres moteurs disponibles et se change d'une commande :

```bash
docker context create origami --docker host=unix://$HOME/.origami/run/docker.sock
docker context use origami
```

```bash
docker context show
```

```text
origami
```

L'onboarding de l'app propose de le faire pour vous (étape « Le terminal », bouton « Utiliser Origami pour docker ») : il crée le contexte `origami` s'il n'existe pas, avec la description « Moteur Origami », puis le sélectionne. Si la CLI `docker` n'est pas installée, Origami fonctionne sans elle.

Pour revenir à un autre moteur :

```bash
docker context use default
```

## Avec `DOCKER_HOST`

Pour une seule session de terminal, ou dans un script :

```bash
export DOCKER_HOST=unix://$HOME/.origami/run/docker.sock
docker ps
```

`DOCKER_HOST` l'emporte sur le contexte sélectionné.

## Vérifier

```bash
docker version --format '{{.Server.Version}} (API {{.Server.APIVersion}})'
docker info --format '{{.OperatingSystem}} · {{.NCPU}} CPU · {{.MemTotal}} octets'
```

L'app affiche aussi la version du moteur en haut de la barre latérale (par exemple « Origami 28.3.3 »).

## Docker Compose

Compose parle la même API :

```bash
docker compose up -d
docker compose ps
docker compose logs -f api
```

Les ports publiés (`ports: ["8080:80"]`) sont relayés sur `localhost` comme avec Docker Desktop, et les montages de dossiers du dossier personnel (`./src:/app`) fonctionnent grâce au partage virtiofs. Voir [Ports et réseau](/engine/networking) et [Partage de fichiers](/engine/file-sharing).

::: info Compose et projets Origami
Une stack Compose lancée avec `docker compose` n'est pas versionnée : elle tourne dans le moteur comme n'importe quel conteneur. Pour la versionner, décrivez-la au [format de configuration](/concepts/configuration) d'Origami, ou utilisez « Versionner une stack en marche » dans l'onboarding de l'app.
:::

## Conteneurs d'Origami et conteneurs à vous

Le moteur est partagé : `docker ps` montre aussi ce que démarrent `origami up`, les bacs à sable et les essais d'exécution. On les reconnaît à leur nom (`origami-<projet>-…`) et à leurs étiquettes :

```bash
docker ps --filter label=dev.origami.sheet          # branches, bacs à sable, essais
docker ps --filter label=dev.origami.sandbox=1      # bacs à sable seulement
```

::: warning
Évitez de supprimer à la main les conteneurs `origami-*` : utilisez `origami down` ou `origami sandbox down`. Un conteneur supprimé à la main sera recréé au prochain `origami up`.
:::

## Ce qui diffère de Docker Desktop

| Point | Origami |
|---|---|
| Runtime par défaut | `origami` (`origami-runc`, qui enveloppe `runc`) ; voir [Mémoire dense](/concepts/dense-memory) |
| ASLR et graine de hachage Python dans les conteneurs | désactivés par défaut (mémoire dense) |
| Ports réservés à la VM (`-p 127.0.0.1:8080:80`) | non relayés sur le Mac |
| Contexte `docker` | `origami`, à créer une fois |
| Architecture des images | celle du Mac (`amd64` sur Intel, `arm64` sur Apple Silicon) |
