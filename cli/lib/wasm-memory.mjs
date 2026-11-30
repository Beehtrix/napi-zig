// Reads the bounds of the memory a WebAssembly module imports, from the
// module itself.
//
// A threaded wasm32-wasi build imports its (shared) memory as `env.memory`,
// so whoever instantiates it has to create a `WebAssembly.Memory` whose
// bounds fit what the module was linked with (addAddon's
// wasm_initial_memory / wasm_max_memory). `WebAssembly.Module.imports()`
// names the import but not its limits, so the loaders read them from the
// binary's import section instead.
//
// `wasmMemoryImport` is embedded verbatim (through Function.prototype
// .toString) in the loaders that `napi-zig build` writes, so it must stay
// self-contained: no imports, no references outside its own body. The
// reference loader of the repository (examples/wasm-threads/load.cjs)
// carries a copy, which the CLI tests compare with this one.

/**
 * The limits of the memory that a WebAssembly module imports as
 * `env.memory`, in pages of `pageSize` bytes (64 KiB unless the module
 * says otherwise): `{ initial, maximum, shared, memory64, pageSize }`,
 * `maximum` being undefined when the module sets none. Null if the module
 * imports no `env.memory` (it defines its own, or has none). Throws on
 * anything that is not a well-formed core module up to the import section.
 *
 * @param {ArrayBuffer | ArrayBufferView} source the module's bytes
 */
export function wasmMemoryImport(source) {
  const bytes = ArrayBuffer.isView(source)
    ? new Uint8Array(source.buffer, source.byteOffset, source.byteLength)
    : new Uint8Array(source)
  let at = 0
  let end = bytes.length
  const fail = (what) => {
    throw new Error(`not a valid WebAssembly module: ${what} (at byte ${at})`)
  }
  const byte = () => {
    if (at >= end) fail('unexpected end')
    return bytes[at++]
  }
  // Unsigned LEB128 of at most `bits` bits, as a Number (exact up to 2^53).
  const unsigned = (bits) => {
    let value = 0
    let scale = 1
    for (let shift = 0; ; shift += 7) {
      const b = byte()
      // The last byte may only use the bits that are left.
      if (shift + 7 > bits && b >> (bits - shift) !== 0) fail('integer too large')
      value += (b & 0x7f) * scale
      scale *= 128
      if ((b & 0x80) === 0) break
    }
    if (value > Number.MAX_SAFE_INTEGER) fail('integer too large')
    return value
  }
  // Signed LEB128 of at most 33 bits (a heap type); only skipped.
  const skipSigned33 = () => {
    for (let shift = 0; ; shift += 7) {
      if (shift >= 35) fail('integer too long')
      if ((byte() & 0x80) === 0) return
    }
  }
  const name = () => {
    const length = unsigned(32)
    if (length > end - at) fail('name runs past its section')
    let text = ''
    for (let i = 0; i < length; i++) text += String.fromCharCode(bytes[at + i])
    at += length
    return text
  }
  // A value or reference type: one byte, or (ref null? <heap type>).
  const skipType = () => {
    const b = byte()
    if (b === 0x63 || b === 0x64) skipSigned33()
  }
  const limits = () => {
    const flags = byte()
    if (flags & ~0x0f) fail(`unknown limits flags 0x${flags.toString(16)}`)
    const memory64 = (flags & 0x04) !== 0
    const bits = memory64 ? 64 : 32
    const initial = unsigned(bits)
    const maximum = flags & 0x01 ? unsigned(bits) : undefined
    // (Custom page sizes: the page size's log2 follows.)
    const pageSize = flags & 0x08 ? 2 ** unsigned(32) : 65536
    return { initial, maximum, shared: (flags & 0x02) !== 0, memory64, pageSize }
  }

  if (bytes.length < 8) fail('too short')
  if (bytes[0] !== 0x00 || bytes[1] !== 0x61 || bytes[2] !== 0x73 || bytes[3] !== 0x6d) fail('no \\0asm magic')
  if (bytes[4] !== 0x01 || bytes[5] !== 0x00 || bytes[6] !== 0x00 || bytes[7] !== 0x00) fail('not a version 1 core module')
  at = 8
  while (at < bytes.length) {
    end = bytes.length
    const id = byte()
    const size = unsigned(32)
    if (size > bytes.length - at) fail('section runs past the end')
    const sectionEnd = at + size
    // Custom sections (0) may come anywhere and the type section (1)
    // before the imports; any other section comes after them.
    if (id === 2) {
      end = sectionEnd
      const count = unsigned(32)
      for (let i = 0; i < count; i++) {
        const module = name()
        const field = name()
        const kind = byte()
        if (kind === 0x00) {
          unsigned(32) // a function: its type index
        } else if (kind === 0x01) {
          skipType() // a table
          limits()
        } else if (kind === 0x02) {
          const memory = limits()
          if (module === 'env' && field === 'memory') return memory
        } else if (kind === 0x03) {
          skipType() // a global
          if (byte() > 1) fail('bad global mutability')
        } else if (kind === 0x04) {
          byte() // a tag: its attribute, then its type index
          unsigned(32)
        } else {
          fail(`unknown import kind 0x${kind.toString(16)}`)
        }
      }
      if (at !== sectionEnd) fail('import section size mismatch')
      return null
    }
    if (id !== 0 && id !== 1) return null
    at = sectionEnd
  }
  return null
}
