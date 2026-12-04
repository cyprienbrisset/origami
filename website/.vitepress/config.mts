import { defineConfig } from 'vitepress'
import { sidebar } from './sidebar.mjs'

const site = 'https://cyprienbrisset.github.io/origami/'
const description =
  "Origami fait tourner vos conteneurs sur Mac, dans sa propre VM, et versionne vos environnements comme du code : branches, diff, demandes de fusion, bacs à sable pour les agents IA."

export default defineConfig({
  lang: 'fr-FR',
  title: 'Origami',
  titleTemplate: ':title · Origami',
  description,
  base: '/origami/',
  cleanUrls: true,
  // Direction Sumi-e : l'encre de nuit par défaut, le clair reste disponible.
  appearance: 'dark',
  lastUpdated: true,
  srcExclude: ['scripts/**', 'README.md'],

  head: [
    ['link', { rel: 'icon', type: 'image/svg+xml', href: '/origami/logo.svg' }],
    ['link', { rel: 'alternate', type: 'text/plain', href: '/origami/llms.txt', title: 'llms.txt' }],
    ['link', { rel: 'preconnect', href: 'https://fonts.googleapis.com' }],
    ['link', { rel: 'preconnect', href: 'https://fonts.gstatic.com', crossorigin: '' }],
    [
      'link',
      {
        rel: 'stylesheet',
        href: 'https://fonts.googleapis.com/css2?family=JetBrains+Mono:wght@400;500&family=Shippori+Mincho:wght@500;700&family=Zen+Kaku+Gothic+New:wght@400;500;700&display=swap',
      },
    ],
    ['meta', { name: 'theme-color', content: '#131418' }],
    ['meta', { property: 'og:type', content: 'website' }],
    ['meta', { property: 'og:title', content: 'Origami' }],
    ['meta', { property: 'og:description', content: description }],
    ['meta', { property: 'og:url', content: site }],
    ['meta', { property: 'og:image', content: `${site}assets/history-dark.png` }],
  ],

  sitemap: { hostname: site },

  markdown: {
    lineNumbers: false,
    codeCopyButtonTitle: 'Copier',
    container: {
      tipLabel: 'Astuce',
      warningLabel: 'Attention',
      dangerLabel: 'Danger',
      infoLabel: 'À savoir',
      detailsLabel: 'Détails',
    },
  },

  themeConfig: {
    logo: { src: '/logo.svg', alt: '' },
    siteTitle: 'Origami',

    nav: [
      { text: 'Guide', link: '/guide/introduction', activeMatch: '/guide/' },
      { text: 'Concepts', link: '/concepts/projects', activeMatch: '/concepts/' },
      { text: 'Moteur', link: '/engine/overview', activeMatch: '/engine/' },
      { text: 'Collaboration', link: '/collaboration/merge', activeMatch: '/collaboration/' },
      { text: 'IA et tests', link: '/ai/overview', activeMatch: '/ai/' },
      { text: 'Référence', link: '/reference/cli', activeMatch: '/reference/' },
      { text: 'Aide', link: '/help/troubleshooting', activeMatch: '/help/' },
      { text: 'Performances', link: '/performance', activeMatch: '/performance' },
    ],

    sidebar,

    socialLinks: [{ icon: 'github', link: 'https://github.com/cyprienbrisset/origami', ariaLabel: 'Dépôt GitHub' }],

    editLink: {
      pattern: 'https://github.com/cyprienbrisset/origami/edit/main/website/:path',
      text: 'Modifier cette page sur GitHub',
    },

    search: {
      provider: 'local',
      options: {
        translations: {
          button: { buttonText: 'Rechercher', buttonAriaLabel: 'Rechercher' },
          modal: {
            displayDetails: 'Afficher la liste détaillée',
            resetButtonTitle: 'Effacer la recherche',
            backButtonTitle: 'Fermer la recherche',
            noResultsText: 'Aucun résultat pour',
            footer: {
              selectText: 'pour ouvrir',
              selectKeyAriaLabel: 'Entrée',
              navigateText: 'pour naviguer',
              navigateUpKeyAriaLabel: 'Flèche vers le haut',
              navigateDownKeyAriaLabel: 'Flèche vers le bas',
              closeText: 'pour fermer',
              closeKeyAriaLabel: 'Échap',
            },
          },
        },
      },
    },

    outline: { level: [2, 3], label: 'Sur cette page' },
    docFooter: { prev: 'Page précédente', next: 'Page suivante' },
    lastUpdated: {
      text: 'Mis à jour le',
      formatOptions: { dateStyle: 'long', timeStyle: undefined },
    },
    darkModeSwitchLabel: 'Apparence',
    lightModeSwitchTitle: 'Passer au thème clair',
    darkModeSwitchTitle: 'Passer au thème sombre',
    sidebarMenuLabel: 'Menu',
    returnToTopLabel: 'Retour en haut',
    langMenuLabel: 'Langue',
    skipToContentLabel: 'Aller au contenu',
    externalLinkIcon: false,
    notFound: {
      title: 'Page introuvable',
      quote: "Cette page n'existe pas, ou elle a changé d'adresse.",
      linkLabel: "Retour à l'accueil",
      linkText: "Retour à l'accueil",
      code: '404',
    },

    footer: {
      message: 'Origami est en version alpha : les commandes et formats peuvent encore changer.',
      copyright: 'Chaque environnement est une feuille ; chaque changement, un pli.',
    },
  },
})
