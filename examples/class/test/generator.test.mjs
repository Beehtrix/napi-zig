import { test, describe } from 'node:test'
import assert from 'node:assert/strict'
import { addon, gc, runtime } from '../load.mjs'

const { Fib, Letters } = addon

// The prototype every built-in iterator inherits from (`Iterator.prototype`
// where that global exists; Node.js 20 lacks it, and the helpers).
const IteratorPrototype = Object.getPrototypeOf(Object.getPrototypeOf([][Symbol.iterator]()))

async function collectUntil(condition) {
  for (let attempt = 0; attempt < 40 && !condition(); attempt++) {
    gc()
    await new Promise((resolve) => setTimeout(resolve, 1))
  }
  return condition()
}

describe('generator classes (napi_iterator = .sync)', () => {
  test('instances are iterators', () => {
    const fib = new Fib()
    assert.deepEqual(fib.next(), { value: 1, done: false })
    assert.deepEqual(fib.next(), { value: 1, done: false })
    assert.deepEqual(fib.next(), { value: 2, done: false })
    assert.equal(fib[Symbol.iterator](), fib)
    assert.deepEqual([...new Fib(6)], [1, 1, 2, 3, 5, 8])
    const seen = []
    for (const n of new Fib(3)) seen.push(n)
    assert.deepEqual(seen, [1, 1, 2])
    assert.deepEqual(Array.from(new Letters('zig')), ['z', 'i', 'g'])
  })

  test('next(value) passes the value to the hook', () => {
    const fib = new Fib()
    assert.deepEqual(fib.next(3), { value: 3, done: false })
    assert.deepEqual(fib.next(), { value: 5, done: false })
  })

  test('the end, and next() after it', () => {
    const fib = new Fib(1)
    assert.deepEqual(fib.next(), { value: 1, done: false })
    assert.deepEqual(fib.next(), { done: true })
    assert.deepEqual(fib.next(), { done: true })
    const letters = new Letters('a')
    letters.next()
    assert.deepEqual(letters.next(), { done: true })
  })

  test('return() runs the ret hook once and closes the generator', () => {
    const fib = new Fib()
    fib.next()
    assert.deepEqual(fib.return('bye'), { value: 'BYE', done: true })
    assert.deepEqual(fib.next(), { done: true })
    // Closed: the hook is not called again, the value is handed back.
    assert.deepEqual(fib.return('again'), { value: 'again', done: true })
    assert.deepEqual(new Fib().return(), { done: true })
    assert.equal(fib.history(), 'return;')
  })

  test('return() without a hook', () => {
    const letters = new Letters('abc')
    assert.deepEqual(letters.next(), { value: 'a', done: false })
    assert.deepEqual(letters.return(), { done: true })
    assert.deepEqual(letters.next(), { done: true })
    assert.deepEqual(new Letters('x').return(7), { value: 7, done: true })
  })

  test('throw() goes to the throw hook: an item, or the value thrown back', () => {
    const fib = new Fib()
    fib.next()
    fib.next()
    fib.next()
    // A string restarts the sequence: the generator goes on.
    assert.deepEqual(fib.throw('restart'), { value: 1, done: false })
    assert.deepEqual(fib.next(), { value: 1, done: false })
    const error = new RangeError('stop')
    assert.throws(() => fib.throw(error), (thrown) => thrown === error)
    assert.deepEqual(fib.next(), { done: true })
    assert.equal(fib.history(), 'throw;throw;')
    // Once closed, throw() throws the value without calling the hook.
    assert.throws(() => fib.throw('restart'), (thrown) => thrown === 'restart')
    assert.equal(fib.history(), 'throw;throw;')
  })

  test('throw() without a hook closes the generator and throws the value', () => {
    for (const value of [new Error('boom'), 'text', 42, undefined, null, Symbol('s')]) {
      const letters = new Letters('abc')
      letters.next()
      assert.throws(() => letters.throw(value), (thrown) => thrown === value)
      assert.deepEqual(letters.next(), { done: true })
    }
  })

  test('a failing hook closes the generator; a bad argument does not', () => {
    assert.throws(() => new Fib().next('x'), TypeError)
    const fib = new Fib()
    assert.throws(() => fib.next('x'), TypeError)
    assert.deepEqual(fib.next(), { value: 1, done: false }, 'an argument that does not convert changes nothing')
    assert.throws(() => fib.next(100), { code: 'TooBig' })
    assert.deepEqual(fib.next(), { done: true })
  })

  test('prototype chain, iterator helpers and other members', () => {
    const fib = new Fib()
    assert.equal(Object.getPrototypeOf(fib), Fib.prototype)
    assert.equal(Object.getPrototypeOf(Fib.prototype), IteratorPrototype)
    assert.equal(JSON.stringify(fib), '[0,1]')
    assert.equal(typeof fib.history, 'function')
    assert.equal(fib.limit, 0)
    if (typeof Iterator === 'function') {
      assert.ok(fib instanceof Iterator)
      assert.deepEqual(new Fib().drop(3).filter((n) => n % 2 === 0).take(3).toArray(), [8, 34, 144])
      assert.deepEqual(new Letters('abc').map((s) => s.toUpperCase()).toArray(), ['A', 'B', 'C'])
    }
    // The hooks are not methods of their own.
    assert.equal(fib.ret, undefined)
  })

  test('JS subclasses', () => {
    class Child extends Fib {
      twice() {
        return [this.next().value, this.next().value]
      }
    }
    Object.freeze(Child.prototype)
    const child = new Child(0)
    assert.deepEqual(child.twice(), [1, 1])
    assert.deepEqual(child.next(), { value: 2, done: false })
    assert.equal(Object.getPrototypeOf(Child.prototype), Fib.prototype)
  })

  test('a foreign receiver is rejected', () => {
    const { next } = new Fib()
    assert.throws(() => next.call({}), TypeError)
    assert.throws(() => next.call(undefined), TypeError)
    assert.throws(() => Fib.prototype.throw.call(new Letters('a'), 1), TypeError)
  })

  test('instances are collected', async () => {
    if (runtime === 'bun') return // (Bun collects on its own schedule)
    await collectUntil(() => addon.liveFibs() === 0)
    const before = addon.liveFibs()
    for (let i = 0; i < 20; i++) [...new Fib(5)]
    assert.ok(await collectUntil(() => addon.liveFibs() <= before), `live=${addon.liveFibs()} before=${before}`)
  })
})
