// node handles.mjs --zig <path.node> --c <path.node> [--runtime bun]
//
// The memory one call takes to convert a large array (#36): each case runs
// in a fresh process, which builds its input, then calls the addon once;
// the line shows how much the process's peak resident memory grew during
// the call, per element. A converter that keeps every element's handle
// until the call returns grows with the length (V8: 8 bytes a handle on
// top of the data itself); one that opens a handle scope per chunk of
// elements stays flat. Run it with `zig build bench-handles`.
import { createRequire } from 'node:module'
import { parseArgs } from 'node:util'
import { existsSync } from 'node:fs'
import { resolve } from 'node:path'
import { spawnSync } from 'node:child_process'

const { values: options } = parseArgs({
  options: {
    zig: { type: 'string' },
    c: { type: 'string' },
    child: { type: 'string' },
    runtime: { type: 'string' },
  },
  allowPositionals: true,
})

// `sumArray`: doubles in (napi-zig copies them into the call's arena, 8
// bytes each). `makeArray`: doubles out (the result holds a number each).
const cases = ['sumArray', 'makeArray']
const sizes = [100_000, 1_000_000, 4_000_000]

if (options.child) {
  // One measurement: `--child <addon> <case> <length>`. The input is built
  // (and the call warmed up) first; the growth is the peak during the call
  // over the memory resident just before it.
  const [workload, length] = process.argv.slice(-2)
  const m = createRequire(import.meta.url)(resolve(options.child))
  const n = Number(length)
  const input = workload === 'sumArray' ? Array.from({ length: n }, (_, i) => i * 0.5) : n
  m[workload](workload === 'sumArray' ? [1, 2] : 2)
  globalThis.gc?.()
  const before = process.memoryUsage.rss()
  const result = m[workload](input)
  const peak = process.resourceUsage().maxRSS * 1024
  console.log(JSON.stringify({ bytes: Math.max(0, peak - before), result: typeof result }))
  process.exit(0)
}

const runtime = options.runtime ?? process.execPath
const implementations = [
  ['napi-zig', options.zig],
  ['C (Node-API)', options.c],
].filter(([, file]) => file && existsSync(file))

console.log(`Peak resident memory added by one call, bytes per element (${runtime === process.execPath ? `Node.js ${process.version}` : runtime})\n`)
console.log(`| Call | ${implementations.map(([label]) => sizes.map((n) => `${label}, ${n / 1e6}M`).join(' | ')).join(' | ')} |`)
console.log(`| --- | ${implementations.map(() => sizes.map(() => '---:').join(' | ')).join(' | ')} |`)
for (const workload of cases) {
  const cells = []
  for (const [, file] of implementations) {
    for (const n of sizes) {
      const run = spawnSync(runtime, ['--expose-gc', new URL(import.meta.url).pathname, '--child', resolve(file), workload, String(n)], { encoding: 'utf8' })
      if (run.status !== 0) {
        cells.push('error')
        console.error(run.stderr)
        continue
      }
      const { bytes } = JSON.parse(run.stdout.trim().split('\n').pop())
      cells.push((bytes / n).toFixed(1))
    }
  }
  console.log(`| \`${workload}\` | ${cells.join(' | ')} |`)
}
