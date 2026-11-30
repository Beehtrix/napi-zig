import { test } from 'node:test'
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { copyFileSync, mkdtempSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { addon, addonPath, runtime, wasm, wasmLoaderPath } from '../load.mjs'

test('the binding mode matches the platform', () => {
  const binding = addon.hostBinding()
  assert.ok(['import', 'delay_load', 'dynamic'].includes(binding), binding)
  // A wasm build imports Node-API from emnapi's global scope on every OS.
  const native_win32 = process.platform === 'win32' && !wasm
  // Windows binds imports by DLL name, so native import binding is delay-loaded there.
  if (native_win32) assert.notEqual(binding, 'import')
  const expected = !native_win32 ? ['global_scope'] : ['executable', 'node_dll', 'libnode_dll']
  assert.ok(expected.includes(addon.hostSource()), addon.hostSource())
})

test('loads in a host executable that is not called node', { timeout: 120_000 }, () => {
  // An import-bound addon on Windows used to name `node.exe`, which bun.exe,
  // deno.exe or a renamed node.exe are not; whatever the binding, the
  // addon must find Node-API in the process that loads it.
  const dir = mkdtempSync(join(tmpdir(), 'napi-zig-host-'))
  try {
    const host = join(dir, process.platform === 'win32' ? 'renamed-host.exe' : 'renamed-host')
    copyFileSync(process.execPath, host)
    const load = runtime === 'deno'
      ? `(await import('node:module')).createRequire(import.meta.url)`
      : 'require'
    // (A wasm build goes through its loader, which the renamed host runs.)
    const loaded = wasmLoaderPath
      ? `${load}(${JSON.stringify(wasmLoaderPath)})(${JSON.stringify(addonPath)})`
      : `${load}(${JSON.stringify(addonPath)})`
    const script = `const a = ${loaded}; console.log(JSON.stringify([a.sum(40, 2), a.hostBinding(), a.hostSource()]))`
    const result = spawnSync(host, runtime === 'deno' ? ['eval', script] : ['-e', script], { encoding: 'utf8' })
    assert.equal(result.status, 0, result.stderr)
    assert.deepEqual(JSON.parse(result.stdout), [42, addon.hostBinding(), addon.hostSource()])
  } finally {
    // Windows can keep the just-exited executable locked for a moment
    // (EBUSY); retry, and leave the temporary copy behind rather than fail
    // a test whose assertions already passed.
    try {
      rmSync(dir, { recursive: true, force: true, maxRetries: 10, retryDelay: 100 })
    } catch (err) {
      if (err?.code !== 'EBUSY' && err?.code !== 'EPERM') throw err
    }
  }
})
