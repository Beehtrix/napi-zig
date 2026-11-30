// The import-section parser that the wasm loaders use to size the shared
// memory, on hand-made modules. (The real modules are checked where they
// are built: cli.test.mjs and examples/wasm-threads/test/memory.test.mjs.)
import { test, describe } from 'node:test'
import assert from 'node:assert/strict'
import { wasmMemoryImport } from '../lib/wasm-memory.mjs'

/** Unsigned LEB128, padded to `width` bytes if given (still valid). */
function leb(value, width = 0) {
  const out = []
  let n = BigInt(value)
  do {
    let b = Number(n & 0x7fn)
    n >>= 7n
    if (n > 0n || out.length + 1 < width) b |= 0x80
    out.push(b)
  } while (n > 0n || out.length < width)
  return out
}
const name = (text) => [...leb(text.length), ...new TextEncoder().encode(text)]
const section = (id, body) => [id, ...leb(body.length), ...body]
const vec = (items) => [...leb(items.length), ...items.flat()]
const moduleOf = (...sections) => Uint8Array.from([0x00, 0x61, 0x73, 0x6d, 0x01, 0x00, 0x00, 0x00, ...sections.flat()])

/** An import entry of a memory with these limits (`max` undefined: none). */
function memory(module, field, { min, max, shared = false, memory64 = false, width = 0 }) {
  const flags = (max !== undefined ? 1 : 0) | (shared ? 2 : 0) | (memory64 ? 4 : 0)
  return [...name(module), ...name(field), 0x02, flags, ...leb(min, width), ...(max !== undefined ? leb(max, width) : [])]
}
const types = section(1, vec([[0x60, 0x00, 0x00]])) // one type: () -> ()
const imports = (...entries) => section(2, vec(entries))

/** What the engine says about the same module: it must agree it is valid. */
function compiles(bytes) {
  return WebAssembly.Module.imports(new WebAssembly.Module(bytes))
}

/** Whether this engine validates modules with more than one memory. */
const multiMemory = (() => {
  try {
    compiles(moduleOf(imports(memory('a', 'm', { min: 1 }), memory('b', 'm', { min: 1 }))))
    return true
  } catch {
    return false
  }
})()

