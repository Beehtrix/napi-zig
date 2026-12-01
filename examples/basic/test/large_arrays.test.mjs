import { test, describe } from 'node:test'
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { addon, addonPath, runtime, wasm } from '../load.mjs'

// #36: arrays longer than a chunk (1024 elements) are converted a chunk at
// a time, each in a handle scope of its own. Lengths around and across the
// chunk boundaries must convert exactly as before, errors must still name
// the element, and elements that are themselves JS handles must stay valid.
describe('large arrays convert in handle-scoped chunks (#36)', () => {
  const lengths = [1023, 1024, 1025, 2048, 2049, 5000, 100_000]

  test('numbers in', () => {
    for (const n of lengths) {
      const values = Array.from({ length: n }, (_, i) => i % 7)
      const expected = values.reduce((a, b) => a + b, 0) / n
      assert.equal(addon.average(values), expected, `length ${n}`)
    }
  })

  test('numbers in and out, with a callback per element', () => {
    for (const n of [1025, 3000]) {
      const items = Array.from({ length: n }, (_, i) => i)
      const out = addon.mapInts(items, (v, i) => v + i)
      assert.equal(out.length, n)
      assert.ok(out.every((v, i) => v === 2 * i), `length ${n}`)
    }
  })

  test('strings out and in', () => {
    const words = addon.splitWords(Array.from({ length: 4000 }, (_, i) => `w${i}`).join(' '))
    assert.equal(words.length, 4000)
    assert.equal(words[0], 'w0')
    assert.equal(words[1024], 'w1024')
    assert.equal(words[3999], 'w3999')
    const lengths = addon.wordLengths(words)
    assert.equal(Object.keys(lengths).length, 4000)
    assert.equal(lengths.w3999, 5)
  })

  test('nested objects in, and errors name the element in a later chunk', () => {
    const point = { x: 0, y: 0 }
    const lines = Array.from({ length: 3000 }, () => ({ at: point, to: point }))
    assert.equal(addon.drawingSize({ lines }), 3000)
    lines[2500] = { at: { x: 'a', y: 0 }, to: point }
    assert.throws(() => addon.drawingSize({ lines }), { name: 'TypeError', message: 'lines[2500].at.x: expected number, got string' })
    const values = Array.from({ length: 5000 }, () => 1)
    values[4321] = 'x'
    assert.throws(() => addon.average(values), { name: 'TypeError', message: '[4321]: expected number, got string' })
    // The call after a failure starts clean.
    values[4321] = 1
    assert.equal(addon.average(values), 1)
  })

  // The memory itself, in a fresh process: converting 4M numbers used to
  // keep a handle (8 bytes) and a boxed number for each until the call
  // returned, about 26 bytes an element on top of the 8 the copy takes;
  // now about 8. The same measurement of a plain JS copy into a
  // Float64Array (8 bytes an element) is the baseline: natively it reads
  // about 8, but under an emulator (the arm-linux-gnueabihf CI job runs
  // Node.js through QEMU user mode, whose own memory counts in the RSS) it
  // reads about 48, so the addon is allowed 8 bytes an element over it.
  // Node.js on Linux only, where resident memory is measured the same way
  // every time (Bun and Deno manage handles their own way, and a wasm build
  // keeps them in emnapi's store).
  const measurable = runtime === 'node' && !wasm && process.platform === 'linux'
  test('converting 4M numbers keeps no handle per element', { skip: !measurable, timeout: 300_000 }, () => {
    const measure = (body) => {
      const script = `
        const m = require(${JSON.stringify(addonPath)})
        const n = 4_000_000
        const input = Array.from({ length: n }, (_, i) => i * 0.5)
        m.average([1, 2])
        gc()
        const before = process.memoryUsage.rss()
        ${body}
        console.log((process.resourceUsage().maxRSS * 1024 - before) / n)`
      const result = spawnSync(process.execPath, ['--expose-gc', '-e', script], { encoding: 'utf8' })
      assert.equal(result.status, 0, result.stderr)
      return Number(result.stdout.trim())
    }
    const baseline = measure('const copy = new Float64Array(n); for (let i = 0; i < n; i++) copy[i] = input[i]')
    const perElement = measure("if (m.average(input) !== (n - 1) / 4) throw new Error('wrong average')")
    assert.ok(perElement < baseline + 8, `${perElement.toFixed(1)} bytes per element (a plain 8-byte copy: ${baseline.toFixed(1)})`)
  })

  test('elements that are JS handles stay valid to the end', () => {
    // `?napi.Function` holds a handle: such a slice is converted in one
    // scope, so the first functions can still be called after the last.
    const fs = Array.from({ length: 3000 }, (_, i) => (i % 2 ? null : (x) => x + 1))
    assert.equal(addon.applyAll(0, fs), 1500)
  })
})
