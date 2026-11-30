// Type-level test: this file must compile against the generated index.d.ts.
import * as addon from 'buffer-example'

export const buffer: Buffer = addon.xorBuffer(Buffer.from('abc'), 1)
export const floats: number = addon.sumFloat64(new Float64Array(2))
export const ints: Uint32Array = addon.range(3)
export const owned: Buffer = addon.zeroCopyBuffer(8, 0)
export const byteSum: number = addon.sumBytes(Buffer.alloc(4))
export const size: number = addon.arrayBufferLength(new ArrayBuffer(8))
addon.negateInPlace(new Float64Array(2))
addon.fillArrayBuffer(new ArrayBuffer(8), 1, null)

// @ts-expect-error a string is not a Buffer
addon.xorBuffer('abc', 1)
// @ts-expect-error wrong typed array
addon.sumFloat64(new Float32Array(2))
