import { test, describe } from 'node:test'
import assert from 'node:assert/strict'
import { createRequire } from 'node:module'
import { resolve } from 'node:path'
import { addon, gc } from '../load.mjs'

async function collectUntil(condition) {
  for (let attempt = 0; attempt < 40 && !condition(); attempt++) {
    gc()
    await new Promise((resolve) => setImmediate(resolve))
  }
  return condition()
}

describe('napi.External (1.8)', () => {
  test('an opaque handle to native state', () => {
    const cursor = addon.cursorOpen('zig')
    assert.equal(typeof cursor, 'object')
    assert.deepEqual(Object.keys(cursor), [])
    assert.equal(addon.cursorNext(cursor), 'z')
    assert.equal(addon.cursorNext(cursor), 'i')
    assert.equal(addon.cursorPosition(cursor), 2)
    assert.equal(addon.cursorNext(cursor), 'g')
    assert.equal(addon.cursorNext(cursor), null)
    assert.equal(addon.cursorPosition(null), null)
    assert.equal(addon.cursorSame(cursor), cursor)
  })

  test('externals of another type, and other values, are refused', () => {
    const tally = addon.tallyNew()
    assert.equal(addon.tallyAdd(tally, 2), 2)
    assert.equal(addon.tallyAdd(tally, 3), 5)
    assert.throws(() => addon.cursorNext(tally), { name: 'TypeError', message: 'expected an External(Cursor)' })
    assert.throws(() => addon.tallyAdd(addon.cursorOpen('x'), 1), { name: 'TypeError', message: 'expected an External(Tally)' })
    for (const value of [{}, 1, 'x', null, undefined]) {
      assert.throws(() => addon.cursorNext(value), TypeError)
    }
  })

  test('the native value is freed when the handle is collected', async () => {
    const before = addon.liveCursors()
    ;(() => {
      for (let i = 0; i < 10; i++) addon.cursorOpen('garbage')
    })()
    assert.ok(addon.liveCursors() >= before + 10)
    assert.ok(await collectUntil(() => addon.liveCursors() <= before), `live: ${addon.liveCursors()}`)
  })

  // 1.13 (#30): the same source built under another name is another addon,
  // with types of the very same names; neither accepts the other's handles.
  // (NAPI_ZIG_TWIN: set by the repository's build for the native suites.)
  const twinPath = process.env.NAPI_ZIG_TWIN
  test('another addon refuses the handles, even for a type of the same name', { skip: !twinPath && 'no twin build' }, () => {
    const twin = createRequire(import.meta.url)(resolve(twinPath))
    assert.notEqual(twin, addon)
    const ours = addon.cursorOpen('ab')
    const theirs = twin.cursorOpen('ab')
    assert.equal(addon.cursorNext(ours), 'a')
    assert.equal(twin.cursorNext(theirs), 'a')
    assert.throws(() => addon.cursorNext(theirs), { name: 'TypeError', message: 'expected an External(Cursor)' })
    assert.throws(() => twin.cursorNext(ours), { name: 'TypeError', message: 'expected an External(Cursor)' })
    assert.throws(() => addon.tallyAdd(twin.tallyNew(), 1), { name: 'TypeError', message: 'expected an External(Tally)' })
    // Untouched by the attempts.
    assert.equal(addon.cursorPosition(ours), 1)
    assert.equal(twin.cursorPosition(theirs), 1)
    // Iterators are tagged the same way: one addon's `next` refuses the
    // other's iterator.
    const ourNext = addon.fibonacci(3).next
    assert.throws(() => ourNext.call(twin.fibonacci(3)), { name: 'TypeError', message: /incompatible receiver/ })
    assert.deepEqual([...twin.fibonacci(3)], [...addon.fibonacci(3)])
  })
})
