import { test, describe } from 'node:test'
import assert from 'node:assert/strict'
import { addon } from './load.mjs'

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

describe('Date, Record, Map', () => {
  test('Date', () => {
    const start = new Date('2026-01-30T00:00:00Z')
    const later = addon.addDays(start, 3)
    assert.ok(later instanceof Date)
    assert.equal(later.toISOString(), '2026-02-02T00:00:00.000Z')
    assert.equal(addon.unixSeconds(new Date(1500)), 1)
    assert.throws(() => addon.addDays('2026-01-30', 1), { name: 'TypeError', message: /expected a Date/ })
  })

  test('Record<string, T>', () => {
    assert.equal(addon.sumRecord({ a: 1, b: 2.5, 3: 4 }), 7.5)
    assert.equal(addon.sumRecord({}), 0)
    assert.deepEqual(addon.wordLengths(['zig', 'node', 'điện']), { zig: 3, node: 4, 'điện': 7 })
    assert.throws(() => addon.sumRecord({ a: 'x' }), TypeError)
    assert.throws(() => addon.sumRecord(null), { name: 'TypeError', message: /expected an object/ })
  })

  test('Map<K, V>', () => {
    const inverted = addon.invertMap(new Map([['one', 1], ['two', 2]]))
    assert.ok(inverted instanceof Map)
    assert.deepEqual([...inverted], [[1, 'one'], [2, 'two']])
    assert.equal(addon.invertMap(new Map()).size, 0)
    assert.throws(() => addon.invertMap({ one: 1 }), { name: 'TypeError', message: /expected a Map/ })
    assert.throws(() => addon.invertMap(new Map([[1, 1]])), TypeError)
  })
})

describe('Promise and Deferred', () => {
  test('Deferred settles a promise by hand', async () => {
    const promise = addon.resolvedWith(21)
    assert.ok(promise instanceof Promise)
    assert.equal(await promise, 21)
  })

  test('Promise parameters can be awaited from Zig', async () => {
    assert.equal(await addon.doubleLater(Promise.resolve(4)), 8)
    assert.equal(await addon.doubleLater(new Promise((resolve) => setTimeout(() => resolve(5), 5))), 10)
  })

  test('thenables and plain values are adopted', async () => {
    assert.equal(await addon.doubleLater({ then: (resolve) => resolve(6) }), 12)
    assert.equal(await addon.doubleLater(7), 14)
  })

  test('rejections and bad values propagate', async () => {
    const boom = new Error('boom')
    await assert.rejects(addon.doubleLater(Promise.reject(boom)), (err) => err === boom)
    await assert.rejects(addon.doubleLater(Promise.resolve('nope')), { name: 'TypeError', message: /expected number, got string/ })
  })
})
