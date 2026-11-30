// Runs the Electron example inside a real Electron, used by
// `zig build test-electron`:
//
//     node tests/electron.mjs <path/to/electron.node>
//
// Electron is not a dependency of the repository (it is a large download):
// install it with `npm install --no-save electron` first. Without it this
// test is skipped. On Linux a display is needed: `xvfb-run -a zig build test-electron`.
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { createRequire } from 'node:module'
import { resolve } from 'node:path'
import { fileURLToPath } from 'node:url'

const require = createRequire(import.meta.url)
const addonPath = resolve(process.argv[2] ?? fileURLToPath(new URL('../examples/electron/zig-out/electron.node', import.meta.url)))
const main = fileURLToPath(new URL('../examples/electron/app/main.cjs', import.meta.url))

let electron = null
try {
  // In Node.js the `electron` package exports the path of its executable.
  electron = require('electron')
} catch {
  // not installed
}

const skip = typeof electron === 'string' ? false : 'electron is not installed (npm install --no-save electron)'

test('a dynamically bound addon works in Electron', { skip, timeout: 120_000 }, () => {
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

  // Every process type resolved Node-API from the host by itself...
  const expectedSource = process.platform === 'win32' ? ['executable', 'node_dll', 'libnode_dll', 'module_scan'] : ['global_scope']
  for (const kind of ['main', 'renderer', 'utility']) {
    const seen = report[kind]
    assert.equal(seen.bindingMode, 'dynamic', kind)
    assert.equal(seen.sum, 42, kind)
    assert.ok(expectedSource.includes(seen.hostSource), `${kind}: Node-API found in ${seen.hostSource}`)
    assert.ok(seen.node >= 18, `${kind}: embedded Node.js ${seen.node}`)
    assert.ok(seen.napiVersion >= 8, `${kind}: Node-API ${seen.napiVersion}`)
  }
  console.log(`electron ${report.electron}: main=${report.main.hostSource} renderer=${report.renderer.hostSource} utility=${report.utility.hostSource}`)
})
