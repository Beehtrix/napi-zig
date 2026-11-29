// Entry point used by `zig build test-node` at the repository root:
//
//     node run.mjs <path/to/basic.node> <path/to/index.d.ts>
//
// It points the test files at freshly built artifacts and runs them.
import { run } from 'node:test'
import { spec } from 'node:test/reporters'
import { readdirSync } from 'node:fs'
import { dirname, join, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'

const here = dirname(fileURLToPath(import.meta.url))
const [addon, dts] = process.argv.slice(2)
if (addon) process.env.NAPI_ZIG_ADDON = resolve(addon)
if (dts) process.env.NAPI_ZIG_DTS = resolve(dts)

const files = readdirSync(here)
  .filter((name) => name.endsWith('.test.mjs'))
  .map((name) => join(here, name))

run({ files, concurrency: true })
  .on('test:fail', () => {
    process.exitCode = 1
  })
  .compose(spec)
  .pipe(process.stdout)
