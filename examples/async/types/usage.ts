// Type-level test: this file must compile against the generated index.d.ts.
import * as addon from 'async'
import type { Range } from 'async'

export const fib: Promise<number> = addon.fibAsync(10)
export const shout: Promise<string> = addon.shoutAsync('a', 2)
export const stats: Promise<Range> = addon.statsAsync([1, 2])
export const spun: Promise<number> = addon.spin(10, new AbortController().signal)
addon.spin(10)
export const doubled: Promise<number> = addon.doubleLater(Promise.resolve(1))
export const settled: Promise<number> = addon.resolvedWith(1)
addon.countdown(3, (remaining: number, label: string) => void [remaining, label])

// @ts-expect-error not an AbortSignal
addon.spin(10, 'now')
// @ts-expect-error the callback receives (number, string)
addon.countdown(3, (remaining: string) => remaining)

// AsyncIterator
export const squares: AsyncIterableIterator<number> = addon.squares(3)
export const chunks: AsyncIterableIterator<string> = addon.upperChunks('abc', 1)
export async function consume(): Promise<number[]> {
  const out: number[] = []
  for await (const n of addon.squares(3, 10)) out.push(n)
  return out
}
// @ts-expect-error items are numbers
export const wrongItems: AsyncIterableIterator<string> = addon.squares(3)
