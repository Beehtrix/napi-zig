import { test, describe } from 'node:test'
import assert from 'node:assert/strict'
import { addon, collectUntil, eventually, runtime } from '../load.mjs'

const { Inbox } = addon

describe('throw() on napi.AsyncIterator (1.12)', () => {
  test('without a throw hook the iteration ends, rejecting with the value itself', async () => {
    for (const value of [new TypeError('boom'), 'text', 42, undefined, null, 7n, Symbol('s'), { tag: 1 }]) {
      const it = addon.squares(5)
      assert.deepEqual(await it.next(), { value: 0, done: false })
      const settled = await it.throw(value).then(() => ({ rejected: false }), (reason) => ({ rejected: true, reason }))
      assert.ok(settled.rejected)
      assert.equal(settled.reason, value)
      assert.deepEqual(await it.next(), { value: undefined, done: true })
    }
    // Once over, throw() still rejects with the value.
    const done = addon.squares(0)
    await done.next()
    await assert.rejects(done.throw('late'), (reason) => reason === 'late')
  })

  test('a throw hook gets the value (napi.Captured): an item, or the value back', async () => {
    const it = addon.retrying(3)
    assert.deepEqual(await it.next(), { value: 0, done: false })
    assert.deepEqual(await it.next(), { value: 1, done: false })
    assert.deepEqual(await it.throw(new Error('once')), { value: 0, done: false })
    assert.deepEqual(await it.next(), { value: 1, done: false })
    assert.deepEqual(await it.throw('twice'), { value: 0, done: false })
    const third = new Error('third')
    await assert.rejects(it.throw(third), (reason) => reason === third)
    assert.deepEqual(await it.next(), { value: undefined, done: true })
  })

  test('throw() waits for the next() before it', async () => {
    const it = addon.retrying(5)
    const [first, thrown, after] = await Promise.all([it.next(), it.throw('x'), it.next()])
    assert.deepEqual([first, thrown, after], [{ value: 0, done: false }, { value: 0, done: false }, { value: 1, done: false }])
  })

  test('return(value) resolves with the value', async () => {
    assert.deepEqual(await addon.squares(3).return('bye'), { value: 'bye', done: true })
    assert.deepEqual(await addon.squares(3).return(), { value: undefined, done: true })
  })
})

