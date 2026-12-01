// The application worker: loads the threaded WebAssembly example and
// exercises Async, ThreadsafeFunction and streams, then posts a report to
// the page.
/* global emnapi, emnapiCore */
importScripts('/node_modules/@emnapi/runtime/dist/emnapi.js', '/node_modules/@emnapi/core/dist/emnapi-core.js')

// The module imports nothing from WASI itself; emnapi only needs the object
// to hang wasi-threads on.
const wasi = {
  wasiImport: {},
  initialize(instance) {
    if (typeof instance.exports._initialize === 'function') instance.exports._initialize()
  },
}

async function main() {
  const bytes = await (await fetch('/addon/wasm-threads.wasm')).arrayBuffer()
  const memory = new WebAssembly.Memory({ initial: (32 << 20) / 65536, maximum: (1 << 30) / 65536, shared: true })
  const { napiModule } = await emnapiCore.instantiateNapiModule(bytes, {
    context: emnapi.getDefaultContext(),
    wasi,
    // Workers cannot start while their creator is busy, so keep a few ready:
    // two for the Async pool of the example, the rest for its own threads.
    reuseWorker: { size: 4, strict: true },
    onCreateWorker: () => new Worker('/tests/browser/threads-worker.js'),
    overwriteImports(imports) {
      imports.env.memory = memory
    },
  })
  const addon = napiModule.exports

  const report = { ok: true, isolated: self.crossOriginIsolated }
  report.sum = addon.sum(2, 3)
  report.fib = await addon.fibAsync(25)
  report.shout = await addon.shoutAsync('wasm ', 2)
  report.rejected = await addon.shoutAsync('x', 0).then(
    () => null,
    (err) => err.message,
  )
  report.concurrent = await Promise.all([5, 10, 15, 20].map((n) => addon.fibAsync(n)))

  const controller = new AbortController()
  const spinning = addon.spin(2 ** 40, controller.signal)
  setTimeout(() => controller.abort(), 20)
  report.aborted = await spinning.then(
    () => null,
    (err) => err.name,
  )

  report.pooled = await Promise.all(Array.from({ length: 8 }, () => addon.trackedSpin(100000)))
  report.peak = addon.peakConcurrency()

  report.countdown = await new Promise((resolve) => {
    const calls = []
    addon.countdown(2, (remaining, label) => {
      calls.push([remaining, label])
      if (remaining === 0) resolve(calls)
    })
  })

  // Eight jobs at once on a pool of two threads; with a Web Worker each
  // they would not even fit in the four workers this page allows.
  report.pooled_countdowns = await Promise.all(Array.from({ length: 8 }, () => new Promise((resolve) => {
    let calls = 0
    addon.countdownPooled(2, (remaining) => {
      calls++
      if (remaining === 0) resolve(calls)
    })
  })))
  report.pooled_threads = addon.pooledThreadCount()

  const upper = new Blob(['streams in a browser']).stream().pipeThrough(addon.upperStream())
  report.stream = await new Response(upper).text()

  // A concurrent duplex: the read waits on one pool thread for the write
  // on the other.
  const { readable, writable } = addon.loopback()
  const reader = readable.getReader()
  const writer = writable.getWriter()
  const first = reader.read()
  await writer.write('ping')
  const echoed = [(await first).value]
  const closing = writer.write('pong').then(() => writer.close())
  echoed.push((await reader.read()).value)
  await closing
  echoed.push((await reader.read()).done)
  report.loopback = echoed

  // Six duplexes whose reads wait without a thread, on a pool of two.
  const boxes = Array.from({ length: 6 }, () => addon.mailbox())
  const reads = boxes.map((box) => box.readable.getReader().read())
  for (let i = 0; i < 5000 && addon.mailboxesWaiting() < boxes.length; i++) await new Promise((resolve) => setTimeout(resolve, 1))
  report.mailboxes_parked = addon.mailboxesWaiting()
  report.fib_while_parked = await addon.fibAsync(20)
  await Promise.all(boxes.map((box, i) => {
    const writer = box.writable.getWriter()
    return writer.write(`m${i}`).then(() => writer.close())
  }))
  report.mailboxes = (await Promise.all(reads)).map((r) => r.value)

  // Six async iterators whose next() waits for a ring, without a thread.
  const bells = Array.from({ length: 6 }, () => new addon.Bell())
  const rings = bells.map((bell) => bell.rings(1).next())
  for (let i = 0; i < 5000 && addon.bellsWaiting() < bells.length; i++) await new Promise((resolve) => setTimeout(resolve, 1))
  report.bells_parked = addon.bellsWaiting()
  for (const bell of bells) bell.ring()
  report.bells = (await Promise.all(rings)).map((r) => r.value)

  // A ReadableStream made in Zig, pulling an iterator that waits for rings.
  const ringBase = addon.bellsWaiting()
  const bell = new addon.Bell()
  const ringReader = bell.ringStream(2).getReader()
  const firstRing = ringReader.read()
  for (let i = 0; i < 5000 && addon.bellsWaiting() < ringBase + 1; i++) await new Promise((resolve) => setTimeout(resolve, 1))
  bell.ring()
  const ringValues = [(await firstRing).value]
  bell.ring()
  for (let r = await ringReader.read(); !r.done; r = await ringReader.read()) ringValues.push(r.value)
  report.ring_stream = ringValues

  // Six Async tasks whose work returns .pending until the gate opens, and
  // one aborted while it waits - on the same pool of two threads.
  const gateController = new AbortController()
  const gated = Array.from({ length: 6 }, () => addon.gateWait())
  const abortedGate = addon.gateWait(gateController.signal)
  for (let i = 0; i < 5000 && addon.gateWaiting() < 7; i++) await new Promise((resolve) => setTimeout(resolve, 1))
  report.gate_parked = addon.gateWaiting()
  report.fib_while_gated = await addon.fibAsync(20)
  gateController.abort(new Error('closed'))
  report.gate_aborted = await abortedGate.then(
    () => null,
    (err) => err.message,
  )
  addon.gateSet(3)
  report.gate = await Promise.all(gated)
  return report
}

main().then(
  (report) => postMessage(report),
  (err) => postMessage({ ok: false, error: String((err && err.stack) || err) }),
)
