// node table.mjs <results.json>... [--readme README.md]
//
// Turns the `--json` output of run.mjs into the Markdown tables of
// README.md. Several files from the same runtime (repeated runs) are
// merged: each cell is the median of the runs' medians, with the best batch
// of any run in parentheses, and how far the runs' medians stray from it is
// reported per runtime. With `--readme`, the tables replace what is between
// the `<!-- results:<runtime> -->` and `<!-- /results:<runtime> -->`
// markers (runtime: `node` or `bun`); otherwise they are printed.
import { readFileSync, writeFileSync } from 'node:fs'
import { parseArgs } from 'node:util'

const { values: options, positionals: files } = parseArgs({
  options: { readme: { type: 'string' } },
  allowPositionals: true,
})
if (files.length === 0) {
  console.error('usage: node table.mjs <results.json>... [--readme README.md]')
  process.exit(2)
}

const runs = files.map((file) => JSON.parse(readFileSync(file, 'utf8')))
const byRuntime = new Map()
for (const run of runs) {
  const key = run.meta.runtime.startsWith('Bun') ? 'bun' : 'node'
  if (!byRuntime.has(key)) byRuntime.set(key, [])
  byRuntime.get(key).push(run)
}

const median = (values) => {
  const sorted = [...values].sort((a, b) => a - b)
  const mid = sorted.length >> 1
  return sorted.length % 2 ? sorted[mid] : (sorted[mid - 1] + sorted[mid]) / 2
}
const format = (ops) =>
  ops >= 1e9 ? `${(ops / 1e9).toFixed(2)}G` : ops >= 1e6 ? `${(ops / 1e6).toFixed(1)}M` : ops >= 1e3 ? `${(ops / 1e3).toFixed(1)}k` : ops.toFixed(0)

function table(group) {
  const meta = group[0].meta
  const labels = [...new Set(group.flatMap((run) => run.meta.implementations))]
  const lines = []
  const versions = [`${meta.runtime}`, `Zig ${meta.zig}`]
  if (meta.napiRs) versions.push(`napi-rs ${meta.napiRs}${meta.rustc ? ` (rustc ${meta.rustc})` : ''}`)
  lines.push(`${versions.join(', ')}; ${meta.platform}, ${meta.cpu}, ${meta.cores} cores, ${meta.memoryGiB} GiB; ${meta.date}.`)
  lines.push(
    `Operations per second, higher is better: the median of ${group.length} run${group.length > 1 ? 's' : ''}` +
      ` (each the median of ${meta.batches} batches of ~${meta.batchMs} ms after a warm-up), best batch in parentheses.`,
  )
  const spreads = []
  lines.push('')
  lines.push(`| Workload | ${labels.join(' | ')} |`)
  lines.push(`| --- | ${labels.map(() => '---:').join(' | ')} |`)
  for (const [index, row] of group[0].results.entries()) {
    if (row.group) lines.push(`| **${row.group}** |${labels.map(() => ' |').join('')}`)
    const cells = labels.map((label) => {
      const results = group.map((run) => run.results[index]?.results[label]).filter((r) => r && !r.error)
      if (results.length === 0) return group.some((run) => run.results[index]?.results[label]?.error) ? 'error' : '-'
      const medians = results.map((r) => r.median)
      const merged = median(medians)
      if (medians.length > 1) spreads.push(median(medians.map((m) => Math.abs(m - merged) / merged)))
      return `${format(merged)} (${format(Math.max(...results.map((r) => r.best)))})`
    })
    lines.push(`| \`${row.name}\` - ${row.note} | ${cells.join(' | ')} |`)
  }
  if (spreads.length > 0) {
    const sorted = spreads.sort((a, b) => a - b)
    lines.push('')
    lines.push(
      `Run-to-run noise: a run's median is typically ${Math.round(100 * median(sorted))}% away from the merged one` +
        ` (the median over cells of the median deviation; ${Math.round(100 * sorted[Math.floor(sorted.length * 0.9)])}% at the 90th percentile).`,
    )
  }
  return lines.join('\n')
}

if (options.readme) {
  let readme = readFileSync(options.readme, 'utf8')
  for (const [key, group] of byRuntime) {
    const begin = `<!-- results:${key} -->`
    const end = `<!-- /results:${key} -->`
    const start = readme.indexOf(begin)
    const stop = readme.indexOf(end)
    if (start < 0 || stop < start) throw new Error(`${options.readme} has no ${begin} ... ${end} section`)
    readme = `${readme.slice(0, start + begin.length)}\n${table(group)}\n${readme.slice(stop)}`
  }
  writeFileSync(options.readme, readme)
} else {
  for (const group of byRuntime.values()) console.log(`${table(group)}\n`)
}
