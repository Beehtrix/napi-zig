import { test, describe } from 'node:test'
import assert from 'node:assert/strict'
import { addon, collectUntil, eventually, gc, runtime } from '../load.mjs'

const turns = (n) => new Promise((resolve) => setTimeout(resolve, n))

/// Rejects if `promise` takes longer than `ms`.
function within(promise, ms, what) {
  let timer
  const timeout = new Promise((_, reject) => {
    timer = setTimeout(() => reject(new Error(`${what} took longer than ${ms} ms`)), ms)
  })
  return Promise.race([promise, timeout]).finally(() => clearTimeout(timer))
}

/// napi-zig's live allocations once earlier tests' garbage is collected:
/// the count has stayed the same over a few collections.
async function quiet() {
  let last = -1
  for (let same = 0, round = 0; same < 5 && round < 500; round++) {
    gc()
    await turns(1)
    const now = addon.liveAllocations()
    same = now === last ? same + 1 : 0
    last = now
  }
  return last
}

/// Collects garbage until napi-zig's allocator is back to `before`. Bun
/// runs every file of a suite in one process, where other files' objects
/// may still be finalized meanwhile: there the count may only fall.
async function assertReleased(before) {
  const settled = () => runtime === 'bun' ? addon.liveAllocations() <= before : addon.liveAllocations() === before
  assert.ok(await collectUntil(settled, { timeoutMs: 10_000 }), `live allocations: ${addon.liveAllocations()}, before: ${before}`)
}

describe('napi.Latch', () => {
  test('waits resolve with the value it is set to, holding no thread meanwhile', async () => {
    const gate = new addon.Gate()
    assert.equal(gate.isOpen(), false)
    assert.equal(gate.current(), null)
    // More waits than pool threads: had they blocked one each, nothing
    // else could run on the pool.
    const waits = Array.from({ length: 32 }, () => gate.wait())
    assert.equal(await within(addon.fibAsync(15), 10_000, 'a task behind 32 waits'), 610)
    assert.equal(gate.open(7), true)
    assert.deepEqual(await Promise.all(waits), Array(32).fill(7))
    // The first value stays.
    assert.equal(gate.open(8), false)
    assert.equal(gate.current(), 7)
    assert.equal(gate.isOpen(), true)
    assert.equal(await gate.wait(), 7)
  })

  test('opened from another thread', async () => {
    const gate = new addon.Gate()
    const waits = Array.from({ length: 8 }, () => gate.wait())
    gate.openFromThread(42)
    assert.deepEqual(await Promise.all(waits), Array(8).fill(42))
  })

  test('a blocked thread waits for it, or times out', async () => {
    const gate = new addon.Gate()
    const blocked = gate.waitBlocking()
    await assert.rejects(gate.waitBlocking(1), { code: 'Timeout' })
    gate.open(3)
    assert.equal(await blocked, 3)
    assert.equal(await gate.waitBlocking(1), 3)
  })

  test('outlives the object while tasks wait, and is freed after', async () => {
    // (The first tasks make this env's pool of wakers, which it keeps.)
    await new addon.Gate().waitBlocking(0).catch(() => {})
    const before = await quiet()
    // (In a function of its own, so that nothing keeps the gate.)
    const waits = (() => {
      const gate = new addon.Gate()
      const waits = [gate.wait(), gate.wait(), gate.waitBlocking(5_000)]
      gate.openFromThread(1)
      return waits
    })()
    assert.deepEqual(await Promise.all(waits), [1, 1, 1])
    await assertReleased(before)
  })
})

describe('napi.Channel', () => {
  test('a producer thread to for await, in order, values copied', async () => {
    const seen = []
    for await (const tick of addon.ticks(20)) seen.push(tick)
    assert.deepEqual(seen, Array.from({ length: 20 }, (_, n) => ({ n, label: `p0 tick ${n}` })))
  })

  test('a full channel holds its producer back', async () => {
    addon.ticksSent()
    const it = addon.ticks(10, 3)
    let sent = 0
    await eventually(() => (sent += addon.ticksSent()) >= 3, 'three ticks sent')
    await turns(50)
    sent += addon.ticksSent()
    assert.equal(sent, 3, 'no more than the capacity before anything is read')
    const seen = []
    for await (const tick of it) seen.push(tick.n)
    assert.deepEqual(seen, [0, 1, 2, 3, 4, 5, 6, 7, 8, 9])
  })

  test('several producers: each in order, and the last one ends it', async () => {
    const seen = []
    for await (const tick of addon.ticks(50, 4, 3)) seen.push(tick)
    assert.equal(seen.length, 150)
    for (const p of [0, 1, 2]) {
      const mine = seen.filter((t) => t.label.startsWith(`p${p} `)).map((t) => t.n)
      assert.deepEqual(mine, Array.from({ length: 50 }, (_, i) => p * 50 + i))
    }
  })

  test('a reader that goes away stops the producers and frees the channel', async () => {
    // (Threaded wasm frees a finished detached thread's stack when it
    // starts the next thread: as many producers first.)
    for await (const _ of addon.ticks(1, 2, 2));
    const before = await quiet()
    await (async () => {
      // The producers block, the channel full; leaving the loop drops
      // the reader once it is collected, and their sends fail.
      for await (const tick of addon.ticks(1000, 2, 2)) if (tick.n === 1) break
    })()
    await assertReleased(before)
  })

  test('send, Full, sendLater waiting for room, close', async () => {
    const box = new addon.Mailbox(2)
    box.send('a')
    box.send('b')
    assert.throws(() => box.send('c'), { code: 'Full' })
    // Waits for room without a thread.
    let later = false
    const sent = box.sendLater('c').then(() => { later = true })
    await turns(20)
    assert.equal(later, false)
    const it = box.messages()
    assert.deepEqual(await it.next(), { value: 'a', done: false })
    await sent
    assert.equal(later, true)
    box.close()
    assert.equal(box.isClosed(), true)
    assert.throws(() => box.send('d'), { code: 'Closed' })
    const rest = []
    for await (const message of it) rest.push(message)
    assert.deepEqual(rest, ['b', 'c'])
    assert.throws(() => box.messages(), { code: 'AlreadyReceiving' })
  })

  test('read as a ReadableStream', async () => {
    const box = new addon.Mailbox(1)
    const reader = box.stream().getReader()
    const writes = Promise.all(['x', 'y', 'z'].map((m) => box.sendLater(m)))
    const got = []
    for (let i = 0; i < 3; i++) got.push((await reader.read()).value)
    await writes
    box.close()
    assert.deepEqual((await reader.read()).done, true)
    assert.deepEqual(got.sort(), ['x', 'y', 'z'])
  })

  test('read by a blocked pool thread', async () => {
    const box = new addon.Mailbox(2)
    const all = box.collect()
    const sends = []
    for (let i = 0; i < 10; i++) sends.push(box.sendLater(`m${i}`))
    await Promise.all(sends)
    box.close()
    const got = await all
    assert.deepEqual([...got].sort(), Array.from({ length: 10 }, (_, i) => `m${i}`).sort())
  })

  test('is freed once the mailbox and its reader are gone', async () => {
    const before = await quiet()
    await (async () => {
      const box = new addon.Mailbox(4)
      box.send('one')
      const it = box.messages()
      await it.next()
      box.send('two')
      box.send('three')
      // (Unread messages go with the channel.)
    })()
    await assertReleased(before)
  })
})
