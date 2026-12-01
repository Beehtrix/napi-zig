// Type-level test: this file must compile against the generated index.d.ts.
import * as addon from 'class'

const counter = new addon.Counter(1, 'hits')
const unnamed = new addon.Counter(1)
counter.value = counter.inc() + counter.add(2) + counter.step
export const name: string = counter.name
export const greater: boolean = counter.isGreater(unnamed)
export const stepped: addon.Counter = addon.Counter.withStep(0, 5)
export const live: number = addon.Counter.liveCount()
const vec = new addon.Vec2({ x: 1 }).plus(new addon.Vec2())
export const length: number = vec.length()

const temperature = new addon.Temperature(20)
temperature.fahrenheit = temperature.fahrenheit + 1
export const freezing: boolean = temperature.isFreezing
export const chained: addon.Temperature = temperature.warm(1).warm(2)
addon.Temperature.precision = addon.Temperature.precision + 1
export const zero: number = addon.Temperature.absoluteZero
export const formatted: string = temperature.format()
const dog = new addon.Dog('Rex')
export const animal: addon.Animal = dog
export const dogName: string = dog.name
export const legs: number = addon.legCount(dog)
export const kingdom: string = addon.Dog.kingdom()
export const held: addon.Dog = new addon.Leash(dog, 1).dog

// @ts-expect-error pointer-carrying fields are read-only
counter.name = 'other'
// @ts-expect-error hidden field
counter._allocator
// @ts-expect-error computed property without a setter
temperature.isFreezing = true
// @ts-expect-error an Animal is not a Dog
new addon.Leash(new addon.Animal('cat', 4), 1)
// @ts-expect-error getter-only static property
addon.Temperature.absoluteZero = 0

// Generic classes: one concrete class per exported instantiation.
const numbers = new addon.NumberStack()
numbers.push(1)
export const popped: number | null = numbers.pop()
const strings = new addon.StringStack()
strings.push('a')
export const poppedString: string | null = strings.pop()
export const total: number = addon.sumStack(new addon.FloatStack())
export const alias: addon.FloatStack = numbers
// @ts-expect-error a StringStack holds strings
strings.push(1)
// @ts-expect-error the instantiations are different classes
addon.sumStack(strings)

// ...which share a generic interface: code written once for any Stack<T>.
function drain<T>(stack: addon.Stack<T>): T[] {
  const out: T[] = []
  for (let item = stack.pop(); item !== null; item = stack.pop()) out.push(item)
  return out
}
export const drainedNumbers: number[] = drain(new addon.NumberStack())
export const drainedStrings: string[] = drain(strings)
export const asInterface: addon.Stack<number> = new addon.FloatStack()
asInterface.takeAll(numbers)
// @ts-expect-error a StringStack is a Stack<string>, not a Stack<number>
export const notNumbers: addon.Stack<number> = strings
// @ts-expect-error the interface is in terms of T
asInterface.push('x')
// @ts-expect-error drained strings are strings
export const wrongDrain: number[] = drain(strings)
// @ts-expect-error the interface exists only as a type
new addon.Stack()

// Members keyed by symbols, renamed and read-only members (1.8).
const ticket = new addon.Ticket(1)
export const ticketTag: string = ticket[Symbol.toStringTag]
export const punched: number = ticket.punch()
export const punches: number[] = [...ticket]
export const isTicket: boolean = addon.Ticket[Symbol.hasInstance]({ id: 1 })
// @ts-expect-error id is read-only
ticket.id = 2
// @ts-expect-error renamed: `punch` in JS
ticket.useOnce()
// A factory-only class (napi_constructor = false, 1.9).
export const voucher: addon.Voucher = addon.Voucher.issue()
export const voucherNumber: number = voucher.next().number
// @ts-expect-error its constructor is private
new addon.Voucher()
// Classes defined at run time (napi.defineClass, 1.10).
const Meter: addon.UnitClass = addon.defineUnitClass('Meter', 1)
export const km: addon.Unit = new Meter('km', 1000)
export const kmInBase: number = km.toBase(2) + km.scaled + Meter.version
export const meterBase: string = Meter.base()
// @ts-expect-error the constructor takes a symbol and a ratio
new Meter(1)

// Generator classes (1.12): instances are iterators.
const fib = new addon.Fib(10)
const step: IteratorResult<number, string | undefined> = fib.next(2)
export const fibValue: number | string | undefined = step.value
export const ended: IteratorResult<number, string | undefined> = fib.return('done')
export const restarted: IteratorResult<number, string | undefined> = new addon.Fib().throw(new Error('x'))
export const fibs: number[] = [...new addon.Fib(5)]
export const asIterator: Iterator<number, string | undefined, number> = fib
export const self: addon.Fib = fib[Symbol.iterator]()
export const letters: string[] = Array.from(new addon.Letters('abc'))
for (const letter of new addon.Letters('xyz')) letter.toUpperCase()
// @ts-expect-error next takes a number
fib.next('2')

// Generator classes and napi_extends (1.15).
const countdown = new addon.Countdown('launch', 3)
export const tape: addon.Tape = countdown
export const countdownLabel: string = countdown.label() + countdown.reads
export const countdownItems: number[] = [...countdown]
export const countdownFinal: IteratorResult<number, number | undefined> = countdown.return()
export const countdownIterator: Iterator<number, number | undefined, undefined> = countdown
const scaled = new addon.ScaledFib(3, 5)
export const scaledAsFib: addon.Fib = scaled
export const scaledStep: IteratorResult<number, string | undefined> = scaled.next(1)
export const scaledValue: number = scaled.scaled() + scaled.factor
export const scaledItems: number[] = [...scaled]
const even = new addon.EvenFib(10)
export const evenAsFib: addon.Fib = even
export const evenItems: number[] = Array.from(even)
export const evenStep: IteratorResult<number, undefined> = even.next()
export const evenHistory: string = even.history() + even.skipped
export const tagged: addon.ScaledFib = new addon.TaggedFib(1)
export const taggedTag: number = new addon.TaggedFib(2).tag
const ticker = new addon.Ticker('tick', 3)
export const tickerAsTape: addon.Tape = ticker
export const tickerStep: Promise<IteratorResult<number, number | undefined>> = ticker.next(1)
export const tickerIterator: AsyncIterator<number, number | undefined, number> = ticker
const double = new addon.DoubleTicker('double', 2)
export const doubleAsTicker: addon.Ticker = double
export const doubleName: string = double.name() + double.label()
export const doubleStep: Promise<IteratorResult<number, undefined>> = double.next()
export async function tickerItems(): Promise<number[]> {
  const items: number[] = []
  for await (const n of new addon.NamedTicker('n', 2)) items.push(n)
  for await (const n of double) items.push(n)
  return items
}
// @ts-expect-error a Countdown yields numbers
export const notStrings: string[] = [...new addon.Countdown('x', 1)]
