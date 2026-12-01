---
description: La mémoire dense fusionne les pages mémoire identiques des conteneurs semblables (KSM, ASLR désactivée).
---

# Mémoire dense

Les [plis](/concepts/plies) évitent de faire tourner deux fois le même service. La **mémoire dense** va plus loin : des services différents mais bâtis sur la même image de base ne paient leur mémoire commune qu'une fois. Elle est activée par défaut et s'applique à tous les conteneurs du moteur, y compris ceux lancés directement avec `docker run`.

## Ce qu'on gagne

Mesure sur six conteneurs `python:3.13-alpine` identiques, interpréteur et modules standard chargés :

| Configuration | Pages fusionnées | Mémoire consommée | Mémoire privée par conteneur |
|---|---|---|---|
| Normale (ASLR, hachage aléatoire) | 3 Mo | 130 Mo | 17,5 Mo |
| ASLR désactivée seule | 17 Mo | — | — |
| **Mémoire dense** | **95 Mo** | **70 Mo (−46 %)** | **0,2 Mo** |

Six conteneurs Python passent ainsi de 130 à 70 Mo.

## Pourquoi c'est nécessaire

La mémoire d'un processus a deux parts :

| Part | Taille (Python) | Sans mémoire dense |
|---|---|---|
| Fichiers de la couche de base (binaire, bibliothèques) | 8,3 Mo | déjà chargée une seule fois par le noyau, pour tous les conteneurs |
| Mémoire privée remplie au démarrage (imports, objets) | 17,5 Mo | dupliquée dans chaque conteneur |

La mémoire privée est presque la même d'un conteneur à l'autre, mais placée à des adresses aléatoires (ASLR) et marquée par des valeurs aléatoires (graine de hachage). Les pages diffèrent donc octet par octet, et KSM, le mécanisme du noyau Linux qui fusionne les pages identiques, ne trouve presque rien à fusionner (0,26 Mo par processus).

## Comment ça marche

Trois pièces, dans la VM :

| Pièce | Rôle |
|---|---|
| KSM | activé au démarrage de l'invité, avec un balayage modéré (200 pages toutes les 100 ms) pour ne pas vider la batterie |
| `origami-ksm-exec` | lance `dockerd` avec `PR_SET_MEMORY_MERGE` (mémoire éligible à la fusion) et `ADDR_NO_RANDOMIZE` (placement déterministe), hérités par tous les conteneurs |
| `origami-runc` | runtime OCI par défaut, qui enveloppe `runc` et ajoute juste avant chaque création de conteneur `PYTHONHASHSEED=0`, sauf si le conteneur le définit déjà |

Deux démarrages identiques produisent alors des pages identiques, que KSM fusionne.

## Activer ou désactiver

L'option `denseMemory` de `~/.origami/engine.json` vaut `true` par défaut (y compris pour les configurations créées avant son apparition) :

```json
{
  "denseMemory": false
}
```

Elle est transmise au noyau de l'invité par `origami.dense=1` et prend effet au prochain démarrage du moteur. Voir [Réglages](/engine/settings).

À la mise en route, la console de la VM le confirme :

```text
origami[dockerd]: mémoire dense active : ASLR et aléa de hachage désactivés dans les conteneurs (denseMemory dans ~/.origami/engine.json)
```

Sans mémoire dense, KSM reste actif : les pages déjà identiques sont toujours fusionnées, avec un gain modeste.

::: warning Compromis
La mémoire dense retire l'ASLR et l'aléa de hachage dans les conteneurs. C'est adapté au développement local, où les ports ne sont exposés que sur la boucle locale du Mac. Si vous testez un comportement qui dépend de ces protections, désactivez-la.
:::

## Autres runtimes

Mesures Node.js 22, six conteneurs identiques (`http`, `crypto`, `zlib`, `stream` chargés) :

| Configuration | Pages fusionnées | Mémoire privée par processus |
|---|---|---|
| Mémoire dense (ASLR désactivée) | 25 Mo | 5,6 Mo |
| + `--hash-seed=1` | 26 Mo | 5,9 Mo |
| + `--hash-seed=1 --random-seed=1` | 53 Mo | 0,2 Mo |

Aucun réglage Node n'est injecté automatiquement : `--random-seed` fixe aussi la graine de `Math.random()`, ce qui ferait produire les mêmes valeurs « aléatoires » à toutes les instances. Les extensions prévues : JVM (archives CDS partagées), Ruby, et des options explicites par service.

## Mesurer

Le moteur publie toutes les 5 secondes les compteurs mémoire de la VM, dont la mémoire économisée par KSM. `origami plies` et la barre latérale de l'app les affichent :

```text
Mémoire de la VM : 1,1 Go utilisés sur 4 Go, 96 Mo économisés par la fusion des pages identiques.
```

Le détail des champs est dans [Mémoire et relevé](/engine/memory).
