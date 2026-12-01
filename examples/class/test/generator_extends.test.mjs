import { test, describe } from 'node:test'
import assert from 'node:assert/strict'
import { addon, gc, runtime, wasm } from '../load.mjs'

const { Tape, Fib, Countdown, ScaledFib, EvenFib, TaggedFib, Ticker, NamedTicker, DoubleTicker } = addon

const IteratorPrototype = Object.getPrototypeOf(Object.getPrototypeOf([][Symbol.iterator]()))

// V8 under Node.js ties each native method to the class that defined it,
// so a base's method cannot be borrowed for a derived instance (see
// inheritance.test.mjs); Bun, Deno and emnapi allow it.
const borrowsBaseMethods = !(runtime === 'node' && !wasm)

async function collectUntil(condition) {
  for (let attempt = 0; attempt < 40 && !condition(); attempt++) {
    gc()
    await new Promise((resolve) => setTimeout(resolve, 1))
  }
  return condition()
}

function prototypes(object) {
  const chain = []
  for (let p = Object.getPrototypeOf(object); p !== null; p = Object.getPrototypeOf(p)) chain.push(p)
  return chain
}

async function collect(iterable) {
  const items = []
  for await (const item of iterable) items.push(item)
  return items
}

describe('generator classes and napi_extends (1.15): sync', () => {
  test('a generator class that extends a plain class', () => {
    const countdown = new Countdown('launch', 3)
    assert.ok(countdown instanceof Countdown)
    assert.ok(countdown instanceof Tape)
    // The base's prototype chain wins: no %IteratorPrototype% in it.
    assert.equal(Object.getPrototypeOf(Countdown.prototype), Tape.prototype)
    assert.equal(Object.getPrototypeOf(Countdown), Tape)
    assert.equal(prototypes(countdown).includes(IteratorPrototype), false)
    assert.equal(countdown[Symbol.iterator](), countdown)
    assert.deepEqual([...countdown], [3, 2, 1])
    assert.deepEqual(countdown.next(), { done: true })
    assert.equal(countdown.reads, 3, 'next() ran on the embedded base')
    assert.equal(countdown.label(), 'launch')
    const seen = []
    for (const n of new Countdown('loop', 2)) seen.push(n)
    assert.deepEqual(seen, [2, 1])
    if (typeof Iterator === 'function' && typeof Iterator.from === 'function') {
      // The helpers are one wrapper away.
      assert.deepEqual(Iterator.from(new Countdown('x', 4)).map((n) => n * 10).toArray(), [40, 30, 20, 10])
    }
  })

  test('return() and throw() on a generator class that extends a plain class', () => {
    const countdown = new Countdown('r', 5)
    countdown.next()
    assert.deepEqual(countdown.return(), { value: 4, done: true })
    assert.deepEqual(countdown.next(), { done: true })
    assert.deepEqual(countdown.return(9), { value: 9, done: true })
    const thrown = new Countdown('t', 5)
    const error = new Error('stop')
    assert.throws(() => thrown.throw(error), (e) => e === error)
    assert.deepEqual(thrown.next(), { done: true })
    // A loop that breaks calls return().
    const broken = new Countdown('b', 5)
    for (const n of broken) if (n === 4) break
    assert.deepEqual(broken.next(), { done: true })
    assert.equal(broken.reads, 2)
  })

  test('a plain class that extends a generator class inherits the protocol', () => {
    const scaled = new ScaledFib(3, 5)
    assert.ok(scaled instanceof ScaledFib)
    assert.ok(scaled instanceof Fib)
    assert.deepEqual(prototypes(scaled).slice(0, 3), [ScaledFib.prototype, Fib.prototype, IteratorPrototype])
    assert.equal(scaled[Symbol.iterator](), scaled)
    assert.deepEqual(scaled.next(2), { value: 2, done: false })
    assert.equal(scaled.scaled(), 6)
    assert.deepEqual([...scaled], [3, 5])
    assert.deepEqual(scaled.next(), { done: true })
    // Fib's hooks, on the embedded Fib.
    const other = new ScaledFib(1)
    other.next()
    assert.deepEqual(other.throw('restart'), { value: 1, done: false })
    assert.deepEqual(other.return('bye'), { value: 'BYE', done: true })
    assert.deepEqual(other.next(), { done: true })
    assert.equal(other.history(), 'throw;return;')
    assert.equal(JSON.stringify(other), '[1,1]')
    if (typeof Iterator === 'function') {
      assert.ok(scaled instanceof Iterator)
      assert.deepEqual(new ScaledFib(2).drop(3).take(3).toArray(), [3, 5, 8])
    }
  })

  test('a generator class that extends a generator class', () => {
    const even = new EvenFib(10)
    assert.ok(even instanceof Fib)
    assert.deepEqual(prototypes(even).slice(0, 3), [EvenFib.prototype, Fib.prototype, IteratorPrototype])
    assert.equal(Object.hasOwn(EvenFib.prototype, 'next'), true)
    assert.deepEqual([...even], [2, 8, 34])
    assert.equal(even.skipped, 7)
    assert.deepEqual(even.next(), { done: true })
    // Its own return() (no ret hook) and throw() hook; Fib's other methods.
    const other = new EvenFib()
    assert.deepEqual(other.next(), { value: 2, done: false })
    assert.deepEqual(other.return('x'), { value: 'x', done: true })
    assert.deepEqual(other.next(), { done: true })
    assert.equal(other.history(), '', "Fib's ret hook did not run")
    const thrown = new EvenFib()
    thrown.next()
    const error = new RangeError('no')
    assert.throws(() => thrown.throw(error), (e) => e === error)
    assert.equal(thrown.skipped, 0)
    assert.deepEqual(thrown.next(), { done: true })
    if (typeof Iterator === 'function') {
      assert.deepEqual(new EvenFib().map((n) => n / 2).take(3).toArray(), [1, 4, 17])
    }
  })

  test("each generator class in the chain has its own state", () => {
    const even = new EvenFib()
    if (!borrowsBaseMethods) {
      assert.throws(() => Fib.prototype.next.call(even), TypeError)
      return
    }
    // Fib's members run Fib's hooks on the embedded Fib, with Fib's state.
    assert.deepEqual(Fib.prototype.next.call(even), { value: 1, done: false })
    assert.deepEqual(even.next(), { value: 2, done: false })
    assert.deepEqual(Fib.prototype.return.call(even, 'base'), { value: 'BASE', done: true })
    assert.deepEqual(Fib.prototype.next.call(even), { done: true })
    assert.deepEqual(even.next(), { value: 8, done: false }, "EvenFib's iteration goes on")
    assert.deepEqual(even.return(), { done: true })
    assert.deepEqual(even.next(), { done: true })
  })

  test('three levels: a plain class that extends one that extends a generator class', () => {
    const tagged = new TaggedFib(7)
    assert.ok(tagged instanceof ScaledFib)
    assert.ok(tagged instanceof Fib)
    assert.equal(tagged.tag, 7)
    assert.deepEqual([tagged.next(), tagged.next(), tagged.next()], [
      { value: 1, done: false },
      { value: 1, done: false },
      { value: 2, done: false },
    ])
    assert.equal(tagged.scaled(), 20)
    assert.deepEqual(tagged.return('end'), { value: 'END', done: true })
    assert.deepEqual(tagged.next(), { done: true })
  })

  test('JS subclasses of derived generator classes', () => {
    class Shout extends Countdown {
      *loud() {
        for (const n of this) yield `${n}!`
      }
    }
    const shout = new Shout('s', 3)
    assert.deepEqual([...shout.loud()], ['3!', '2!', '1!'])
    assert.ok(shout instanceof Tape)
    class Halves extends ScaledFib {}
    assert.deepEqual([...new Halves(1, 4)], [1, 1, 2, 3])
  })

  test('a foreign receiver is rejected', () => {
    assert.throws(() => Countdown.prototype.next.call(new Tape('x')), TypeError)
    assert.throws(() => Countdown.prototype.return.call(new Fib()), TypeError)
    assert.throws(() => EvenFib.prototype.next.call(new Fib()), TypeError)
    assert.throws(() => EvenFib.prototype.throw.call({}, 1), TypeError)
  })

  test('instances are collected; the most derived deinit runs', async () => {
    if (runtime === 'bun') return // (Bun collects on its own schedule)
    await collectUntil(() => false)
    const tapes = Tape.liveCount()
    const fibs = addon.liveFibs()
    ;(() => {
      for (let i = 0; i < 10; i++) {
        ;[...new Countdown(`c${i}`, 3)]
        ;[...new ScaledFib(2, 4)]
        ;[...new EvenFib(6)]
        new TaggedFib(i).next()
      }
    })()
    assert.ok(await collectUntil(() => Tape.liveCount() <= tapes && addon.liveFibs() <= fibs), `tapes=${Tape.liveCount()}/${tapes} fibs=${addon.liveFibs()}/${fibs}`)
  })
})

