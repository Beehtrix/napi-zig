// The application worker of package-threads.html: imports the threaded
// package's browser entry - which sizes the shared memory from the module,
// starts its threads as module workers and instantiates on import - and
// exercises the pool, cancellation, a thread-safe function, a stream and
// Async tasks that wait without a thread.
const turn = () => new Promise((resolve) => setTimeout(resolve, 1))

async function main() {
  const { default: addon } = await import('/pkg/wasm32-wasi-threads/wasm-threads.wasm32-wasi-threads.browser.mjs')
  const report = { ok: true, isolated: self.crossOriginIsolated }
  report.sum = addon.sum(2, 3)
  report.fib = await addon.fibAsync(20)
  report.pooled = await Promise.all(Array.from({ length: 6 }, () => addon.trackedSpin(50000)))
  report.peak = addon.peakConcurrency()

  const controller = new AbortController()
  const spinning = addon.spin(2 ** 40, controller.signal)
  setTimeout(() => controller.abort(), 20)
  report.aborted = await spinning.then(
    () => null,
    (err) => err.name,
  )

  report.countdown = await new Promise((resolve) => {
    const calls = []
    addon.countdown(2, (remaining) => {
      calls.push(remaining)
      if (remaining === 0) resolve(calls)
    })
  })

  const upper = new Blob(['bundled']).stream().pipeThrough(addon.upperStream())
  report.stream = await new Response(upper).text()

  addon.gateSet(null)
  const gated = Array.from({ length: 4 }, () => addon.gateWait())
  for (let i = 0; i < 5000 && addon.gateWaiting() < 4; i++) await turn()
  report.gate_parked = addon.gateWaiting()
  addon.gateSet(8)
  report.gate = await Promise.all(gated)
  return report
}

main().then(
  (report) => postMessage(report),
  (err) => postMessage({ ok: false, error: String((err && err.stack) || err) }),
)
