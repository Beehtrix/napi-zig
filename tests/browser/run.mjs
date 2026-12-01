// Browser tests for the WebAssembly examples, used by `zig build test-browser`:
//
//     node tests/browser/run.mjs <wasm.wasm> <wasm-threads.wasm>
//
// Serves the repository over HTTP with cross-origin isolation headers (the
// threaded build needs SharedArrayBuffer), opens the pages in this directory
// in headless browsers through Playwright, and checks what they report.
//
// Besides the hand-written pages, the same two modules are loaded through
// the browser entries that the CLI generates for its wasm packages
// (`<name>.<target>.browser.mjs`, served under /pkg/<target>/ the way the
// package lays them out). Those import emnapi by package name, as a bundler
// would resolve it; the server rewrites the bare specifiers to the files in
// node_modules, as a bundler's dev server does.
//
// Every browser engine Playwright has installed is tested: Chromium,
// Firefox and WebKit. NAPI_ZIG_BROWSERS=firefox,webkit picks some, and
// then a missing one is a failure rather than a skip.
//
// Playwright is not a dependency of the repository: `npm install --no-save
// playwright && npx playwright install chromium firefox webkit`. Without it
// (or without emnapi) the tests are skipped.
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { createServer } from 'node:http'
import { createReadStream, existsSync, readFileSync, statSync } from 'node:fs'
import { createRequire } from 'node:module'
import { extname, join, normalize, resolve, sep } from 'node:path'
import { fileURLToPath } from 'node:url'
import { wasmLoaderFiles } from '../../cli/lib/wasm.mjs'
import { findTarget } from '../../cli/lib/targets.mjs'

const require = createRequire(import.meta.url)
const root = fileURLToPath(new URL('../..', import.meta.url))
const [wasmPath, threadsPath] = process.argv.slice(2).map((p) => resolve(p))

const engines = ['chromium', 'firefox', 'webkit']
const requested = process.env.NAPI_ZIG_BROWSERS?.split(',').map((name) => name.trim()).filter(Boolean)
for (const name of requested ?? []) {
  if (!engines.includes(name)) throw new Error(`NAPI_ZIG_BROWSERS: unknown browser '${name}' (${engines.join(', ')})`)
}

let playwright = null
let skip = false
try {
  playwright = require('playwright')
} catch {
  skip = 'playwright is not installed (npm install --no-save playwright && npx playwright install chromium)'
}
if (!skip && !existsSync(join(root, 'node_modules', '@emnapi', 'core'))) {
  skip = 'emnapi is not installed (npm install at the repository root)'
}

/// Why `name` is not tested, or false.
function unavailable(name) {
  if (skip) return skip
  if (requested && !requested.includes(name)) return `not in NAPI_ZIG_BROWSERS`
  let executable = null
  try {
    executable = playwright[name].executablePath()
  } catch {}
  if (executable && existsSync(executable)) return false
  // Asked for by name: not having it is an error, reported by launch().
  if (requested) return false
  return `${name} is not installed (npx playwright install ${name})`
}

const TYPES = { '.html': 'text/html', '.js': 'text/javascript', '.mjs': 'text/javascript', '.wasm': 'application/wasm' }

// The CLI's loaders for the two modules, as `napi-zig build` writes them
// next to `<name>.<target>.wasm`: { '/pkg/<target>/<file>': text }.
const generated = {}
for (const [addonName, id] of [['wasm', 'wasm32-wasi'], ['wasm-threads', 'wasm32-wasi-threads']]) {
  for (const [file, text] of Object.entries(wasmLoaderFiles({ addonName, wasm: {} }, findTarget(id)))) generated[`/pkg/${id}/${file}`] = text
}

