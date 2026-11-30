// Runs napi-rs's copied test files against the napi-zig compatibility addon
// and reports, per file, how many tests pass, fail on a known napi-zig gap,
// are not applicable, or are not ported yet (see harness/manifest.mjs).
//
//     node harness/run.mjs [--markdown] [--only=<file>...] <addon.node>
//
// Each file runs in its own Node.js process (`--expose-gc`, the hooks of
// register.mjs, TypeScript through Node.js's built-in type stripping), with
// NAPI_ZIG_ADDON pointing `index.cjs` at the addon. The exit code is non-zero
// if a test expected to pass fails, a test expected to fail passes (update
// the manifest), or a file does not complete.
import { spawnSync } from 'node:child_process'
import { copyFileSync, mkdtempSync, readFileSync, readdirSync, rmSync, existsSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'
import { manifest } from './manifest.mjs'

const here = fileURLToPath(new URL('.', import.meta.url))
const testsDir = join(here, '..', '__tests__')
const args = process.argv.slice(2)
const markdown = args.includes('--markdown')
const verbose = args.includes('--verbose')
const only = args.filter((a) => a.startsWith('--only=')).map((a) => a.slice('--only='.length))
const addon = args.find((a) => !a.startsWith('--'))
if (!addon) {
  console.error('usage: node harness/run.mjs [--markdown] [--verbose] [--only=<file>...] <addon.node>')
  process.exit(2)
}

// The copied files are TypeScript, run through Node.js's type stripping.
const [major, minor] = process.versions.node.split('.').map(Number)
if (major < 22 || (major === 22 && minor < 6)) {
  console.log(`Node.js ${process.versions.node} cannot strip TypeScript types (22.6 or later needed); skipping the napi-rs compatibility suite`)
  process.exit(0)
}

const files = readdirSync(testsDir)
  .filter((name) => /\.spec\.(ts|mjs|js)$/.test(name))
  .filter((name) => only.length === 0 || only.includes(name))
  .sort()

const scratch = mkdtempSync(join(tmpdir(), 'napi-rs-compat-'))
// Some files find the loaded addon by napi-rs's file name
// (`example.<platform>.node`), so the tests load a copy named that way.
const loaded = join(scratch, 'example.napi-zig.node')
copyFileSync(resolve(addon), loaded)
const rows = []
let ok = true
for (const file of files) {
  const out = join(scratch, `${file}.json`)
  const child = spawnSync(
    process.execPath,
    ['--expose-gc', '--no-warnings', '--experimental-strip-types', '--import', join(here, 'register.mjs'), join(testsDir, file)],
    {
      cwd: join(here, '..'),
      env: { ...process.env, NAPI_ZIG_ADDON: loaded, NAPI_RS_COMPAT_RESULTS: out },
      encoding: 'utf8',
      timeout: 300_000,
    },
  )
  const row = { file, pass: 0, gap: 0, na: 0, notPorted: 0, upstreamSkip: 0, fail: [], xpass: [], crashed: null }
  if (!existsSync(out)) {
    row.crashed = child.error?.message ?? `exit ${child.status ?? child.signal}`
  } else {
    const { results } = JSON.parse(readFileSync(out, 'utf8'))
    for (const r of results) {
      if (r.outcome === 'pass') row.pass++
      else if (r.outcome === 'gap') row.gap++
      else if (r.outcome === 'na') row.na++
      else if (r.outcome === 'not-ported') row.notPorted++
      else if (r.outcome === 'skipped-upstream') row.upstreamSkip++
      else if (r.outcome === 'xpass') row.xpass.push(r.title)
      else if (r.outcome === 'fail') row.fail.push(`${r.title}: ${r.error}`)
    }
    // Results are written on exit; a crash in the addon (a signal) loses
    // the outcome of the test that was running.
    if (child.signal) row.crashed = `${child.signal} after ${results.length} tests`
  }
  if (row.crashed || row.fail.length || row.xpass.length) ok = false
  if (verbose || row.crashed || row.fail.length) {
    process.stdout.write(child.stdout ?? '')
    process.stderr.write(child.stderr ?? '')
  }
  rows.push(row)
}
// (On Windows a file can stay busy for a moment after its process exits.)
try {
  rmSync(scratch, { recursive: true, force: true, maxRetries: 5 })
} catch {}

const total = rows.reduce(
  (acc, r) => ({
    pass: acc.pass + r.pass,
    fail: acc.fail + r.fail.length + r.xpass.length,
    gap: acc.gap + r.gap,
    na: acc.na + r.na,
    notPorted: acc.notPorted + r.notPorted,
    upstreamSkip: acc.upstreamSkip + r.upstreamSkip,
  }),
  { pass: 0, fail: 0, gap: 0, na: 0, notPorted: 0, upstreamSkip: 0 },
)

if (markdown) {
  console.log('| Spec file | Pass | Gap (fails) | N/A (skipped) | Not ported | Skipped upstream |')
  console.log('| --- | ---: | ---: | ---: | ---: | ---: |')
  for (const r of rows) {
    console.log(`| \`${r.file}\` | ${r.pass} | ${r.gap} | ${r.na} | ${r.notPorted} | ${r.upstreamSkip} |`)
  }
  console.log(`| **Total** | **${total.pass}** | **${total.gap}** | **${total.na}** | **${total.notPorted}** | **${total.upstreamSkip}** |`)
} else {
  for (const r of rows) {
    const status = r.crashed ? `CRASHED (${r.crashed})` : r.fail.length || r.xpass.length ? 'FAILED' : 'ok'
    console.log(
      `${r.file.padEnd(36)} pass ${String(r.pass).padStart(3)}  gap ${String(r.gap).padStart(3)}  n/a ${String(r.na).padStart(3)}  not-ported ${String(r.notPorted).padStart(3)}  upstream-skip ${r.upstreamSkip}  ${status}`,
    )
    for (const f of r.fail) console.log(`    unexpected failure: ${f}`)
    for (const x of r.xpass) console.log(`    unexpected pass (update manifest.mjs): ${x}`)
  }
  console.log(
    `total: pass ${total.pass}, gap ${total.gap}, n/a ${total.na}, not ported ${total.notPorted}, skipped upstream ${total.upstreamSkip}, unexpected ${total.fail}`,
  )
}
process.exitCode = ok ? 0 : 1
