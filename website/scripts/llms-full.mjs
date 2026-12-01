// Concatène les pages Markdown du site, dans l'ordre de la barre latérale, en un seul fichier
// texte pour les modèles de langage : .vitepress/dist/llms-full.txt.
import { readFileSync, writeFileSync, existsSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { pages } from '../.vitepress/sidebar.mjs'

const root = join(dirname(fileURLToPath(import.meta.url)), '..')
const dist = join(root, '.vitepress', 'dist')
const site = 'https://cyprienbrisset.github.io/origami'

if (!existsSync(dist)) {
  console.error('llms-full : .vitepress/dist introuvable, lancez d\'abord vitepress build.')
  process.exit(1)
}

/** Retire le frontmatter YAML et renvoie sa description éventuelle. */
function split(source) {
  const match = source.match(/^---\n([\s\S]*?)\n---\n/)
  if (!match) return { description: '', body: source }
  const description = match[1].match(/^description:\s*(.+)$/m)?.[1]?.trim() ?? ''
  return { description, body: source.slice(match[0].length) }
}

const sections = []
for (const page of pages) {
  const file = join(root, `${page.replace(/^\//, '')}.md`)
  if (!existsSync(file)) throw new Error(`llms-full : page absente ${file}`)
  const { description, body } = split(readFileSync(file, 'utf8'))
  if (page === '/index') continue // l'accueil n'est qu'une vitrine
  const url = `${site}${page}`
  sections.push(
    [`<!-- ${url} -->`, description ? `> ${description}\n` : '', body.trim().replace(/\]\(\/(?!\/)/g, `](${site}/`)]
      .filter(Boolean)
      .join('\n'),
  )
}

const header = readFileSync(join(root, 'public', 'llms.txt'), 'utf8').trim()
const output = `${header}\n\n---\n\n${sections.join('\n\n---\n\n')}\n`
writeFileSync(join(dist, 'llms-full.txt'), output)
console.log(`llms-full : ${sections.length} pages, ${Math.round(output.length / 1024)} Kio → .vitepress/dist/llms-full.txt`)
