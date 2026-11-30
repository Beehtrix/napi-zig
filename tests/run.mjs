// The repository's Node.js test runner, used by `zig build test-node`:
//
//     node tests/run.mjs [--env=NAME=value...] <test-dir> <addon.node> [index.d.ts]
//
// Points the `load.mjs` of an example at freshly built artifacts (through
// NAPI_ZIG_ADDON / NAPI_ZIG_DTS) and runs every `*.test.mjs` in <test-dir>.
// `--env` sets more variables for the suite (e.g. NAPI_ZIG_WASM_LOADER):
// the build passes them as arguments, not as its own environment, which
// it records when it is configured.
import { run } from 'node:test'
import { spec } from 'node:test/reporters'
import { readdirSync } from 'node:fs'
import { createRequire } from 'node:module'
import { join, resolve } from 'node:path'

const args = process.argv.slice(2)
for (const arg of args.filter((a) => a.startsWith('--env='))) {
  const [name, ...value] = arg.slice('--env='.length).split('=')
  process.env[name] = value.join('=')
}
const [testDir, addon, dts] = args.filter((a) => !a.startsWith('--env='))
if (!testDir || !addon) {
  console.error('usage: node tests/run.mjs <test-dir> <addon> [index.d.ts]')
  process.exit(2)
}
process.env.NAPI_ZIG_ADDON = resolve(addon)
// A WebAssembly build of an example is loaded through emnapi, an optional
// dev dependency (`npm install` at the repository root): skip without it.
if (addon.endsWith('.wasm')) {
  try {
    createRequire(import.meta.url)('@emnapi/core')
  } catch {
    console.log(`emnapi is not installed; skipping ${testDir} against ${addon} (npm install)`)
    process.exit(0)
  }
}
if (dts) process.env.NAPI_ZIG_DTS = resolve(dts)

const dir = resolve(testDir)
const files = readdirSync(dir)
  .filter((name) => name.endsWith('.test.mjs'))
  .sort()
  .map((name) => join(dir, name))

run({ files, concurrency: true })
  .on('test:fail', () => {
    process.exitCode = 1
  })
  .compose(spec)
  .pipe(process.stdout)
