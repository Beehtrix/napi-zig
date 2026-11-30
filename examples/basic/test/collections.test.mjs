import { test, describe } from 'node:test'
import assert from 'node:assert/strict'
import { addon } from '../load.mjs'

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
