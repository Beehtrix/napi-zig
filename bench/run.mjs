// node run.mjs --zig <path.node> --c <path.node> [--rs-dir <bench/rs>] [--json]
//
// Runs the same workloads through every implementation and prints
// operations per second (higher is better). Run it with `zig build bench`.
import { createRequire } from 'node:module'
import { parseArgs } from 'node:util'
import { existsSync } from 'node:fs'
import { resolve } from 'node:path'

const require = createRequire(import.meta.url)
const { values: paths } = parseArgs({
  options: { zig: { type: 'string' }, c: { type: 'string' }, 'rs-dir': { type: 'string' }, json: { type: 'boolean' } },
})

const js = {
  add: (a, b) => (a + b) | 0,
  greet: (name) => `Hello, ${name}!`,
  sumArray: (values) => {
    let total = 0
    for (let i = 0; i < values.length; i++) total += values[i]
    return total
  },
  sumBuffer: (buffer) => {
    let total = 0
    for (let i = 0; i < buffer.length; i++) total = (total + buffer[i]) >>> 0
    return total
  },
  midpoint: (a, b) => ({ x: (a.x + b.x) / 2, y: (a.y + b.y) / 2 }),
  fib: function fib(n) {
    return n < 2 ? n : fib(n - 1) + fib(n - 2)
  },
  Counter: class Counter {
    constructor(start) {
      this.value = start
    }
    inc() {
      this.value = (this.value + 1) | 0
      return this.value
    }
  },
}

const implementations = { 'plain JS': js }
for (const [label, key] of [['napi-zig', 'zig'], ['C (Node-API)', 'c']]) {
  if (paths[key] && existsSync(paths[key])) implementations[label] = require(resolve(paths[key]))
}
if (paths['rs-dir']) {
  // cargo names the library for the platform, not `.node`: load it directly.
  const file = { win32: 'bench_rs.dll', darwin: 'libbench_rs.dylib' }[process.platform] ?? 'libbench_rs.so'
  const library = resolve(paths['rs-dir'], 'target', 'release', file)
  if (existsSync(library)) {
    const module = { exports: {} }
    process.dlopen(module, library)
    implementations['napi-rs'] = module.exports
  }
}

const array = Array.from({ length: 1000 }, (_, i) => i * 0.5)
const smallBuffer = Buffer.alloc(64, 7)
const buffer = Buffer.alloc(64 * 1024, 7)
const pointA = { x: 1, y: 2 }
const pointB = { x: 3, y: 4 }

const workloads = [
  { name: 'add(1, 2)', note: 'call overhead', run: (m) => m.add(1, 2), expected: 3 },
  { name: "greet('napi-zig')", note: 'string in, string out', run: (m) => m.greet('napi-zig'), expected: 'Hello, napi-zig!' },
  { name: 'midpoint(a, b)', note: 'objects in, object out', run: (m) => m.midpoint(pointA, pointB).x, expected: 2 },
  { name: 'sumArray(1000 numbers)', note: 'array conversion', run: (m) => m.sumArray(array), expected: 249750 },
  { name: 'sumBuffer(64 B)', note: 'zero-copy binary data', run: (m) => m.sumBuffer(smallBuffer), expected: 7 * 64 },
  { name: 'sumBuffer(64 KiB)', note: 'a tight loop over bytes', run: (m) => m.sumBuffer(buffer), expected: 7 * 64 * 1024 },
  {
    name: 'sumBufferScalar(64 KiB)',
    note: 'the same loop without @Vector (napi-zig only)',
    only: 'napi-zig',
    run: (m) => m.sumBufferScalar(buffer),
    expected: 7 * 64 * 1024,
  },
  { name: 'fib(25)', note: 'CPU-bound', run: (m) => m.fib(25), expected: 75025 },
  {
    name: 'counter.inc()',
    note: 'method call on a class instance',
    setup: (m) => new m.Counter(0),
    run: (m, counter) => counter.inc() > 0,
    expected: true,
  },
]

function measure(fn) {
  // Calibrate the batch size, then take the best of several timed batches.
  let batch = 1
  for (;;) {
    const start = process.hrtime.bigint()
    for (let i = 0; i < batch; i++) fn()
    if (Number(process.hrtime.bigint() - start) > 20e6) break
    batch *= 2
  }
  let best = Infinity
  for (let round = 0; round < 7; round++) {
    const start = process.hrtime.bigint()
    for (let i = 0; i < batch; i++) fn()
    best = Math.min(best, Number(process.hrtime.bigint() - start) / batch)
  }
  return 1e9 / best
}

const results = []
for (const workload of workloads) {
  const row = { name: workload.name, note: workload.note, ops: {} }
  for (const [label, impl] of Object.entries(implementations)) {
    if (workload.only && workload.only !== label) continue
    const state = workload.setup?.(impl)
    const actual = workload.run(impl, state)
    if (actual !== workload.expected) throw new Error(`${label} ${workload.name}: got ${actual}, expected ${workload.expected}`)
    row.ops[label] = measure(() => workload.run(impl, state))
  }
  results.push(row)
}

if (paths.json) {
  console.log(JSON.stringify(results, null, 2))
} else {
  const labels = Object.keys(implementations)
  const format = (ops) => (ops >= 1e6 ? `${(ops / 1e6).toFixed(1)}M` : ops >= 1e3 ? `${(ops / 1e3).toFixed(1)}k` : ops.toFixed(0))
  console.log(`Node.js ${process.version}, ${process.platform}-${process.arch}; operations per second, higher is better\n`)
  console.log(`| Workload | ${labels.join(' | ')} |`)
  console.log(`| --- | ${labels.map(() => '---:').join(' | ')} |`)
  for (const row of results) {
    console.log(`| \`${row.name}\` - ${row.note} | ${labels.map((l) => (l in row.ops ? format(row.ops[l]) : '-')).join(' | ')} |`)
  }
}
