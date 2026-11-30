import { test, describe } from 'node:test'
import assert from 'node:assert/strict'
import { addon, gc, wasm } from '../load.mjs'

async function collectUntil(condition) {
  for (let attempt = 0; attempt < 40 && !condition(); attempt++) {
    gc()
    await new Promise((resolve) => setImmediate(resolve))
  }
  return condition()
}

describe('Symbol', () => {
  test('create, describe, register', () => {
    const a = addon.makeSymbol('tag')
    const b = addon.makeSymbol('tag')
    assert.equal(typeof a, 'symbol')
    assert.notEqual(a, b)
    assert.equal(a.description, 'tag')
    assert.equal(addon.makeSymbol().description, undefined)
    assert.equal(addon.registeredSymbol('napi-zig.test'), Symbol.for('napi-zig.test'))
    assert.equal(addon.symbolDescription(Symbol('hello')), 'hello')
    assert.equal(addon.symbolDescription(Symbol()), null)
    assert.throws(() => addon.symbolDescription('hello'), { name: 'TypeError', message: /expected a symbol/ })
  })

  test('symbols as property keys', () => {
    const key = Symbol('counter')
    const object = {}
    assert.equal(addon.bumpSymbolCounter(object, key), 1)
    assert.equal(addon.bumpSymbolCounter(object, key), 2)
    assert.equal(object[key], 2)
    assert.deepEqual(Object.keys(object), [])
  })

  test('well-known symbols', () => {
    assert.equal(addon.isIterable([1, 2]), true)
    assert.equal(addon.isIterable('text'), true)
    assert.equal(addon.isIterable(new Map()), true)
    assert.equal(addon.isIterable({}), false)
    assert.equal(addon.isIterable(42), false)
    assert.equal(addon.isIterable(addon.fibonacci(3)), true)
  })
})

describe('WeakRef', () => {
  test('does not keep its target alive', async () => {
    ;(() => {
      addon.observe({ name: 'short-lived' })
    })()
    // Usually still there right away, and gone after a collection.
    if (wasm) {
      // emnapi's weak references are JS WeakRefs, and WeakRef.deref()
      // keeps its target alive at least until the current job is over (on
      // Node.js in practice until later): asking every round would keep
      // it alive. Collect first, then ask.
      await collectUntil(() => false)
      assert.equal(addon.observedName(), null, 'the target should be collected')
    } else {
      assert.ok(await collectUntil(() => addon.observedName() === null), 'the target should be collected')
    }
  })

  test('derefs to the live object', async () => {
    const target = { name: 'kept' }
    addon.observe(target)
    gc()
    await new Promise((resolve) => setImmediate(resolve))
    assert.equal(addon.observedName(), 'kept')
    target.name = 'renamed'
    assert.equal(addon.observedName(), 'renamed')
    assert.throws(() => addon.observe('a string'), { name: 'TypeError', message: /needs an object or a function/ })
  })
})

describe('ExternalString', () => {
  test('Latin-1 and UTF-16 content', () => {
    assert.equal(addon.latin1String(5, 0x61), 'aaaaa')
    assert.equal(addon.latin1String(3, 0xe9), 'ééé', 'bytes are Latin-1, not UTF-8')
    assert.equal(addon.latin1String(0, 0x61), '')
    assert.equal(addon.utf16String('héllo→', 2), 'héllo→héllo→')
    assert.equal(addon.utf16String('', 3), '')
    const big = addon.latin1String(1 << 20, 0x7a)
    assert.equal(big.length, 1 << 20)
    assert.equal(big.charCodeAt(12345), 0x7a)
  })

  test('memory is released: at once when copied, on collection when shared', async () => {
    await collectUntil(() => addon.externalBytesAlive() === 0)
    assert.equal(addon.externalBytesAlive(), 0)
    let big = addon.latin1String(4 << 20, 0x41)
    let wide = addon.utf16String('ab', 1 << 20)
    assert.equal(big.length + wide.length, (4 << 20) + (2 << 20))
    if (addon.externalStringsSupported()) {
      // The JS strings point at Zig's memory (4 MiB + 2 Mi code units).
      // (plus a few bytes of bookkeeping per string).
      const alive = addon.externalBytesAlive()
      assert.ok(alive >= (4 << 20) + (4 << 20) && alive < (8 << 20) + 1024, `alive: ${alive}`)
    } else {
      assert.equal(addon.externalBytesAlive(), 0, 'copied strings free their source immediately')
    }
    big = null
    wide = null
    assert.ok(await collectUntil(() => addon.externalBytesAlive() === 0), `still alive: ${addon.externalBytesAlive()}`)
  })
})
