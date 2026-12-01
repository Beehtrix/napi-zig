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

  test('an Invalid Date is refused with a RangeError (#22)', () => {
    const invalid = { name: 'RangeError', message: 'invalid date' }
    assert.throws(() => addon.unixSeconds(new Date(NaN)), invalid)
    assert.throws(() => addon.unixSeconds(new Date('not a date')), invalid)
    assert.throws(() => addon.addDays(new Date(NaN), 1), invalid)
    // The whole range of valid dates converts.
    assert.equal(addon.unixSeconds(new Date(8.64e15)), 8.64e12)
    assert.equal(addon.unixSeconds(new Date(-8.64e15)), -8.64e12)
    assert.equal(addon.unixSeconds(new Date(-1)), -1)
    // A time made in Zig beyond the range is an Invalid Date in JS.
    assert.ok(Number.isNaN(addon.addDays(new Date(8.64e15), 1).getTime()))
  })

  test('Record<string, T>', () => {
    assert.equal(addon.sumRecord({ a: 1, b: 2.5, 3: 4 }), 7.5)
    assert.equal(addon.sumRecord({}), 0)
    assert.deepEqual(addon.wordLengths(['zig', 'node', 'điện']), { zig: 3, node: 4, 'điện': 7 })
    assert.throws(() => addon.sumRecord({ a: 'x' }), TypeError)
    assert.throws(() => addon.sumRecord(null), { name: 'TypeError', message: /expected an object/ })
  })

  test('Record reads own enumerable string keys only (#16)', () => {
    const proto = { inherited: 100 }
    const scores = Object.create(proto)
    scores.own = 2
    Object.defineProperty(scores, 'hidden', { value: 1000, enumerable: false })
    scores[Symbol('skipped')] = 10000
    scores[7] = 3
    assert.equal(addon.sumRecord(scores), 5)
    // A key the prototype also has is read once, with the own value.
    const shadow = Object.create({ own: 100 })
    shadow.own = 1
    assert.equal(addon.sumRecord(shadow), 1)
    assert.equal(addon.sumRecord(Object.create({ a: 1 })), 0)
    // An inherited value that would not convert is never looked at.
    assert.equal(addon.sumRecord(Object.assign(Object.create({ bad: 'x' }), { good: 1 })), 1)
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
