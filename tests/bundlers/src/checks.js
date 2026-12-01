// What every app checks, whichever bundler built it: calls into the
// single-threaded addon (examples/wasm), and into the threaded one
// (examples/wasm-threads) including Async tasks on its thread pool and a
// thread-safe function. The result goes to the page as window.__result,
// which tests/bundlers/run.mjs waits for.

export function checkSingle(addon, another) {
  let thrown = null
  try {
    addon.greet('')
  } catch (err) {
    thrown = err.code
  }
  return {
    ok: true,
    sum: addon.sum(2, 3),
    greet: addon.greet('bundler'),
    counter: new addon.Counter(41).inc(),
    thrown,
    another: another.sum(3, 4),
    separate: another !== addon,
  }
}

export async function checkThreads(addon) {
  const countdown = await new Promise((resolve) => {
    const calls = []
    addon.countdown(2, (remaining) => {
      calls.push(remaining)
      if (remaining === 0) resolve(calls)
    })
  })
  return {
    ok: true,
    isolated: self.crossOriginIsolated,
    sum: addon.sum(2, 3),
    fib: await addon.fibAsync(20),
    pooled: await Promise.all(Array.from({ length: 4 }, () => addon.trackedSpin(20000))),
    countdown,
  }
}

/** On the page: `run()`'s report, or the error it threw, as window.__result. */
export function report(run) {
  window.__result = null
  Promise.resolve()
    .then(run)
    .then(
      (result) => (window.__result = result),
      (err) => (window.__result = { ok: false, error: String((err && err.stack) || err) }),
    )
}

/** In a worker: the same, posted to the page. */
export function post(run) {
  Promise.resolve()
    .then(run)
    .then(
      (result) => postMessage(result),
      (err) => postMessage({ ok: false, error: String((err && err.stack) || err) }),
    )
}
