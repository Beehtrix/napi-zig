// Runs the Electron example inside a real Electron, used by
// `zig build test-electron`:
//
//     node tests/electron.mjs <binding>=<path/to/electron.node>...
//
// once for each build of the example: `dynamic` (dynamic host binding),
// `import` (load-time import binding, POSIX) and `delay_load` (import
// binding as Windows builds it, delay-loaded from the executable - which
// in Electron is electron.exe; off Windows a testing build of the same
// code path). A bare path means `dynamic`.
//
// Electron is not a dependency of the repository (it is a large download):
// install it with `npm install --no-save electron` first. Without it this
// test is skipped - or fails, with NAPI_ZIG_REQUIRE_RUNTIME set (CI). On
// Linux a display is needed: `xvfb-run -a zig build test-electron`.
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { createRequire } from 'node:module'
import { resolve } from 'node:path'
import { fileURLToPath } from 'node:url'

const require = createRequire(import.meta.url)
const builds = process.argv.slice(2).map((arg) => {
  const match = /^(dynamic|import|delay_load)=(.*)$/.exec(arg)
  return match ? { binding: match[1], path: resolve(match[2]) } : { binding: 'dynamic', path: resolve(arg) }
})
if (builds.length === 0) builds.push({ binding: 'dynamic', path: fileURLToPath(new URL('../examples/electron/zig-out/electron.node', import.meta.url)) })
const main = fileURLToPath(new URL('../examples/electron/app/main.cjs', import.meta.url))

let electron = null
try {
  // In Node.js the `electron` package exports the path of its executable.
  electron = require('electron')
} catch {
  // not installed
}

const required = Boolean(process.env.NAPI_ZIG_REQUIRE_RUNTIME)
const skip = typeof electron === 'string' ? false : 'electron is not installed (npm install --no-save electron)'
if (skip && required) {
  console.error(`${skip}; NAPI_ZIG_REQUIRE_RUNTIME is set`)
  process.exit(1)
}

for (const { binding, path: addonPath } of builds) {
  test(`an addon with ${binding} binding works in Electron`, { skip, timeout: 120_000 }, () => {
    // --no-sandbox: CI containers run as root without user namespaces, where
    // Chromium's sandbox cannot start. The addon is loaded either way.
    const args = [...(process.platform === 'linux' ? ['--no-sandbox'] : []), main, addonPath]
    const env = { ...process.env, ELECTRON_ENABLE_LOGGING: '1' }
    delete env.ELECTRON_RUN_AS_NODE // would turn Electron into a plain Node.js
    const result = spawnSync(electron, args, { encoding: 'utf8', env })
    const output = `${result.stdout}\n${result.stderr}`
    assert.equal(result.status, 0, output)
    const line = result.stdout.split('\n').find((l) => l.startsWith('NAPI_ZIG_RESULT '))
    assert.ok(line, output)
    const report = JSON.parse(line.slice('NAPI_ZIG_RESULT '.length))

    // Every process type resolved Node-API from the host by itself. On
    // Windows a delay-loaded addon must find it in the executable:
    // electron.exe exports Node-API, there is no node.exe or node.dll.
    const expectedSource = process.platform !== 'win32'
      ? ['global_scope']
      : binding === 'dynamic' ? ['executable', 'node_dll', 'libnode_dll', 'module_scan'] : ['executable']
    for (const kind of ['main', 'renderer', 'utility']) {
      const seen = report[kind]
      assert.equal(seen.binding, binding, kind)
      assert.equal(seen.sum, 42, kind)
      assert.ok(expectedSource.includes(seen.hostSource), `${kind}: Node-API found in ${seen.hostSource}`)
      assert.ok(seen.node >= 18, `${kind}: embedded Node.js ${seen.node}`)
      assert.ok(seen.napiVersion >= 8, `${kind}: Node-API ${seen.napiVersion}`)
    }
    console.log(`electron ${report.electron} (${binding}): main=${report.main.hostSource} renderer=${report.renderer.hostSource} utility=${report.utility.hostSource}`)
  })
}