describe('generator classes and napi_extends (1.15): async', () => {
  test('an async generator class that extends a plain class', async () => {
    const ticker = new Ticker('tick', 3)
    assert.ok(ticker instanceof Tape)
    assert.equal(Object.getPrototypeOf(Ticker.prototype), Tape.prototype)
    assert.equal(ticker[Symbol.asyncIterator](), ticker)
    assert.equal(ticker.label(), 'tick')
    assert.deepEqual(await collect(ticker), [3, 2, 1])
    assert.deepEqual(await ticker.next(), { value: undefined, done: true })
    const skipping = new Ticker('skip', 10)
    assert.deepEqual(await skipping.next(4), { value: 6, done: false })
    assert.deepEqual(await skipping.return(), { value: 5, done: true })
    assert.deepEqual(await skipping.next(), { value: undefined, done: true })
    assert.equal(skipping.steps(), 2)
    // Requests queue and are answered in order.
    const queued = new Ticker('q', 2)
    assert.deepEqual(await Promise.all([queued.next(), queued.next(), queued.next()]), [
      { value: 2, done: false },
      { value: 1, done: false },
      { value: undefined, done: true },
    ])
    const thrown = new Ticker('t', 2)
    const error = new Error('stop')
    await assert.rejects(thrown.throw(error), (e) => e === error)
    assert.deepEqual(await thrown.next(), { value: undefined, done: true })
  })

  test('a plain class that extends an async generator class', async () => {
    const named = new NamedTicker('n', 3)
    assert.ok(named instanceof Ticker)
    assert.ok(named instanceof Tape)
    assert.equal(named.name(), 'ticker n')
    assert.equal(named.label(), 'n')
    const seen = []
    for await (const n of named) {
      seen.push(n)
      if (n === 2) break
    }
    assert.deepEqual(seen, [3, 2])
    assert.deepEqual(await named.next(), { value: undefined, done: true })
    assert.equal(named.steps(), 3, 'two next steps, then return()')
  })

  test('an async generator class that extends another', async () => {
    const double = new DoubleTicker('d', 3)
    assert.ok(double instanceof NamedTicker)
    assert.ok(double instanceof Ticker)
    assert.equal(double.name(), 'ticker d')
    assert.deepEqual(prototypes(double).slice(0, 4), [DoubleTicker.prototype, NamedTicker.prototype, Ticker.prototype, Tape.prototype])
    assert.deepEqual(await double.next(), { value: 6, done: false })
    // The throw hook survives the first error, not the second.
    assert.deepEqual(await double.throw(new Error('once')), { value: 0, done: false })
    assert.deepEqual(await double.next(), { value: 4, done: false })
    const error = new Error('twice')
    await assert.rejects(double.throw(error), (e) => e === error)
    assert.deepEqual(await double.next(), { value: undefined, done: true })
    assert.deepEqual(await collect(new DoubleTicker('c', 2)), [4, 2])
    // Without a ret hook, return() ends it at once.
    const returned = new DoubleTicker('r', 5)
    assert.deepEqual(await returned.return(7), { value: 7, done: true })
    assert.deepEqual(await returned.next(), { value: undefined, done: true })
  })

  test("the base's engine is separate from the derived class's", async () => {
    const double = new DoubleTicker('e', 6)
    if (!borrowsBaseMethods) {
      assert.throws(() => Ticker.prototype.next.call(double), TypeError)
      return
    }
    assert.deepEqual(await double.next(), { value: 12, done: false })
    assert.deepEqual(await Ticker.prototype.next.call(double), { value: 5, done: false })
    assert.deepEqual(await Ticker.prototype.return.call(double), { value: 4, done: true })
    assert.deepEqual(await Ticker.prototype.next.call(double), { value: undefined, done: true })
    assert.deepEqual(await double.next(), { value: 8, done: false }, "DoubleTicker's iteration goes on")
  })

  test('a foreign receiver is rejected', async () => {
    assert.throws(() => Ticker.prototype.next.call(new Tape('x')), TypeError)
    assert.throws(() => DoubleTicker.prototype.next.call(new Ticker('t', 1)), TypeError)
    assert.throws(() => DoubleTicker.prototype.return.call(new Countdown('c', 1)), TypeError)
  })

  test('instances are collected once their steps are over', async () => {
    if (runtime === 'bun') return // (Bun collects on its own schedule)
    await collectUntil(() => false)
    const before = Tape.liveCount()
    await (async () => {
      for (let i = 0; i < 5; i++) {
        await collect(new Ticker(`t${i}`, 2))
        await new NamedTicker(`n${i}`, 3).next()
        const double = new DoubleTicker(`d${i}`, 4)
        await Promise.all([double.next(), double.next()])
        // (After the steps above: the two engines share the value.)
        if (borrowsBaseMethods) await Ticker.prototype.next.call(double)
        new DoubleTicker(`unused${i}`, 1)
        // Dropped with a request still queued: the step holds the instance.
        new Ticker(`queued${i}`, 3).next()
      }
    })()
    assert.ok(await collectUntil(() => Tape.liveCount() <= before), `live=${Tape.liveCount()} before=${before}`)
  })
})
