// Generates the pages of the site whose content lives elsewhere in the
// repository, so that it is written once: docs/API.md, CHANGELOG.md,
// CONTRIBUTING.md, bench/README.md and the type mapping table of
// ARCHITECTURE.md. Run before `vitepress dev` / `vitepress build` (the npm
// scripts do); the outputs are listed in website/.gitignore.
//
// Relative links of the sources are rewritten: to the page of the site
// that shows the target when there is one, else to the file on GitHub.
import { existsSync, mkdirSync, readFileSync, statSync, writeFileSync } from 'node:fs'
import { dirname, join, posix } from 'node:path'
import { fileURLToPath } from 'node:url'

const website = join(dirname(fileURLToPath(import.meta.url)), '..')
const root = join(website, '..')
const repo = 'https://github.com/hunghg255/napi-zig'

/** Repository files that are pages of the site (path -> site link). */
const pages = {
  'docs/API.md': '/reference/api',
  'CHANGELOG.md': '/changelog',
  'CONTRIBUTING.md': '/contributing',
  'bench/README.md': '/benchmarks',
  'ARCHITECTURE.md#type-mapping': '/guide/functions#type-mapping',
}

/** What each generated page is made from. Pages name their source in the
 * frontmatter (`source`), which the edit links of the site follow. */
export const generated = [
  {
    source: 'docs/API.md',
    out: 'reference/api.md',
    frontmatter: { title: 'API reference', outline: [2, 3] },
  },
  {
    source: 'CHANGELOG.md',
    out: 'changelog.md',
    frontmatter: { title: 'Changelog', outline: 2 },
  },
  {
    source: 'CONTRIBUTING.md',
    out: 'contributing.md',
    frontmatter: { title: 'Contributing' },
  },
  {
    source: 'bench/README.md',
    out: 'benchmarks.md',
    frontmatter: { title: 'Benchmarks' },
    intro:
      'napi-zig is measured against hand-written C on Node-API, napi-rs and plain JavaScript. ' +
      'This page is [`bench/README.md`](' + repo + '/blob/main/bench/README.md) of the repository; ' +
      'the sources of every implementation are in [`bench/`](' + repo + '/tree/main/bench).',
  },
  {
    // A fragment included by guide/functions.md.
    source: 'ARCHITECTURE.md',
    out: 'guide/_type-mapping.md',
    section: '## Type mapping',
    dropHeading: true,
  },
]

function rewriteLinks(markdown, source) {
  return markdown.replace(/\]\(([^)\s]+)\)/g, (match, target) => {
    if (/^[a-z]+:/i.test(target) || target.startsWith('#')) return match
    const [path, hash] = target.split('#')
    const resolved = posix.normalize(posix.join(posix.dirname(source), path)).replace(/\/$/, '')
    const page = pages[`${resolved}#${hash}`] ?? pages[resolved]
    if (page) return `](${page}${page.includes('#') || !hash ? '' : `#${hash}`})`
    // Directories open as trees on GitHub, files as blobs.
    const full = join(root, resolved)
    if (!existsSync(full)) throw new Error(`sync: ${source} links to ${target}, which does not exist`)
    const kind = statSync(full).isDirectory() ? 'tree' : 'blob'
    return `](${repo}/${kind}/main/${resolved}${hash ? `#${hash}` : ''})`
  })
}

function section(markdown, heading) {
  const lines = markdown.split('\n')
  const start = lines.indexOf(heading)
  if (start === -1) throw new Error(`sync: heading '${heading}' not found`)
  const level = heading.match(/^#+/)[0].length
  let end = lines.length
  for (let i = start + 1; i < lines.length; i++) {
    const m = lines[i].match(/^(#+) /)
    if (m && m[1].length <= level) {
      end = i
      break
    }
  }
  return lines.slice(start, end).join('\n')
}

function yaml(frontmatter) {
  const lines = Object.entries(frontmatter).map(([k, v]) => `${k}: ${JSON.stringify(v)}`)
  return `---\n${lines.join('\n')}\n---\n\n`
}

export function sync() {
  for (const page of generated) {
    let text = readFileSync(join(root, page.source), 'utf8')
    if (page.section) text = section(text, page.section)
    if (page.dropHeading) text = text.split('\n').slice(1).join('\n').trimStart()
    text = rewriteLinks(text, page.source)
    if (page.intro) text = text.replace(/^(# .*\n)/, `$1\n${page.intro}\n`)
    const banner = `<!-- Generated from ${page.source} by website/scripts/sync.mjs. Edit that file instead. -->\n\n`
    const out = (page.frontmatter ? yaml({ ...page.frontmatter, source: page.source }) : '') + banner + text.trimEnd() + '\n'
    const dest = join(website, page.out)
    mkdirSync(dirname(dest), { recursive: true })
    writeFileSync(dest, out)
  }
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  sync()
  console.log(`synced ${generated.length} pages from the repository`)
}
