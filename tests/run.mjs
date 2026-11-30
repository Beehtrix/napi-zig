// The repository's Node.js test runner, used by `zig build test-node`:
//
//     node tests/run.mjs <test-dir> <addon.node> [index.d.ts]
//
// Points the `load.mjs` of an example at freshly built artifacts (through
// NAPI_ZIG_ADDON / NAPI_ZIG_DTS) and runs every `*.test.mjs` in <test-dir>.
import { run } from 'node:test'
import { spec } from 'node:test/reporters'
import { readdirSync } from 'node:fs'
import { join, resolve } from 'node:path'

const [testDir, addon, dts] = process.argv.slice(2)
if (!testDir || !addon) {
  console.error('usage: node tests/run.mjs <test-dir> <addon> [index.d.ts]')
  process.exit(2)
}
process.env.NAPI_ZIG_ADDON = resolve(addon)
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
