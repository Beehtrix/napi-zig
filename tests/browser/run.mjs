// Browser tests for the WebAssembly examples, used by `zig build test-browser`:
//
//     node tests/browser/run.mjs <wasm.wasm> <wasm-threads.wasm>
//
// Serves the repository over HTTP with cross-origin isolation headers (the
// threaded build needs SharedArrayBuffer), opens the pages in this directory
// in headless browsers through Playwright, and checks what they report.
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
import { createReadStream, existsSync, statSync } from 'node:fs'
import { createRequire } from 'node:module'
import { extname, join, normalize, resolve, sep } from 'node:path'
import { fileURLToPath } from 'node:url'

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

function startServer() {
  const addons = { '/addon/wasm.wasm': wasmPath, '/addon/wasm-threads.wasm': threadsPath }
  const server = createServer((request, response) => {
    const url = new URL(request.url, 'http://localhost')
    // Only files inside the repository (and the two built modules) are served.
    const candidate = normalize(join(root, decodeURIComponent(url.pathname)))
    const file = addons[url.pathname] ?? (candidate.startsWith(root.endsWith(sep) ? root : root + sep) ? candidate : null)
    if (!file || !existsSync(file) || !statSync(file).isFile()) {
      response.writeHead(404).end('not found')
      return
    }
    response.writeHead(200, {
      'Content-Type': TYPES[extname(file)] ?? 'application/octet-stream',
      // Cross-origin isolation: required for SharedArrayBuffer.
      'Cross-Origin-Opener-Policy': 'same-origin',
      'Cross-Origin-Embedder-Policy': 'require-corp',
      'Cache-Control': 'no-store',
    })
    createReadStream(file).pipe(response)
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
        assert.equal(result.gate_parked, 7, 'seven Async tasks parked on a pool of two threads')
        assert.equal(result.fib_while_gated, 6765, 'the pool is free while they wait')
        assert.equal(result.gate_aborted, 'closed')
        assert.deepEqual(result.gate, [3, 3, 3, 3, 3, 3])
      })
    } finally {
      await browser?.close()
      server.close()
    }
  })
}
