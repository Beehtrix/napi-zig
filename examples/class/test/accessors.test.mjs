import { test, describe } from 'node:test'
import assert from 'node:assert/strict'
import { addon } from '../load.mjs'

const { Temperature } = addon

describe('computed properties', () => {
  test('getters and setters from napi_accessors', () => {
    const t = new Temperature(100)
    assert.equal(t.fahrenheit, 212)
    t.fahrenheit = 32
    assert.equal(t.celsius, 0)
    assert.equal(t.isFreezing, true)
    assert.deepEqual(Object.keys(Temperature.prototype), ['celsius', 'fahrenheit', 'isFreezing'])
  })

  test('setter errors throw, getter-only properties are read-only', () => {
    const t = new Temperature(20)
    assert.throws(() => { t.fahrenheit = -500 }, { code: 'BelowAbsoluteZero' })
    assert.throws(() => { t.fahrenheit = 'hot' }, TypeError)
    assert.equal(t.celsius, 20)
    assert.equal(Object.getOwnPropertyDescriptor(Temperature.prototype, 'isFreezing').set, undefined)
    assert.equal(typeof Temperature.prototype.getFahrenheit, 'undefined', 'private accessor functions are not methods')
  })

  test('returning *T yields the same JS object', () => {
    const t = new Temperature(1)
    assert.equal(t.warm(2), t)
    assert.equal(t.warm(1).warm(1).celsius, 5)
  })
})
