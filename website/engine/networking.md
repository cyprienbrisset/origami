---
description: Comment le moteur relaie les ports des conteneurs sur localhost du Mac, par vsock.
---

# Ports et réseau

Un port publié par un conteneur (`-p 8080:80`, ou `"ports": ["8080:80/tcp"]` dans une configuration) devient joignable sur `localhost:8080` depuis le Mac, comme avec Docker Desktop ou les autres moteurs. Le relais passe par vsock, pas par le réseau : il n'écoute que sur la boucle locale et ne demande aucune permission « réseau local » à macOS.

```bash
docker run -d --name web -p 8080:80 nginx:alpine
curl -I http://localhost:8080
```

## Comment le relais fonctionne

```text
 navigateur ─► 127.0.0.1:8080 ou [::1]:8080      (Mac, PortForwarder)
                     │  connexion vsock vers le port 2378, en-tête « 8080\n »
                     ▼
               forward.sh dans la VM ─► 127.0.0.1:8080 ─► conteneur
```

1. Toutes les 2 secondes, le moteur lit la liste des conteneurs en marche et leurs ports publiés.
2. Pour chaque nouveau port TCP, il ouvre une écoute sur `127.0.0.1` **et** `::1`. Les ports qui ne sont plus publiés sont fermés.
3. Chaque connexion entrante ouvre une connexion vsock vers le port 2378 de l'invité, envoie `<port>\n`, puis relie les deux flux vers `127.0.0.1:<port>` dans la VM.

## Ce qui est relayé

| Publication | Relayée sur le Mac |
|---|---|
| `-p 8080:80` (toutes les interfaces de la VM) | oui |
| `-p 0.0.0.0:8080:80` ou `-p [::]:8080:80` | oui |
| `-p 127.0.0.1:8080:80` | non : le port reste réservé à la VM |
| ports UDP | non |
| `EXPOSE` sans publication | non |

Les ports ne sont ouverts que sur la boucle locale du Mac, **jamais sur le réseau local** : un collègue sur le même Wi-Fi ne peut pas joindre vos conteneurs.

## Port déjà utilisé sur le Mac

Un port n'est relayé que si `127.0.0.1` et `::1` sont tous deux libres. Si un service du Mac écoute déjà sur l'une des deux adresses, Origami ne lui vole pas ses clients : le port n'est pas relayé, et le moteur le signale une fois sur sa sortie d'erreur :

```text
port 5432 déjà utilisé sur le Mac : non relayé
```

Que faire :

```bash
lsof -nP -iTCP:5432 -sTCP:LISTEN     # qui occupe le port ?
```

Arrêtez le service du Mac, ou publiez le conteneur sur un autre port (`"ports": ["5433:5432/tcp"]`). Le relais s'ouvre automatiquement dans les 2 secondes qui suivent la libération du port.

## Ports des branches Origami

| Ce qui tourne | Ports publiés sur le Mac |
|---|---|
| Branche active | ports canoniques de la configuration (`8080:80` → `localhost:8080`) |
| Autres branches en marche | aucun : elles tournent sans collision |
| Bac à sable | chaque port déclaré sur un port libre du Mac, choisi à la création ; les variables `localhost:<port>` suivent ; l'URL est renvoyée |
| Essai d'exécution | aucun |

Changer de branche active puis relancer `origami up` déplace les ports canoniques vers la nouvelle branche.

```bash
origami sandbox up feature/cache --json | jq -r '.services[] | select(.name=="api") | .urls["80/tcp"]'
```

```text
http://localhost:32768
```

## Réseau entre conteneurs

- Chaque branche en marche a son réseau Docker : `origami-<projet>-<branche>`.
- Un service y est joignable par son nom (`db`, `redis`) : c'est son alias réseau.
- Un service commun à plusieurs branches est rattaché au réseau de chacune, sous le même nom. Voir [Plis et mutualisation](/concepts/plies).
- Les bacs à sable et les essais ont leur propre réseau, isolé de celui des branches.

## Réseau de la VM

La VM sort sur Internet par le NAT de Virtualization.framework (adresse obtenue par DHCP, adresse MAC fixe enregistrée dans `engine.json`, donc même adresse IP d'un démarrage à l'autre). Les conteneurs peuvent tirer des images et appeler des services externes.

::: info Prévu
Les domaines locaux `<conteneur>.origami.internal` et l'accès depuis la VM aux services de l'hôte sont prévus, pas encore livrés.
:::

## Sécurité des ports vsock

Les ports vsock de l'invité (2375 API Docker, 2377 contrôle, 2378 relais, 2379 compteurs) ne sont joignables que par le processus `origami-engine` : le module `vsock_loopback` est interdit dans l'invité, et chaque relais refuse de démarrer s'il est chargé. Un conteneur ne peut donc pas atteindre l'API Docker par vsock. Voir [Sécurité](/help/security).
