// Regenerates ../index.cjs from the export list of napi-rs's generated
// loader: `node harness/gen-index.mjs <napi-rs>/examples/napi/index.cjs`.
// Only the names are taken; the loader itself is ours. The names the copied
// tests import are added too.
import { readdirSync, readFileSync, writeFileSync } from 'node:fs'

const source = process.argv[2]
if (!source) {
  console.error('usage: node harness/gen-index.mjs <napi-rs>/examples/napi/index.cjs')
  process.exit(2)
}
const names = new Set([...readFileSync(source, 'utf8').matchAll(/^module\.exports\.([A-Za-z0-9_$]+) =/gm)].map((m) => m[1]))
// Plus what the copied tests import (a few napi-rs exports are attached at
// run time, e.g. by `#[napi(module_exports)]`).
const testsDir = new URL('../__tests__/', import.meta.url)
for (const file of readdirSync(testsDir)) {
  const text = readFileSync(new URL(file, testsDir), 'utf8')
  for (const m of text.matchAll(/import\s*\{([^}]*)\}\s*from\s*'\.\.\/index\.cjs'/g)) {
    for (const item of m[1].split(',')) {
      const name = item.trim().split(/\s+as\s+/)[0]
      if (name && !name.startsWith('type ')) names.add(name)
    }
  }
}
const sorted = [...names].sort()
const target = new URL('../index.cjs', import.meta.url)
const header = readFileSync(target, 'utf8').split('\n// --- exports ---\n')[0]
writeFileSync(target, `${header}\n// --- exports ---\n${sorted.map((n) => `module.exports.${n} = binding.${n}`).join('\n')}\n`)
console.log(`${sorted.length} exports`)
