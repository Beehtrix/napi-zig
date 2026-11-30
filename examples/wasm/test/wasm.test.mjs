import { test } from 'node:test'
import assert from 'node:assert/strict'
import { createRequire } from 'node:module'
import { addonPath as wasmPath } from '../load.mjs'

const require = createRequire(import.meta.url)

let load = null
try {
  require.resolve('@emnapi/core')
  load = require('../load.cjs')
} catch {
  // emnapi is an optional dev dependency: `npm install` at the repository root.
}

const skip = load ? false : 'emnapi is not installed (npm install at the repository root)'

test('wasm addon under emnapi', { skip }, async (t) => {
  process.removeAllListeners('warning') // node:wasi is flagged experimental
  const addon = load(wasmPath)

  await t.test('functions, strings, structs', () => {
    assert.equal(addon.sum(2, 3), 5)
    assert.equal(addon.greet('wasm'), 'Hello, wasm!')
    assert.deepEqual(addon.midpoint({ x: 0, y: 0 }, { x: 2, y: 4 }), { x: 1, y: 2 })
  })

  await t.test('errors', () => {
    assert.throws(() => addon.greet(''), { code: 'EmptyName' })
    assert.throws(() => addon.sum('1', 2), { name: 'TypeError', message: /expected number, got string/ })
  })

  await t.test('callbacks and buffers', () => {
    assert.deepEqual(addon.mapInts([1, 2, 3], (v) => v * 2), [2, 4, 6])
    assert.deepEqual([...addon.reverse(Buffer.from([1, 2, 3]))], [3, 2, 1])
    const scaled = addon.scale(new Float64Array([1, 2.5, -4]), 2)
    assert.ok(scaled instanceof Float64Array)
    assert.deepEqual([...scaled], [2, 5, -8])
  })

  await t.test('classes', () => {
    const counter = new addon.Counter(41)
    assert.equal(counter.inc(), 42)
    assert.equal(counter.value, 42)
    counter.value = 1
    assert.equal(counter.inc(), 2)
    assert.ok(counter instanceof addon.Counter)
  })
})
