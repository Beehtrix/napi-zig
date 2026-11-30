// Browser tests for the WebAssembly examples, used by `zig build test-browser`:
//
//     node tests/browser/run.mjs <wasm.wasm> <wasm-threads.wasm>
//
// Serves the repository over HTTP with cross-origin isolation headers (the
// threaded build needs SharedArrayBuffer), opens the pages in this directory
// in headless Chromium through Playwright, and checks what they report.
//
// Playwright is not a dependency of the repository: `npm install --no-save
// playwright && npx playwright install chromium`. Without it (or without
// emnapi) the tests are skipped.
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

let chromium = null
let skip = false
try {
  chromium = require('playwright').chromium
} catch {
  skip = 'playwright is not installed (npm install --no-save playwright && npx playwright install chromium)'
}
if (!skip && !existsSync(join(root, 'node_modules', '@emnapi', 'core'))) {
  skip = 'emnapi is not installed (npm install at the repository root)'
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

test('WebAssembly examples in Chromium', { skip, timeout: 180_000 }, async (t) => {
  const server = await startServer()
  const origin = `http://127.0.0.1:${server.address().port}`
  const browser = await chromium.launch()
  try {
    await t.test('single-threaded module on the page', async () => {
      const result = await reportFrom(browser, origin, '/tests/browser/single.html')
      assert.equal(result.sum, 5)
      assert.equal(result.greet, 'Hello, browser!')
      assert.deepEqual(result.midpoint, { x: 1, y: 2 })
      assert.deepEqual(result.mapped, [2, 4, 6])
      assert.deepEqual(result.counter, [42, 42, true])
      assert.deepEqual(result.thrown, { name: 'Error', code: 'EmptyName' })
      assert.ok(result.exports.includes('Counter'))
    })

    await t.test('threaded module in a worker: Async, pool, cancellation, ThreadsafeFunction', async () => {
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
    })
  } finally {
    await browser.close()
    server.close()
  }
})
