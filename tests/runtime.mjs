// Runs an example's test suite under another JS runtime that implements
// Node-API, used by `zig build test-bun` / `test-deno`:
//
//     node tests/runtime.mjs [--env=NAME=value...] <bun|deno> <test-dir> <addon> [index.d.ts]
//
// The suites are the ones `tests/run.mjs` runs under Node.js: they are
// written against `node:test`, which both `bun test` and `deno test` run
// natively. The runtime is looked up in NAPI_ZIG_BUN / NAPI_ZIG_DENO, then
// on PATH, then in the repository's node_modules/.bin (`npm install
// --no-save bun deno`); without it the suite is skipped, not failed
// (unless NAPI_ZIG_REQUIRE_RUNTIME is set).
import { spawnSync } from 'node:child_process'
import { createRequire } from 'node:module'
import { existsSync, readdirSync } from 'node:fs'
import { delimiter, dirname, join, relative, resolve, sep } from 'node:path'
import { fileURLToPath } from 'node:url'

// (`--env`: more variables for the suite, as for tests/run.mjs.)
const argv = process.argv.slice(2)
for (const arg of argv.filter((a) => a.startsWith('--env='))) {
  const [name, ...value] = arg.slice('--env='.length).split('=')
  process.env[name] = value.join('=')
}
const [runtime, testDir, addon, dts] = argv.filter((a) => !a.startsWith('--env='))
if (!['bun', 'deno'].includes(runtime) || !testDir || !addon) {
  console.error('usage: node tests/runtime.mjs <bun|deno> <test-dir> <addon> [index.d.ts]')
  process.exit(2)
}

const root = join(dirname(fileURLToPath(import.meta.url)), '..')

function findExecutable(name) {
  const fromEnv = process.env[`NAPI_ZIG_${name.toUpperCase()}`]
  if (fromEnv) return fromEnv
  const names = process.platform === 'win32' ? [`${name}.exe`, `${name}.cmd`] : [name]
  const dirs = [...(process.env.PATH ?? '').split(delimiter), join(root, 'node_modules', '.bin')]
  for (const dir of dirs) {
    for (const file of names) {
      if (dir && existsSync(join(dir, file))) return join(dir, file)
    }
  }
  return null
}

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
const executable = findExecutable(runtime)
if (!executable) {
  // CI sets NAPI_ZIG_REQUIRE_RUNTIME so that a broken setup is not a pass.
  const required = Boolean(process.env.NAPI_ZIG_REQUIRE_RUNTIME)
  console.log(`${runtime} is not installed; ${required ? 'failing' : 'skipping'} ${testDir} (npm install --no-save ${runtime})`)
  process.exit(required ? 1 : 0)
}

// Paths relative to the repository, spelled `./dir/file`: `bun test`
// takes any other argument (a Windows drive path, say) as a name filter.
const dir = resolve(testDir)
const files = readdirSync(dir)
  .filter((name) => name.endsWith('.test.mjs'))
  .sort()
  .map((name) => './' + relative(root, join(dir, name)).split(sep).join('/'))

const args = runtime === 'bun'
  ? ['test', '--timeout', '60000', ...files]
  // Node-API needs --allow-ffi; the suites also spawn processes, read
  // files and set V8 flags. Type checking is the suites' own business.
  : ['test', '--allow-all', '--no-check', ...files]

const env = { ...process.env, NAPI_ZIG_ADDON: resolve(addon) }
if (dts) env.NAPI_ZIG_DTS = resolve(dts)
// (No colours: the output ends up in the build summary.)
env.NO_COLOR = '1'
const result = spawnSync(executable, args, {
  cwd: root,
  env,
  stdio: 'inherit',
  // A `.cmd` shim from node_modules/.bin needs a shell on Windows.
  shell: executable.endsWith('.cmd'),
})
if (result.error) throw result.error
process.exit(result.status ?? 1)