describe('async generator classes (napi_iterator = .async)', () => {
  test('the prototype inherits %AsyncIteratorPrototype% (1.13)', () => {
    const asyncIteratorPrototype = Object.getPrototypeOf(Object.getPrototypeOf(Object.getPrototypeOf((async function* () {})())))
    // (Found through a ReadableStream's async iterator, which every runtime
    // the suite runs in has.)
    assert.equal(typeof ReadableStream.prototype[Symbol.asyncIterator], 'function')
    assert.equal(Object.getPrototypeOf(Inbox.prototype), asyncIteratorPrototype)
    const inbox = new Inbox()
    assert.ok(asyncIteratorPrototype.isPrototypeOf(inbox))
    // Its own [Symbol.asyncIterator] still answers `this`.
    assert.equal(inbox[Symbol.asyncIterator](), inbox)
    inbox.end()
  })

  test('instances are async iterators', async () => {
    const inbox = new Inbox()
    assert.equal(inbox[Symbol.asyncIterator](), inbox)
    inbox.push('a')
    inbox.push('b')
    const promise = inbox.next()
    assert.ok(promise instanceof Promise)
    assert.deepEqual(await promise, { value: 'a', done: false })
    // Ended while the loop waits for a third message.
    const ending = eventually(() => inbox.parked(), 'a parked step').then(() => inbox.end())
    const seen = []
    for await (const message of inbox) seen.push(message)
    await ending
    assert.deepEqual(seen, ['b'])
    assert.deepEqual(await inbox.next(), { value: undefined, done: true })
  })

  test('next(value) passes the value to the hook; a bad one throws at once', async () => {
    const inbox = new Inbox()
    inbox.push('x')
    assert.throws(() => inbox.next(42), TypeError)
    assert.equal(inbox.steps(), 0, 'nothing ran')
    assert.deepEqual(await inbox.next('> '), { value: '> x', done: false })
  })

  test('a step waits without a thread until woken (napi.Poll)', async () => {
    const inboxes = Array.from({ length: 16 }, () => new Inbox())
    const pending = inboxes.map((inbox) => inbox.next())
    // All 16 parked at once: more than there are pool threads.
    await eventually(() => inboxes.every((inbox) => inbox.parked()), 'every step parked')
    inboxes.forEach((inbox, i) => inbox.push(`m${i}`))
    const results = await Promise.all(pending)
    assert.deepEqual(results.map((r) => r.value), inboxes.map((_, i) => `m${i}`))
  })

  test('requests are answered in order, one step at a time', async () => {
    const inbox = new Inbox(1)
    const answers = Promise.all([inbox.next(), inbox.throw(new Error('survived')), inbox.next('#'), inbox.return(), inbox.next()])
    await eventually(() => inbox.parked(), 'the first next() parked')
    inbox.push('1')
    // Steps: next (parked), next (woken), throw, next('#') (parked).
    await eventually(() => inbox.steps() >= 4 && inbox.parked(), "next('#') parked")
    inbox.push('2')
    inbox.push('unread')
    assert.deepEqual(await answers, [
      { value: '1', done: false },
      { value: 'recovered', done: false },
      { value: '#2', done: false },
      { value: 1, done: true },
      { value: undefined, done: true },
    ])
  })

  test('return(value) runs the ret hook once', async () => {
    const inbox = new Inbox()
    inbox.push('a')
    inbox.push('b')
    assert.deepEqual(await inbox.return('why'), { value: 2, done: true })
    assert.deepEqual(await new Inbox().return('quiet'), { value: undefined, done: true })
    const steps = inbox.steps()
    // Over: the hooks are not called again.
    assert.deepEqual(await inbox.return('again'), { value: 'again', done: true })
    assert.deepEqual(await inbox.next(), { value: undefined, done: true })
    assert.equal(inbox.steps(), steps)
    assert.throws(() => inbox.return(1), TypeError, 'the argument is still checked')
    // The value is the instance's: the end of the iteration does not
    // release it (from 1.15 an AsyncIterator's own value is released
    // then, not a class instance's), and its methods still work.
    const ended = new Inbox()
    ended.push('x')
    assert.deepEqual(await ended.return(), { value: 1, done: true })
    ended.push('still usable')
    ended.end()
    assert.equal(ended.steps(), 1)
  })

  test('throw(): the hook survives it, or the iteration ends rejecting with the value', async () => {
    const tolerant = new Inbox(1)
    assert.deepEqual(await tolerant.throw(new Error('a')), { value: 'recovered', done: false })
    const second = new Error('b')
    await assert.rejects(tolerant.throw(second), (reason) => reason === second)
    assert.deepEqual(await tolerant.next(), { value: undefined, done: true })
    for (const value of ['boom', 42, null, undefined, false, 7n, Symbol('marker'), [1, 2], new TypeError('t')]) {
      const inbox = new Inbox()
      const settled = await inbox.throw(value).then(() => ({ rejected: false }), (reason) => ({ rejected: true, reason }))
      assert.ok(settled.rejected, String(value))
      assert.equal(settled.reason, value)
    }
  })

  test('an error from next ends the iteration', async () => {
    const inbox = new Inbox()
    inbox.push('fail')
    inbox.push('never')
    await assert.rejects(inbox.next(), { code: 'BadMessage' })
    assert.deepEqual(await inbox.next(), { value: undefined, done: true })
  })

  test('return() while a step waits: it answers once the step is over', async () => {
    const inbox = new Inbox()
    const waiting = inbox.next()
    const ended = inbox.return()
    await eventually(() => inbox.parked(), 'the step parked')
    inbox.push('late')
    assert.deepEqual(await waiting, { value: 'late', done: false })
    assert.deepEqual(await ended, { value: 0, done: true })
  })

  test('a foreign receiver is rejected', async () => {
    const { next } = new Inbox()
    assert.throws(() => next.call({}), TypeError)
    assert.throws(() => Inbox.prototype.throw.call(addon.squares(1), 1), TypeError)
  })

  test('instances are collected, also with a step that was waiting', async () => {
    if (runtime === 'bun') return // (Bun collects on its own schedule)
    await collectUntil(() => addon.liveInboxes() === 0)
    const before = addon.liveInboxes()
    await (async () => {
      for (let i = 0; i < 10; i++) {
        const inbox = new Inbox()
        const answer = inbox.next()
        inbox.push('x')
        await answer
      }
      for (let i = 0; i < 10; i++) new Inbox()
    })()
    assert.ok(await collectUntil(() => addon.liveInboxes() <= before, { timeoutMs: 10_000 }), `live=${addon.liveInboxes()} before=${before}`)
  })
})