describe('wasmMemoryImport', () => {
  test('minimum and maximum', () => {
    const bytes = moduleOf(imports(memory('env', 'memory', { min: 17, max: 100 })))
    assert.deepEqual(compiles(bytes), [{ module: 'env', name: 'memory', kind: 'memory' }])
    assert.deepEqual(wasmMemoryImport(bytes), { initial: 17, maximum: 100, shared: false, memory64: false, pageSize: 65536 })
  })

  test('no maximum', () => {
    const bytes = moduleOf(imports(memory('env', 'memory', { min: 2 })))
    compiles(bytes)
    const limits = wasmMemoryImport(bytes)
    assert.equal(limits.initial, 2)
    assert.equal(limits.maximum, undefined)
    assert.equal(limits.shared, false)
  })

  test('shared, with multi-byte LEB128 bounds (what napi-zig links: 32 MiB of 1 GiB)', () => {
    const bytes = moduleOf(imports(memory('env', 'memory', { min: 512, max: 16384, shared: true })))
    compiles(bytes)
    assert.deepEqual(bytes.slice(-6), Uint8Array.from([0x03, 0x80, 0x04, 0x80, 0x80, 0x01]))
    assert.deepEqual(wasmMemoryImport(bytes), { initial: 512, maximum: 16384, shared: true, memory64: false, pageSize: 65536 })
  })

  test('padded (non-minimal) LEB128 is valid too', () => {
    const bytes = moduleOf(imports(memory('env', 'memory', { min: 1, max: 3, width: 5 })))
    compiles(bytes)
    assert.deepEqual(wasmMemoryImport(bytes).initial, 1)
    assert.deepEqual(wasmMemoryImport(bytes).maximum, 3)
    // The section size and the count padded as well.
    const body = [...leb(1, 5), ...memory('env', 'memory', { min: 1, max: 3, width: 5 })]
    const padded = moduleOf([0x02, ...leb(body.length, 5), ...body])
    compiles(padded)
    assert.equal(wasmMemoryImport(padded).maximum, 3)
  })

  test('after other imports and custom sections', () => {
    const table = [...name('env'), ...name('table'), 0x01, 0x70, 0x00, 0x01]
    const func = [...name('napi'), ...name('napi_get_undefined'), 0x00, 0x00]
    const global = [...name('env'), ...name('g'), 0x03, 0x7f, 0x00]
    const otherMemory = memory('js', 'memory', { min: 9, max: 9 })
    const custom = section(0, [...name('producers'), 0x00])
    const envMemory = memory('env', 'memory', { min: 3, max: 4, shared: true })
    const expected = { initial: 3, maximum: 4, shared: true, memory64: false, pageSize: 65536 }
    // Every engine accepts one memory import after the others.
    const single = moduleOf(custom, types, custom, imports(func, table, global, envMemory), custom)
    assert.equal(compiles(single).length, 4)
    assert.deepEqual(wasmMemoryImport(single), expected)
    // A second memory before it needs multi-memory (not in Node 20's V8);
    // the parser must skip it either way, the engine checks it where it can.
    const bytes = moduleOf(custom, types, custom, imports(func, table, global, otherMemory, envMemory), custom)
    if (multiMemory) assert.equal(compiles(bytes).length, 5)
    assert.deepEqual(wasmMemoryImport(bytes), expected)
  })

  test('no env.memory import: null', () => {
    assert.equal(wasmMemoryImport(moduleOf()), null)
    assert.equal(wasmMemoryImport(moduleOf(types)), null)
    // A memory of its own (the single-threaded builds), exported.
    const own = moduleOf(section(5, vec([[0x00, 0x02]])), section(7, vec([[...name('memory'), 0x02, 0x00]])))
    compiles(own)
    assert.equal(wasmMemoryImport(own), null)
    // Another memory import.
    assert.equal(wasmMemoryImport(moduleOf(imports(memory('js', 'mem', { min: 1 })))), null)
    // Not a memory.
    assert.equal(wasmMemoryImport(moduleOf(types, imports([...name('env'), ...name('memory'), 0x00, 0x00]))), null)
  })

  test('memory64 and large bounds', () => {
    const big = 2 ** 40
    const limits = wasmMemoryImport(moduleOf(imports(memory('env', 'memory', { min: 1, max: big, memory64: true }))))
    assert.deepEqual(limits, { initial: 1, maximum: big, shared: false, memory64: true, pageSize: 65536 })
  })

  test('accepts an ArrayBuffer, a typed array and a Buffer (also a view into a larger buffer)', () => {
    const bytes = moduleOf(imports(memory('env', 'memory', { min: 5, max: 6 })))
    assert.equal(wasmMemoryImport(bytes.buffer).initial, 5)
    assert.equal(wasmMemoryImport(Buffer.from(bytes)).initial, 5)
    const larger = new Uint8Array(bytes.length + 10)
    larger.set(bytes, 7)
    assert.equal(wasmMemoryImport(new Uint8Array(larger.buffer, 7, bytes.length)).initial, 5)
    assert.equal(wasmMemoryImport(new DataView(larger.buffer, 7, bytes.length)).maximum, 6)
  })

  test('rejects what is not a well-formed module', () => {
    const good = moduleOf(imports(memory('env', 'memory', { min: 1, max: 2 })))
    const invalid = /not a valid WebAssembly module/
    assert.throws(() => wasmMemoryImport(new Uint8Array(0)), /too short/)
    assert.throws(() => wasmMemoryImport(Uint8Array.from([0x00, 0x61, 0x73, 0x6e, 1, 0, 0, 0])), /magic/)
    // A component (layer 1), not a core module.
    assert.throws(() => wasmMemoryImport(Uint8Array.from([0x00, 0x61, 0x73, 0x6d, 0x0d, 0x00, 0x01, 0x00])), /version 1 core module/)
    // Cut anywhere inside the import section.
    for (let length = 9; length < good.length; length++) {
      assert.throws(() => wasmMemoryImport(good.slice(0, length)), invalid, `cut at ${length}`)
    }
    // A u32 in more than 5 bytes, or with bits beyond 32.
    assert.throws(() => wasmMemoryImport(moduleOf(imports(memory('env', 'memory', { min: 1, width: 6 })))), /too large/)
    assert.throws(() => wasmMemoryImport(moduleOf(imports(memory('env', 'memory', { min: 2 ** 32 })))), /too large/)
    // Unknown flags and import kinds.
    const flags = [...name('env'), ...name('memory'), 0x02, 0x10, 0x01]
    assert.throws(() => wasmMemoryImport(moduleOf(imports(flags))), /limits flags 0x10/)
    assert.throws(() => wasmMemoryImport(moduleOf(imports([...name('env'), ...name('x'), 0x07, 0x00]))), /import kind 0x7/)
    // A section size that disagrees with its contents.
    const entry = memory('js', 'mem', { min: 1 })
    assert.throws(() => wasmMemoryImport(moduleOf([0x02, ...leb(entry.length + 2), ...leb(1), ...entry, 0x00])), /size mismatch/)
  })

  test('is self-contained, so that the loaders can embed its source', () => {
    const embedded = new Function(`${wasmMemoryImport}; return wasmMemoryImport`)()
    const bytes = moduleOf(imports(memory('env', 'memory', { min: 512, max: 16384, shared: true })))
    assert.deepEqual(embedded(bytes), wasmMemoryImport(bytes))
  })
})
