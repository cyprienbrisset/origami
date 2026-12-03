// Barre latérale du site, partagée par la configuration VitePress et par scripts/llms-full.mjs
// (qui concatène les pages dans cet ordre).

export const sidebar = [
  {
    text: 'Démarrage',
    items: [
      { text: 'Introduction', link: '/guide/introduction' },
      { text: 'Installation', link: '/guide/installation' },
      { text: 'Prise en main rapide', link: '/guide/quick-start' },
      { text: "Visite de l'app", link: '/guide/app-tour' },
      { text: 'Comparatif avec un autre moteur', link: '/guide/benchmarks' },
    ],
  },
  {
    text: 'Concepts',
    items: [
      { text: 'Projets et références', link: '/concepts/projects' },
      { text: 'Branches et commits', link: '/concepts/branches-commits' },
      { text: 'Format de configuration', link: '/concepts/configuration' },
      { text: 'Plis et mutualisation', link: '/concepts/plies' },
      { text: 'Mémoire dense', link: '/concepts/dense-memory' },
      { text: 'Pliage profond', link: '/concepts/deep-folding' },
      { text: 'Données par branche', link: '/concepts/branch-data' },
      { text: "Constructions d'images", link: '/concepts/builds' },
      { text: 'Secrets', link: '/concepts/secrets' },
      { text: 'Import et architecture', link: '/concepts/import' },
    ],
  },
  {
    text: 'Moteur',
    items: [
      { text: "Vue d'ensemble", link: '/engine/overview' },
      { text: 'Docker et Compose', link: '/engine/docker' },
      { text: 'Ports et réseau', link: '/engine/networking' },
      { text: 'Partage de fichiers', link: '/engine/file-sharing' },
      { text: 'Réglages', link: '/engine/settings' },
      { text: 'Kubernetes', link: '/engine/kubernetes' },
      { text: 'Mémoire et relevé', link: '/engine/memory' },
      { text: 'Arrêt et cycle de vie', link: '/engine/lifecycle' },
    ],
  },
  {
    text: 'Collaboration',
    items: [
      { text: 'Fusion et conflits', link: '/collaboration/merge' },
      { text: 'Demandes de fusion', link: '/collaboration/requests' },
      { text: "Vérifications et essais d'exécution", link: '/collaboration/checks' },
      { text: 'Revues', link: '/collaboration/reviews' },
      { text: 'Branches protégées', link: '/collaboration/protected-branches' },
      { text: 'Revert, restore et tags', link: '/collaboration/history' },
      { text: 'Audit', link: '/collaboration/audit' },
      { text: 'Lien Git', link: '/collaboration/git' },
    ],
  },
  {
    text: 'IA et tests',
    items: [
      { text: "Vue d'ensemble", link: '/ai/overview' },
      { text: 'Serveur MCP', link: '/ai/mcp' },
      { text: 'Outils MCP', link: '/ai/tools' },
      { text: 'Bacs à sable', link: '/ai/sandboxes' },
      { text: 'Tests e2e en script et en CI', link: '/ai/e2e' },
      { text: 'Garde-fous', link: '/ai/guardrails' },
      { text: 'llms.txt', link: '/ai/llms-txt' },
    ],
  },
  {
    text: 'Référence',
    items: [
      { text: 'CLI origami', link: '/reference/cli' },
      { text: 'project, branch, checkout', link: '/reference/project' },
      { text: 'commit, status, show, log, diff', link: '/reference/versions' },
      { text: 'merge, revert, restore, tag, audit', link: '/reference/history' },
      { text: 'up, down, plies, cost, sleep, wake, secret', link: '/reference/run' },
      { text: 'request', link: '/reference/request' },
      { text: 'sandbox', link: '/reference/sandbox' },
      { text: 'git', link: '/reference/git' },
      { text: 'import, analyze, graph, service', link: '/reference/import' },
      { text: 'mcp', link: '/reference/mcp' },
      { text: 'origami-engine', link: '/reference/engine' },
      { text: "Variables d'environnement", link: '/reference/environment' },
      { text: 'Fichiers et emplacements', link: '/reference/files' },
    ],
  },
  {
    text: 'Aide',
    items: [
      { text: 'Sécurité', link: '/help/security' },
      { text: 'Dépannage', link: '/help/troubleshooting' },
      { text: 'FAQ', link: '/help/faq' },
      { text: 'Architecture', link: '/help/architecture' },
      { text: 'Feuille de route', link: '/help/roadmap' },
    ],
  },
]

/** Pages dans l'ordre de lecture : accueil, puis la barre latérale. */
export const pages = ['/index', ...sidebar.flatMap((group) => group.items.map((item) => item.link))]
