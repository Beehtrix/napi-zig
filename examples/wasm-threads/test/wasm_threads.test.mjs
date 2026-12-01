import { test } from 'node:test'
import assert from 'node:assert/strict'
import { createRequire } from 'node:module'
import { addonPath as wasmPath } from '../load.mjs'

const require = createRequire(import.meta.url)

let load = null
try {
  require.resolve('@emnapi/core')
  require.resolve('@emnapi/wasi-threads')
  load = require('../load.cjs')
} catch {
  // emnapi is an optional dev dependency: `npm install` at the repository root.
}

const skip = load ? false : 'emnapi is not installed (npm install at the repository root)'

test('threaded wasm addon under emnapi', { skip, timeout: 120_000 }, async (t) => {
  process.removeAllListeners('warning') // node:wasi is flagged experimental
  const addon = load(wasmPath)

  await t.test('synchronous functions', () => {
    assert.equal(addon.sum(2, 3), 5)
    assert.equal(addon.greet('threads'), 'Hello, threads!')
  })

  await t.test('Async runs off the main thread', async () => {
    let ticks = 0
    const timer = setInterval(() => ticks++, 1)
    const result = await addon.fibAsync(30)
    clearInterval(timer)
    assert.equal(result, 832040)
    assert.ok(ticks > 0, 'the event loop keeps running while the wasm thread computes')
  })

  await t.test('Async arguments, allocation and errors', async () => {
    assert.equal(await addon.shoutAsync('héllo ', 2), 'HéLLO HéLLO ')
    await assert.rejects(addon.shoutAsync('x', 0), { message: 'NothingToShout' })
    assert.throws(() => addon.fibAsync('x'), TypeError)
  })

  await t.test('concurrent tasks', async () => {
    const inputs = [5, 10, 15, 20, 12, 8]
    const fib = (n) => (n < 2 ? n : fib(n - 1) + fib(n - 2))
    assert.deepEqual(await Promise.all(inputs.map((n) => addon.fibAsync(n))), inputs.map(fib))
  })

  await t.test('AbortSignal cancels a running task', async () => {
    assert.equal(await addon.spin(1000), 1000)
    const controller = new AbortController()
    const promise = addon.spin(2 ** 40, controller.signal)
    setTimeout(() => controller.abort(), 20)
    await assert.rejects(promise, { name: 'AbortError' })
    await assert.rejects(addon.spin(2 ** 40, AbortSignal.abort()), { name: 'AbortError' })
  })

  await t.test('tasks share a bounded pool', async () => {
    // The example sets napi_wasm_pool_size = 2: twelve tasks, never more
    // than two at a time.
    const results = await Promise.all(Array.from({ length: 12 }, () => addon.trackedSpin(200_000)))
    assert.deepEqual(results, Array(12).fill(200_000))
    assert.ok(addon.peakConcurrency() <= 2, `peak ${addon.peakConcurrency()}`)
  })

  await t.test('the pool runs tasks in parallel, and queued tasks can be cancelled', async () => {
    const controller = new AbortController()
    const promises = Array.from({ length: 8 }, () => addon.trackedSpin(2 ** 40, controller.signal))
    // Two never-ending tasks occupy both threads; six wait in the queue.
    for (let i = 0; i < 2000 && addon.runningCount() < 2; i++) await new Promise((resolve) => setTimeout(resolve, 5))
    assert.equal(addon.runningCount(), 2)
    controller.abort(new RangeError('enough'))
    const settled = await Promise.allSettled(promises)
    assert.ok(settled.every((r) => r.status === 'rejected' && r.reason instanceof RangeError))
    assert.equal(addon.peakConcurrency(), 2, 'the queued tasks never ran')
    // The pool is free again afterwards.
    assert.equal(await addon.trackedSpin(1000), 1000)
  })

  await t.test('ThreadsafeFunction called from std.Thread', async () => {
    const calls = []
    await new Promise((resolve) => {
      addon.countdown(3, (remaining, label) => {
        calls.push([remaining, label])
        if (remaining === 0) resolve()
      })
    })
    assert.deepEqual(calls, [[3, 'tick 3'], [2, 'tick 2'], [1, 'tick 1'], [0, 'done']])
  })

  await t.test('streams run their steps on the pool', async () => {
    const text = 'streams on wasm threads\n'.repeat(50)
    const chunks = []
    for await (const chunk of new Blob([text]).stream().pipeThrough(addon.upperStream())) chunks.push(chunk)
    assert.ok(chunks.every((chunk) => chunk instanceof Uint8Array))
    assert.equal(new TextDecoder().decode(Buffer.concat(chunks)), text.toUpperCase())
  })

  await t.test('a concurrent duplex reads and writes at the same time', async () => {
    const { readable, writable } = addon.loopback()
    const reader = readable.getReader()
    const writer = writable.getWriter()
    // The read waits on one pool thread until a write on the other
    // delivers; then a write waits for the slot until a read empties it.
    const first = reader.read()
    await writer.write('ping')
    assert.deepEqual(await first, { value: 'ping', done: false })
    await writer.write('a')
    const waiting = writer.write('b')
    assert.deepEqual(await reader.read(), { value: 'a', done: false })
    await waiting
    assert.deepEqual(await reader.read(), { value: 'b', done: false })
    await writer.close()
    assert.deepEqual(await reader.read(), { value: undefined, done: true })

    // Cancelling the readable wakes a read that is waiting.
    const other = addon.loopback()
    const pending = other.readable.getReader()
    const blocked = pending.read()
    await pending.cancel(new Error('stop'))
    assert.deepEqual(await blocked, { value: undefined, done: true })
    await assert.rejects(other.writable.getWriter().write('x'), /stop/)
  })

  await t.test('more waiting duplexes than pool threads (napi.Poll)', async () => {
    // Six reads wait at once on a pool of two threads: they return
    // .pending instead of blocking, so the pool stays free.
    const count = 6
    const boxes = Array.from({ length: count }, () => addon.mailbox())
    const readers = boxes.map((box) => box.readable.getReader())
    const writers = boxes.map((box) => box.writable.getWriter())
    const reads = readers.map((reader) => reader.read())
    for (let i = 0; i < 5000 && addon.mailboxesWaiting() < count; i++) await new Promise((resolve) => setTimeout(resolve, 1))
    assert.equal(addon.mailboxesWaiting(), count, 'every read is parked')
    assert.equal(await addon.fibAsync(20), 6765, 'the pool is free while they wait')
    await Promise.all(writers.map((writer, i) => writer.write(`m${i}`)))
    assert.deepEqual((await Promise.all(reads)).map((r) => r.value), boxes.map((_, i) => `m${i}`))
    // A write to a full slot waits too, until a read empties it.
    await writers[0].write('a')
    const waiting = writers[0].write('b')
    assert.deepEqual(await readers[0].read(), { value: 'a', done: false })
    await waiting
    assert.deepEqual(await readers[0].read(), { value: 'b', done: false })
    // close wakes a parked read, which ends; cancel ends one as well.
    const ending = readers[1].read()
    await writers[1].close()
    assert.deepEqual(await ending, { value: undefined, done: true })
    const cancelled = readers[2].read()
    await readers[2].cancel(new Error('stop'))
    assert.deepEqual(await cancelled, { value: undefined, done: true })
    await Promise.all(writers.filter((_, i) => i !== 1 && i !== 2).map((writer) => writer.close()))
    assert.equal(addon.mailboxesWaiting(), 0)
  })

  await t.test('async iterators that wait without a thread', async () => {
    // Six iterators whose next() waits for a ring, on a pool of two threads.
    const bells = Array.from({ length: 6 }, () => new addon.Bell())
    const iterators = bells.map((bell) => bell.rings(2))
    const firsts = iterators.map((it) => it.next())
    for (let i = 0; i < 5000 && addon.bellsWaiting() < bells.length; i++) await new Promise((resolve) => setTimeout(resolve, 1))
    assert.equal(addon.bellsWaiting(), bells.length, 'every read is parked')
    assert.equal(await addon.fibAsync(20), 6765, 'the pool is free while they wait')
    for (const bell of bells) bell.ring()
    assert.deepEqual((await Promise.all(firsts)).map((r) => r.value), bells.map(() => 1))
    // return() ends a parked step.
    const waiting = iterators[0].next()
    for (let i = 0; i < 5000 && addon.bellsWaiting() < 1; i++) await new Promise((resolve) => setTimeout(resolve, 1))
    await iterators[0].return()
    assert.deepEqual(await waiting, { value: undefined, done: true })
    for (const bell of bells.slice(1)) bell.ring()
    assert.deepEqual((await Promise.all(iterators.slice(1).map((it) => it.next()))).map((r) => r.value), bells.slice(1).map(() => 2))
    assert.ok((await Promise.all(iterators.slice(1).map((it) => it.next()))).every((r) => r.done))
  })

  await t.test('a ReadableStream made in Zig, whose pulls wait without a thread', async () => {
    const base = addon.bellsWaiting()
    const bell = new addon.Bell()
    const reader = bell.ringStream(3).getReader()
    const first = reader.read()
    for (let i = 0; i < 5000 && addon.bellsWaiting() < base + 1; i++) await new Promise((resolve) => setTimeout(resolve, 1))
    assert.equal(addon.bellsWaiting(), base + 1, 'the pull is parked')
    bell.ring()
    assert.deepEqual(await first, { value: 1, done: false })
    bell.ring()
    assert.deepEqual(await reader.read(), { value: 2, done: false })
    await reader.cancel()
    assert.deepEqual(await reader.read(), { value: undefined, done: true })
  })

  await t.test('Async tasks that wait without a thread', async () => {
    // Eight tasks whose work returns .pending until the gate opens, on a
    // pool of two threads; two more are aborted while they wait.
    const controller = new AbortController()
    const tasks = Array.from({ length: 8 }, () => addon.gateWait())
    const aborted = Array.from({ length: 2 }, () => addon.gateWait(controller.signal))
    for (let i = 0; i < 5000 && addon.gateWaiting() < 10; i++) await new Promise((resolve) => setTimeout(resolve, 1))
    assert.equal(addon.gateWaiting(), 10, 'every task is parked')
    assert.equal(await addon.fibAsync(20), 6765, 'the pool is free while they wait')
    const reason = new Error('stop')
    controller.abort(reason)
    for (const result of await Promise.allSettled(aborted)) assert.equal(result.reason, reason)
    addon.gateSet(4)
    assert.deepEqual(await Promise.all(tasks), Array(8).fill(4))
    assert.equal(await addon.gateWait(), 4, 'an open gate: ready at once')
    addon.gateSet(null)
  })

  await t.test('ThreadsafeFunction called from jobs on the pool', async () => {
    // Twelve jobs at once share the pool's two threads instead of starting
    // twelve threads of their own.
    const runs = await Promise.all(Array.from({ length: 12 }, (_, job) => new Promise((resolve) => {
      const calls = []
      addon.countdownPooled(2, (remaining, label) => {
        calls.push([remaining, label])
        if (remaining === 0) resolve({ job, calls })
      })
    })))
    for (const { calls } of runs) assert.deepEqual(calls, [[2, 'tick 2'], [1, 'tick 1'], [0, 'done']])
    assert.ok(addon.pooledThreadCount() >= 1 && addon.pooledThreadCount() <= 2, `ran on ${addon.pooledThreadCount()} threads`)
  })
})
