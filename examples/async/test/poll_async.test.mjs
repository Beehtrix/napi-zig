import { test, describe } from 'node:test'
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { fileURLToPath } from 'node:url'
import { addon, gc, runtime } from '../load.mjs'

const turn = () => new Promise((resolve) => setTimeout(resolve, 1))

/// Waits (generously) for something the thread pool will get to.
async function eventually(condition, what) {
  for (let attempt = 0; attempt < 5000 && !condition(); attempt++) await turn()
  assert.ok(condition(), what)
}

/// Starts `count` tasks waiting on latch `id` and waits until all of them
/// have returned `.pending` (none holds a pool thread any more).
async function parked(id, count, start = () => addon.latchWait(id)) {
  const before = addon.latchWaiting(id)
  const tasks = Array.from({ length: count }, (_, i) => start(i))
  await eventually(() => addon.latchWaiting(id) - before === count, `${count} tasks parked on latch ${id}, got ${addon.latchWaiting(id) - before}`)
  return tasks
}

describe('Async(T) with napi.Poll', () => {
  test('more waiting tasks than pool threads all progress', async () => {
    addon.latchReset(0)
    // Node.js runs 4 pool threads (the wasm build 4 too): with work that
    // blocked, the fifth task would never even start.
    const tasks = await parked(0, 32)
    assert.equal(await addon.fibAsync(15), 610, 'the pool is free while they wait')
    addon.latchOpen(0, 7)
    assert.deepEqual(await Promise.all(tasks), Array(32).fill(7))
    // Once to find the latch closed, once more after the wake.
    assert.equal(addon.latchRuns(0), 64)
  })

  test('woken from another thread', async () => {
    addon.latchReset(1)
    const tasks = await parked(1, 8)
    addon.latchOpenFromThread(1, 42)
    assert.deepEqual(await Promise.all(tasks), Array(8).fill(42))
  })

  test('a wake that comes before the run returns .pending is not lost', async () => {
    assert.equal(await addon.selfWakeAsync(1), 1)
    assert.equal(await addon.selfWakeAsync(50), 50)
    assert.deepEqual(await Promise.all(Array.from({ length: 16 }, () => addon.selfWakeAsync(20))), Array(16).fill(20))
    // The same with each wake from a thread of its own.
    assert.equal(await addon.threadWakeAsync(4), 4)
  })

  test('an open latch resolves at the first run', async () => {
    addon.latchReset(2)
    addon.latchOpen(2, 5)
    assert.equal(await addon.latchWait(2), 5)
    assert.equal(addon.latchRuns(2), 1)
  })

  test('arguments and results in the task arena, errors reject', async () => {
    addon.latchReset(2)
    const texts = await parked(2, 4, (i) => addon.latchText(2, `t${i}=`))
    addon.latchOpen(2, 9)
    assert.deepEqual(await Promise.all(texts), ['t0=9', 't1=9', 't2=9', 't3=9'])

    addon.latchReset(2)
    const failing = await parked(2, 3)
    addon.latchFail(2)
    for (const result of await Promise.allSettled(failing)) {
      assert.equal(result.status, 'rejected')
      assert.equal(result.reason.code, 'LatchFailed')
    }
    assert.throws(() => addon.latchWait(99), { code: 'NoSuchLatch' })
  })

  test('aborting parked tasks rejects them with the reason, without running them again', async () => {
    addon.latchReset(3)
    const controller = new AbortController()
    const tasks = await parked(3, 16, () => addon.latchWait(3, controller.signal))
    const runs = addon.latchRuns(3)
    const reason = new RangeError('too slow')
    controller.abort(reason)
    for (const result of await Promise.allSettled(tasks)) {
      assert.equal(result.status, 'rejected')
      assert.equal(result.reason, reason)
    }
    // Not even a wake runs them again.
    addon.latchOpen(3, 1)
    await turn()
    assert.equal(addon.latchRuns(3), runs)

    addon.latchReset(3)
    await assert.rejects(addon.latchWait(3, AbortSignal.abort()), { name: 'AbortError' })
    assert.equal(addon.latchRuns(3), 0, 'an aborted signal: never run')
    const [timed] = await parked(3, 1, () => addon.latchWait(3, AbortSignal.timeout(20)))
    await assert.rejects(timed, { name: 'TimeoutError' })
  })

  test('abort and wake at the same time settle each task once', async () => {
    for (let round = 0; round < 20; round++) {
      addon.latchReset(4)
      const controller = new AbortController()
      const tasks = await parked(4, 4, () => addon.latchWait(4, controller.signal))
      if (round % 2) addon.latchOpenFromThread(4, round)
      else addon.latchOpen(4, round)
      controller.abort()
      for (const result of await Promise.allSettled(tasks)) {
        if (result.status === 'fulfilled') assert.equal(result.value, round)
        else assert.equal(result.reason.name, 'AbortError')
      }
      // (The thread may open the latch only now: let it, before the reset.)
      assert.equal(await addon.latchWait(4), round)
    }
  })

  test('tasks nobody holds on to survive garbage collection', async () => {
    addon.latchReset(5)
    const settled = []
    await parked(5, 8, () => {
      addon.latchWait(5).then((value) => settled.push(value))
    })
    gc()
    await turn()
    gc()
    addon.latchOpen(5, 3)
    await eventually(() => settled.length === 8, `settled ${settled.length}`)
    assert.deepEqual(settled, Array(8).fill(3))
  })

  test('nothing leaks', async () => {
    const batch = async () => {
      addon.latchReset(6)
      const controller = new AbortController()
      const aborted = await parked(6, 8, () => addon.latchWait(6, controller.signal))
      controller.abort()
      await Promise.allSettled(aborted)
      addon.latchReset(6)
      const waiting = await parked(6, 16, (i) => (i % 2 ? addon.latchWait(6) : addon.latchText(6, 'x')))
      const woken = Array.from({ length: 8 }, () => addon.selfWakeAsync(10))
      addon.latchOpen(6, 1)
      await Promise.all([...waiting, ...woken])
    }
    // The fewest live blocks over a few turns: under emnapi, thread-safe
    // function calls from wasm threads allocate (through the module's
    // malloc) and free a little later.
    const settled = async () => {
      let fewest = addon.liveAllocations()
      for (let i = 0; i < 20; i++) {
        await turn()
        fewest = Math.min(fewest, addon.liveAllocations())
      }
      return fewest
    }
    // (The first rounds allocate what is reused afterwards: the wakers and,
    // on threaded wasm, the pool's threads - started on demand, so first
    // make it start all of them.)
    await Promise.all(Array.from({ length: 16 }, () => addon.fibAsync(20)))
    await batch()
    await batch()
    const baseline = await settled()
    for (let i = 0; i < 3; i++) {
      await batch()
      await eventually(() => addon.liveAllocations() <= baseline, `live allocations grew from ${baseline} to ${addon.liveAllocations()}`)
    }
  })

  test('in a worker thread, also when it is terminated while a task waits', async () => {
    const { Worker } = await import('node:worker_threads')
    const { addonPath, wasmLoaderPath } = await import('../load.mjs')
    const start = (code) => new Worker(
      `const { parentPort, workerData } = require('node:worker_threads')
       const addon = workerData.wasmLoaderPath ? require(workerData.wasmLoaderPath)(workerData.addonPath) : require(workerData.addonPath)
       ${code}`,
      { eval: true, workerData: { addonPath, wasmLoaderPath } },
    )
    const value = await new Promise((resolve, reject) => {
      const worker = start(`addon.latchReset(7)
        const task = addon.latchWait(7)
        const poll = setInterval(() => {
          if (addon.latchWaiting(7) === 1) {
            clearInterval(poll)
            addon.latchOpen(7, 11)
          }
        }, 1)
        task.then((value) => parentPort.postMessage(value))`)
      worker.once('message', (v) => worker.terminate().then(() => resolve(v), reject))
      worker.once('error', reject)
    })
    assert.equal(value, 11)
    // Terminated with a task parked: it goes with the worker.
    const worker = start(`addon.latchReset(7)
      addon.latchWait(7)
      const poll = setInterval(() => {
        if (addon.latchWaiting(7) === 1) {
          clearInterval(poll)
          parentPort.postMessage('parked')
        }
      }, 1)`)
    await new Promise((resolve, reject) => {
      worker.once('message', resolve)
      worker.once('error', reject)
    })
    await worker.terminate()
    // (A native build shares the latch with the worker, whose waker is
    // still registered: waking it now must be harmless.)
    addon.latchOpen(7, 1)
    addon.latchReset(7)
    assert.equal(await addon.fibAsync(10), 55)
  })

  test('with a pool of two threads, in a process of its own that exits by itself', { timeout: 60_000 }, () => {
    const script = fileURLToPath(new URL('./many_parked_tasks.mjs', import.meta.url))
    const args = runtime === 'deno' ? ['run', '--allow-all', script, '8'] : [script, '8']
    const result = spawnSync(process.execPath, args, {
      encoding: 'utf8',
      env: { ...process.env, UV_THREADPOOL_SIZE: '2' },
      timeout: 50_000,
    })
    assert.equal(result.status, 0, `${result.stdout}\n${result.stderr}`)
    const report = JSON.parse(result.stdout.trim().split('\n').pop())
    assert.equal(report.fibWhileParked, 6765)
    assert.deepEqual(report.opened, Array(8).fill(1))
    assert.deepEqual(report.texts, Array.from({ length: 8 }, (_, i) => `p${i}:2`))
    assert.deepEqual(report.aborted, Array(8).fill('AbortError'))
    assert.deepEqual(report.selfWoken, Array(8).fill(10))
    // A parked task kept the process alive until an unreferenced timer
    // opened its latch.
    assert.equal(report.keptAlive, 3)
  })
})
