import { test } from 'node:test'
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { copyFileSync, mkdtempSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { addon, addonPath } from '../load.mjs'

test('the addon resolves Node-API at load time', () => {
  assert.equal(addon.bindingMode(), 'dynamic')
  assert.equal(addon.add(2, 3), 5)
})

test('Node-API is found in the expected place', () => {
  const expected = process.platform !== 'win32' ? 'global_scope' : addon.scansModules() ? 'module_scan' : 'executable'
  assert.equal(addon.hostSource(), expected)
})

test('hostInfo describes the running host', () => {
  const info = addon.hostInfo()
  const [major, minor, patch] = process.versions.node.split('.').map(Number)
  assert.deepEqual({ major: info.major, minor: info.minor, patch: info.patch }, { major, minor, patch })
  assert.equal(info.release, process.release.name)
  assert.equal(info.napiVersion, Number(process.versions.napi))
})

test('loads in a host executable that is not called node', { timeout: 60_000 }, () => {
  // What Electron does to an addon: the process that loads it has another
  // file name, so nothing can be bound to "node.exe" / "node".
  const dir = mkdtempSync(join(tmpdir(), 'napi-zig-host-'))
  try {
    const host = join(dir, process.platform === 'win32' ? 'my-electron.exe' : 'my-electron')
    copyFileSync(process.execPath, host)
    const script = `const a = require(${JSON.stringify(addonPath)}); console.log(JSON.stringify([a.bindingMode(), a.add(40, 2), a.hostInfo().major, a.hostSource()]))`
    const result = spawnSync(host, ['-e', script], { encoding: 'utf8' })
    assert.equal(result.status, 0, result.stderr)
    assert.deepEqual(JSON.parse(result.stdout), ['dynamic', 42, Number(process.versions.node.split('.')[0]), addon.hostSource()])
  } finally {
    rmSync(dir, { recursive: true, force: true })
  }
})
