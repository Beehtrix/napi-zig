import { test, describe } from 'node:test'
import assert from 'node:assert/strict'
import { addon } from '../load.mjs'

describe('binary data', () => {
  test('Buffer in, Buffer out', () => {
    const out = addon.xorBuffer(Buffer.from([1, 2, 3]), 0xff)
    assert.ok(Buffer.isBuffer(out))
    assert.deepEqual([...out], [254, 253, 252])
    assert.deepEqual([...addon.xorBuffer(new Uint8Array([0]), 7)], [7])
    assert.throws(() => addon.xorBuffer('abc', 1), TypeError)
  })

  test('buffers are zero-copy views', () => {
    const buf = Buffer.alloc(4)
    addon.fillBuffer(buf, 9)
    assert.deepEqual([...buf], [9, 9, 9, 9])
    addon.fillBuffer(Buffer.alloc(0), 1)
  })

  test('typed arrays', () => {
    assert.equal(addon.sumFloat64(new Float64Array([1.5, 2.5])), 4)
    assert.throws(() => addon.sumFloat64(new Float32Array(1)), { name: 'TypeError', message: /expected a Float64Array/ })
    const r = addon.range(4)
    assert.ok(r instanceof Uint32Array)
    assert.deepEqual([...r], [0, 1, 2, 3])
    assert.equal(addon.range(0).length, 0)
  })

  test('ArrayBuffer', () => {
    assert.equal(addon.arrayBufferLength(new ArrayBuffer(16)), 16)
    assert.throws(() => addon.arrayBufferLength(Buffer.alloc(1)), TypeError)
  })
})

describe('zero-copy buffers', () => {
  test('OwnedBuffer hands memory to JS', () => {
    const buf = addon.zeroCopyBuffer(1024, 7)
    assert.ok(Buffer.isBuffer(buf))
    assert.equal(buf.length, 1024)
    assert.ok(buf.every((byte) => byte === 7))
    buf[0] = 1
    assert.equal(buf[0], 1)
    assert.equal(addon.zeroCopyBuffer(0, 0).length, 0)
  })

  test('many external buffers can be created and collected', () => {
    for (let i = 0; i < 2000; i++) addon.zeroCopyBuffer(4096, i & 0xff)
  })
})
