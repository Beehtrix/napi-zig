// Type-level test: this file must compile against the generated index.d.ts.
// `types.test.mjs` runs the TypeScript compiler over it.
import * as addon from 'basic'
import type { Color, Point, Rect, Shape } from 'basic'

const version: string = addon.VERSION
const total: number = addon.sum(1, 2)
const big: bigint = addon.factorial(20)
const greeting: string = addon.greet('zig')
const words: string[] = addon.splitWords('a b')
const maybeIndex: number | null = addon.findIndex([1, 2], 2)
const fallback: number = addon.orDefault()
const withNull: number = addon.orDefault(null, 3)

const point: Point = { x: 1, y: 2 }
const labelled: Point = addon.midpoint(point, { x: 3, y: 4, label: 'b' })
const rect: Rect = { topLeft: point, bottomRight: labelled }
const area: number = addon.rectArea({ ...rect, fillColor: 'green' })
const color: Color = addon.nextColor('red')
const shape: Shape = addon.unitSquare()
const shapeArea: number = addon.shapeArea({ type: 'circle', value: 2 }) + addon.shapeArea({ type: 'empty' })
const [min, max]: [number, number] = addon.minMax([1, 2, 3])
const dot: number = addon.dot([1, 2, 3], [4, 5, 6])

const buffer: Buffer = addon.xorBuffer(Buffer.from('abc'), 1)
const floats: number = addon.sumFloat64(new Float64Array(2))
const ints: Uint32Array = addon.range(3)

const mapped: number[] = addon.mapInts([1, 2], (value: number, index: number) => value + index)
const upper: string = addon.callWithGreeting((text) => text.toUpperCase())
const anything: unknown = addon.makeObject('key', Symbol('value'))

const counter = new addon.Counter(1, 'hits')
const unnamed = new addon.Counter(1)
counter.value = counter.inc() + counter.add(2) + counter.step
const name: string = counter.name
const greater: boolean = counter.isGreater(unnamed)
const stepped: addon.Counter = addon.Counter.withStep(0, 5)
const live: number = addon.Counter.liveCount()
const vec = new addon.Vec2({ x: 1 }).plus(new addon.Vec2())
const length: number = vec.length()

const fib: Promise<number> = addon.fibAsync(10)
const shout: Promise<string> = addon.shoutAsync('a', 2)
const stats: Promise<Point> = addon.statsAsync([1, 2])
addon.countdown(3, (remaining: number, label: string) => void [remaining, label])

// Mistakes the declarations must catch.
// @ts-expect-error wrong argument type
addon.sum('1', 2)
// @ts-expect-error missing argument
addon.sum(1)
// @ts-expect-error not a Color
addon.nextColor('pink')
// @ts-expect-error missing field
addon.midpoint({ x: 1 }, point)
// @ts-expect-error unknown union tag
addon.shapeArea({ type: 'hexagon' })
// @ts-expect-error fixed-size array of the wrong length
addon.dot([1, 2], [3, 4, 5])
// @ts-expect-error pointer-carrying fields are read-only
counter.name = 'other'
// @ts-expect-error hidden field
counter._allocator
// @ts-expect-error results are typed
const wrong: string = addon.sum(1, 2)
// @ts-expect-error callback signature is checked
addon.mapInts([1], (value: string) => 1)

export {
  version, total, big, greeting, words, maybeIndex, fallback, withNull, area, color, shape, shapeArea, min, max,
  dot, buffer, floats, ints, mapped, upper, anything, name, greater, stepped, live, length, fib, shout, stats, wrong,
}

// 0.2 additions
export const owned: Buffer = addon.zeroCopyBuffer(8, 0)
export const later: Date = addon.addDays(new Date(), 1)
export const recordTotal: number = addon.sumRecord({ a: 1 })
export const lengths: Record<string, number> = addon.wordLengths(['a'])
export const inverted: Map<number, string> = addon.invertMap(new Map([['a', 1]]))
export const doubled: Promise<number> = addon.doubleLater(Promise.resolve(1))
export const settled: Promise<number> = addon.resolvedWith(1)
// @ts-expect-error Map key type is checked
addon.invertMap(new Map([[1, 1]]))

// 0.3 additions
const temperature = new addon.Temperature(20)
temperature.fahrenheit = temperature.fahrenheit + 1
export const freezing: boolean = temperature.isFreezing
export const chained: addon.Temperature = temperature.warm(1).warm(2)
const dog = new addon.Dog('Rex')
export const animal: addon.Animal = dog
export const dogName: string = dog.name
export const legs: number = addon.legCount(dog)
export const kingdom: string = addon.Dog.kingdom()
export const held: addon.Dog = new addon.Leash(dog, 1).dog
export const fibs: number[] = [...addon.fibonacci(5)]
export const wordsIter: IterableIterator<string> = addon.upperWords('a b')
export const spun: Promise<number> = addon.spin(10, new AbortController().signal)
addon.spin(10)
// @ts-expect-error computed property without a setter
temperature.isFreezing = true
// @ts-expect-error an Animal is not a Dog
new addon.Leash(new addon.Animal('cat', 4), 1)
