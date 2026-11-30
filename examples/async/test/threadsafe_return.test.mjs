import { test, describe } from 'node:test'
import assert from 'node:assert/strict'
import { addon } from '../load.mjs'

describe('ThreadsafeFunction results (1.8)', () => {
  test('a thread waits for each answer', async () => {
    const seen = []
    const sum = await addon.sumAnswers(5, (i) => {
      seen.push(i)
      return i * 10
    })
    assert.equal(sum, 100)
    assert.deepEqual(seen, [0, 1, 2, 3, 4])
  })

  test('a returned promise is awaited', async () => {
    const sum = await addon.sumAnswers(3, (i) => new Promise((resolve) => setTimeout(() => resolve(i + 1), 5)))
    assert.equal(sum, 6)
    // A thenable too.
    assert.equal(await addon.sumAnswers(2, (i) => ({ then: (resolve) => resolve(i + 2) })), 5)
  })

  test('what the callback throws comes back as itself', async () => {
    class Custom extends TypeError {}
    const cause = new RangeError('the cause')
    const thrown = new Custom('the message', { cause })
    thrown.code = 'E_CUSTOM'
    const err = await addon.sumAnswers(3, (i) => {
      if (i === 1) throw thrown
      return i
    }).then(() => null, (e) => e)
    assert.equal(err, thrown)
    assert.ok(err instanceof Custom)
    assert.equal(err.cause, cause)
    for (const value of ['a string', 42, null, undefined, false, 7n, Symbol('marker'), { tag: 1 }]) {
      const settled = await addon.sumAnswers(1, () => { throw value }).then(
        (v) => ({ rejected: false, v }),
        (v) => ({ rejected: true, v }),
      )
      assert.deepEqual(settled, { rejected: true, v: value })
    }
  })

  test('a rejected promise rejects with its reason', async () => {
    const reason = new Error('nope')
    await assert.rejects(addon.sumAnswers(2, () => Promise.reject(reason)), (e) => e === reason)
  })

  test('an answer of the wrong type is a TypeError', async () => {
    await assert.rejects(addon.sumAnswers(1, () => 'not a number'), TypeError)
  })

  test('a wait can time out', async () => {
    assert.equal(await addon.askTimeout(5000, (n) => n + 1), 2)
    await assert.rejects(
      addon.askTimeout(20, () => new Promise((resolve) => setTimeout(() => resolve(1), 200))),
      { message: 'Timeout' },
    )
    // (The late answer lands on a call nobody waits for.)
    await new Promise((resolve) => setTimeout(resolve, 250))
  })

  test('waiting on the JS thread is refused', () => {
    assert.throws(() => addon.askOnJsThread(() => 1), { code: 'WouldDeadlock' })
  })

  test('a task polls for the answer without holding a thread', async () => {
    assert.equal(await addon.rewriteAsync('zig', (s) => s.toUpperCase()), 'ZIG')
    assert.equal(await addon.rewriteAsync('a', async (s) => s + 'b'), 'ab')
    const thrown = new Error('rewrite failed')
    await assert.rejects(addon.rewriteAsync('x', () => { throw thrown }), (e) => e === thrown)
    // Many at once, more than there are pool threads.
    const all = await Promise.all(Array.from({ length: 32 }, (_, i) =>
      addon.rewriteAsync(String(i), (s) => new Promise((resolve) => setTimeout(() => resolve(s + '!'), 10)))))
    assert.deepEqual(all, Array.from({ length: 32 }, (_, i) => `${i}!`))
  })

  test('errors cross threads as Error objects (err-first)', async () => {
    const ok = await new Promise((resolve) => addon.reportFrom(false, (err, n) => resolve([err, n])))
    assert.deepEqual(ok, [null, 7])
    const [err, n] = await new Promise((resolve) => addon.reportFrom(true, (e, value) => resolve([e, value])))
    assert.ok(err instanceof Error)
    assert.equal(err.message, 'DiskFull')
    assert.equal(err.code, 'DiskFull')
    assert.equal(n, 7)
  })

  test('a captured JS value crosses threads and comes back as itself', async () => {
    for (const value of [{ a: 1 }, 'text', 3, null, undefined, Symbol('s'), [1, 2]]) {
      const back = await new Promise((resolve) => addon.echoLater(value, resolve))
      assert.equal(back, value)
    }
  })
})

describe('spawnOnPool with a Waker (1.8)', () => {
  test('waiting jobs hold no pool thread', async () => {
    addon.setPoolGate(false)
    const before = addon.poolGateRuns()
    // More waiting jobs than pool threads; the pool still runs other work.
    const through = Array.from({ length: 12 }, (_, id) => new Promise((resolve) => {
      addon.waitAtPoolGate(id, (n, label) => resolve([n, label]))
    }))
    assert.equal(await addon.fibAsync(20), 6765)
    await new Promise((resolve) => setTimeout(resolve, 20))
    addon.setPoolGate(true)
    const results = await Promise.all(through)
    assert.deepEqual(results, Array.from({ length: 12 }, (_, id) => [id, 'through']))
    // Each job ran once to park and once more when woken (a job that ran
    // after the gate opened ran once).
    const runs = addon.poolGateRuns() - before
    assert.ok(runs >= 12 && runs <= 24, `runs: ${runs}`)
    addon.setPoolGate(false)
  })
})
