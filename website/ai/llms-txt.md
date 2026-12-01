---
description: Les fichiers llms.txt et llms-full.txt, qui présentent Origami aux modèles de langage.
---

# llms.txt

Le site publie deux fichiers texte destinés aux modèles de langage, selon la convention [llms.txt](https://llmstxt.org) : un index court et la documentation complète en un seul fichier. Donnez-les à un agent pour qu'il connaisse Origami sans parcourir le site.

| Fichier | Adresse | Contenu |
|---|---|---|
| `llms.txt` | [https://cyprienbrisset.github.io/origami/llms.txt](https://cyprienbrisset.github.io/origami/llms.txt) | Résumé, points essentiels pour un agent, liens vers les pages utiles |
| `llms-full.txt` | [https://cyprienbrisset.github.io/origami/llms-full.txt](https://cyprienbrisset.github.io/origami/llms-full.txt) | Toutes les pages du site, en Markdown, dans l'ordre de la barre latérale |

## llms.txt

Le fichier commence par un résumé d'Origami, puis donne à l'agent ce qu'il doit savoir avant tout appel :

- se connecter par `origami mcp`, moteur démarré ;
- pour un test e2e, `sandbox_create`, les tests, puis **toujours** `sandbox_destroy` ;
- un commit remplace toute la configuration : `show_config`, modifier, puis `commit_config` ;
- pas de fusion dans une branche protégée, pas d'ajout de montage du Mac ni de secret ;
- les secrets sont des noms (`secret:db-password`), leurs valeurs sont dans le trousseau.

Suivent les liens vers les pages les plus utiles à un agent : [Outils MCP](/ai/tools), [Bacs à sable](/ai/sandboxes), [Format de configuration](/concepts/configuration), [Garde-fous](/ai/guardrails), et la référence.

## llms-full.txt

`llms-full.txt` concatène toutes les pages Markdown du site, sans leur en-tête technique, en indiquant l'adresse de chacune. Il est régénéré à chaque publication du site, et reste donc aligné sur la documentation en ligne.

```bash
curl -s https://cyprienbrisset.github.io/origami/llms-full.txt | wc -c
```

## Utilisation

Avec Claude Code, dans un dépôt qui utilise Origami, une ligne dans `CLAUDE.md` suffit :

```md
Environnements : Origami (serveur MCP « origami »). Documentation : https://cyprienbrisset.github.io/origami/llms.txt
```

Dans une conversation, collez l'adresse de `llms-full.txt` ou son contenu. Pour un agent qui ne lit pas le web, le fichier peut aussi être ajouté au contexte comme n'importe quel document.

::: tip MCP d'abord
Le serveur MCP renvoie déjà, à l'initialisation, des instructions courtes et la description de chaque outil. `llms.txt` complète ces informations avec le modèle mental (projets, branches, plis) et les recettes. Voir [Serveur MCP](/ai/mcp).
:::