// Bare specifiers -> files, for ES modules served as they are.
const BARE = {
  '@emnapi/core': '/node_modules/@emnapi/core/dist/emnapi-core.mjs',
  '@emnapi/runtime': '/node_modules/@emnapi/runtime/dist/emnapi.mjs',
  '@emnapi/wasi-threads': '/node_modules/@emnapi/wasi-threads/dist/wasi-threads.mjs',
}
const resolveBare = (text) =>
  text.replace(/(\bfrom\s*|\bimport\s*\(?\s*)(['"])(@emnapi\/(?:core|runtime|wasi-threads))\2/g, (_, keyword, quote, name) => `${keyword}${quote}${BARE[name]}${quote}`)

function startServer() {
  const addons = {
    '/addon/wasm.wasm': wasmPath,
    '/addon/wasm-threads.wasm': threadsPath,
    '/pkg/wasm32-wasi/wasm.wasm32-wasi.wasm': wasmPath,
    '/pkg/wasm32-wasi-threads/wasm-threads.wasm32-wasi-threads.wasm': threadsPath,
  }
  const server = createServer((request, response) => {
    const url = new URL(request.url, 'http://localhost')
    const headers = (file) => ({
      'Content-Type': TYPES[extname(file)] ?? 'application/octet-stream',
      // Cross-origin isolation: required for SharedArrayBuffer.
      'Cross-Origin-Opener-Policy': 'same-origin',
      'Cross-Origin-Embedder-Policy': 'require-corp',
      'Cache-Control': 'no-store',
    })
    if (generated[url.pathname] !== undefined) {
      response.writeHead(200, headers(url.pathname)).end(resolveBare(generated[url.pathname]))
      return
    }
    // Only files inside the repository (and the two built modules) are served.
    const candidate = normalize(join(root, decodeURIComponent(url.pathname)))
    const file = addons[url.pathname] ?? (candidate.startsWith(root.endsWith(sep) ? root : root + sep) ? candidate : null)
    if (!file || !existsSync(file) || !statSync(file).isFile()) {
      response.writeHead(404).end('not found')
      return
    }
    response.writeHead(200, headers(file))
    if (extname(file) === '.mjs') response.end(resolveBare(readFileSync(file, 'utf8')))
    else createReadStream(file).pipe(response)
  })
  return new Promise((done) => server.listen(0, '127.0.0.1', () => done(server)))
}

async function reportFrom(browser, origin, page_path) {
  const page = await browser.newPage()
  const problems = []
  page.on('pageerror', (err) => problems.push(String(err)))
  page.on('console', (message) => {
    if (message.type() === 'error') problems.push(message.text())
  })
  try {
    await page.goto(origin + page_path)
    await page.waitForFunction(() => window.__result, null, { timeout: 60_000 })
    const result = await page.evaluate(() => window.__result)
    assert.equal(result.ok, true, `${result.error}\n${problems.join('\n')}`)
    return result
  } catch (err) {
    err.message += `\n${problems.join('\n')}`
    throw err
  } finally {
    await page.close()
  }
}

for (const name of engines) {
  test(`WebAssembly examples in ${name}`, { skip: unavailable(name), timeout: 180_000 }, async (t) => {
    const server = await startServer()
    const origin = `http://127.0.0.1:${server.address().port}`
    let browser = null
    try {
      browser = await playwright[name].launch()
      await t.test('single-threaded module on the page', async () => {
        const result = await reportFrom(browser, origin, '/tests/browser/single.html')
        assert.equal(result.sum, 5)
        assert.equal(result.greet, 'Hello, browser!')
        assert.deepEqual(result.midpoint, { x: 1, y: 2 })
        assert.deepEqual(result.mapped, [2, 4, 6])
        assert.deepEqual(result.counter, [42, 42, true])
        assert.deepEqual(result.scaled, [2, 5, -8])
        assert.deepEqual(result.thrown, { name: 'Error', code: 'EmptyName' })
        assert.ok(result.exports.includes('Counter'))
      })

      await t.test('threaded module in a worker: Async (also polling), pool, cancellation, ThreadsafeFunction, streams', async () => {
        const result = await reportFrom(browser, origin, '/tests/browser/threads.html')
        assert.equal(result.isolated, true, 'the page must be cross-origin isolated')
        assert.equal(result.sum, 5)
        assert.equal(result.fib, 75025)
        assert.equal(result.shout, 'WASM WASM ')
        assert.equal(result.rejected, 'NothingToShout')
        assert.deepEqual(result.concurrent, [5, 55, 610, 6765])
        assert.equal(result.aborted, 'AbortError')
        assert.deepEqual(result.pooled, Array(8).fill(100000))
        assert.ok(result.peak >= 1 && result.peak <= 2, `peak ${result.peak}`)
        assert.deepEqual(result.countdown, [[2, 'tick 2'], [1, 'tick 1'], [0, 'done']])
        assert.deepEqual(result.pooled_countdowns, Array(8).fill(3))
        assert.ok(result.pooled_threads >= 1 && result.pooled_threads <= 2, `pooled jobs ran on ${result.pooled_threads} threads`)
        assert.equal(result.stream, 'STREAMS IN A BROWSER')
        assert.deepEqual(result.loopback, ['ping', 'pong', true], 'a concurrent duplex')
        assert.equal(result.mailboxes_parked, 6, 'six reads parked on a pool of two threads')
        assert.equal(result.fib_while_parked, 6765, 'the pool is free while they wait')
        assert.deepEqual(result.mailboxes, ['m0', 'm1', 'm2', 'm3', 'm4', 'm5'])
        assert.equal(result.bells_parked, 6, 'six iterator steps parked on a pool of two threads')
        assert.deepEqual(result.bells, [1, 1, 1, 1, 1, 1])
        assert.deepEqual(result.ring_stream, [1, 2], 'a ReadableStream made in Zig')
        assert.equal(result.gate_parked, 7, 'seven Async tasks parked on a pool of two threads')
        assert.equal(result.fib_while_gated, 6765, 'the pool is free while they wait')
        assert.equal(result.gate_aborted, 'closed')
        assert.deepEqual(result.gate, [3, 3, 3, 3, 3, 3])
      })

      await t.test('the CLI\'s browser entry of a wasm32-wasi package, on the page', async () => {
        const result = await reportFrom(browser, origin, '/tests/browser/package.html')
        assert.equal(result.sum, 5)
        assert.equal(result.greet, 'Hello, package!')
        assert.deepEqual(result.counter, [42, true])
        assert.deepEqual(result.thrown, { name: 'Error', code: 'EmptyName' })
        assert.equal(result.another, 7, 'load() makes another instance')
        assert.equal(result.separate, true)
      })

      await t.test('the CLI\'s browser entry of a wasm32-wasi-threads package, in a module worker', async () => {
        const result = await reportFrom(browser, origin, '/tests/browser/package-threads.html')
        assert.equal(result.isolated, true, 'the page must be cross-origin isolated')
        assert.equal(result.sum, 5)
        assert.equal(result.fib, 6765)
        assert.deepEqual(result.pooled, Array(6).fill(50000))
        assert.ok(result.peak >= 1 && result.peak <= 2, `peak ${result.peak}`)
        assert.equal(result.aborted, 'AbortError')
        assert.deepEqual(result.countdown, [2, 1, 0])
        assert.equal(result.stream, 'BUNDLED')
        assert.equal(result.gate_parked, 4)
        assert.deepEqual(result.gate, [8, 8, 8, 8])
      })
    } finally {
      await browser?.close()
      server.close()
    }
  })
}
