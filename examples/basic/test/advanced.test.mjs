import { test, describe } from 'node:test'
import assert from 'node:assert/strict'
import vm from 'node:vm'
import v8 from 'node:v8'
import { Worker } from 'node:worker_threads'
import { addon, addonPath } from './load.mjs'

const { Temperature, Animal, Dog, Leash } = addon

v8.setFlagsFromString('--expose-gc')
const gc = vm.runInNewContext('gc')

async function collectUntil(condition) {
  for (let attempt = 0; attempt < 30 && !condition(); attempt++) {
    gc()
    await new Promise((resolve) => setImmediate(resolve))
  }
  return condition()
}

describe('computed properties', () => {
  test('getters and setters from napi_accessors', () => {
    const t = new Temperature(100)
    assert.equal(t.fahrenheit, 212)
    t.fahrenheit = 32
    assert.equal(t.celsius, 0)
    assert.equal(t.isFreezing, true)
    assert.deepEqual(Object.keys(Temperature.prototype), ['celsius', 'fahrenheit', 'isFreezing'])
  })

  test('setter errors throw, getter-only properties are read-only', () => {
    const t = new Temperature(20)
    assert.throws(() => { t.fahrenheit = -500 }, { code: 'BelowAbsoluteZero' })
    assert.throws(() => { t.fahrenheit = 'hot' }, TypeError)
    assert.equal(t.celsius, 20)
    assert.equal(Object.getOwnPropertyDescriptor(Temperature.prototype, 'isFreezing').set, undefined)
    assert.equal(typeof Temperature.prototype.getFahrenheit, 'undefined', 'private accessor functions are not methods')
  })

  test('returning *T yields the same JS object', () => {
    const t = new Temperature(1)
    assert.equal(t.warm(2), t)
    assert.equal(t.warm(1).warm(1).celsius, 5)
  })
})

describe('inheritance', () => {
  test('derived classes extend their base in JS', () => {
    const dog = new Dog('Rex')
    assert.ok(dog instanceof Dog)
    assert.ok(dog instanceof Animal)
    assert.equal(Object.getPrototypeOf(Dog.prototype), Animal.prototype)
    assert.equal(Object.getPrototypeOf(Dog), Animal)
  })

  test('base fields and methods work on derived instances', () => {
    const dog = new Dog('Rex')
    assert.equal(dog.name, 'Rex')
    assert.equal(dog.legs, 4)
    dog.legs = 3
    dog.rename('Tripod')
    assert.equal(dog.name, 'Tripod')
    assert.equal(dog.learn(), 1)
    assert.equal(dog.tricks, 1)
    assert.equal('animal' in dog, false, 'the embedded base is not a property')
  })

  test('overrides and statics', () => {
    const dog = new Dog('Rex')
    dog.learn()
    assert.equal(dog.describe(), 'Rex the dog knows 1 tricks')
    assert.equal(new Animal('Spider', 8).describe(), 'Spider has 8 legs')
    assert.equal(Dog.kingdom(), 'animalia')
  })

  test('a derived instance is accepted where the base is expected, not vice versa', () => {
    assert.equal(addon.legCount(new Dog('Rex')), 4)
    assert.equal(addon.legCount(new Animal('Bird', 2)), 2)
    assert.throws(() => new Leash(new Animal('Cat', 4), 1), { name: 'TypeError', message: /expected an instance of Dog/ })
    assert.throws(() => addon.legCount(new Temperature(1)), { name: 'TypeError', message: /expected an instance of Animal/ })
  })

  test('derived methods reject base instances as this', () => {
    const animal = new Animal('Cat', 4)
    assert.throws(() => Dog.prototype.learn.call(animal), TypeError)
    assert.throws(() => Dog.prototype.describe.call(animal), TypeError)
    assert.throws(() => Object.getOwnPropertyDescriptor(Dog.prototype, 'tricks').get.call(animal), TypeError)
    // Known limitation: V8 ties each native method to its own class, so the
    // base's function objects cannot be borrowed for a derived instance.
    // (Derived instances get their own copies of inherited methods.)
    assert.throws(() => Animal.prototype.describe.call(new Dog('Rex')), TypeError)
  })

  test('JS subclasses of native classes', () => {
    class Puppy extends Dog {
      learn() {
        return super.learn() * 10
      }
    }
    const puppy = new Puppy('Bit')
    assert.equal(puppy.learn(), 10)
    assert.equal(puppy.name, 'Bit')
    assert.equal(addon.legCount(puppy), 4)
  })

  test('base deinit runs for derived instances', async () => {
    const before = Animal.liveCount()
    ;(() => {
      for (let i = 0; i < 20; i++) new Dog(`dog ${i}`)
    })()
    assert.equal(Animal.liveCount(), before + 20)
    assert.ok(await collectUntil(() => Animal.liveCount() <= before), `live=${Animal.liveCount()} before=${before}`)
  })
})

describe('Reference(T)', () => {
  test('exposes the referenced instance', () => {
    const dog = new Dog('Rex')
    const leash = new Leash(dog, 2.5)
    assert.equal(leash.dog, dog)
    assert.equal(leash.length, 2.5)
    assert.equal(leash.teach(), 1)
    assert.equal(dog.tricks, 1)
  })

  test('keeps the instance alive until the holder is collected', async () => {
    // Settle garbage left by earlier tests so the count is a real baseline.
    await collectUntil(() => false)
    const before = Animal.liveCount()
    let leash = (() => new Leash(new Dog('Ghost'), 1))()
    for (let i = 0; i < 5; i++) {
      gc()
      await new Promise((resolve) => setImmediate(resolve))
    }
    assert.equal(Animal.liveCount(), before + 1, 'the dog is only reachable through the native reference')
    assert.equal(leash.dog.name, 'Ghost')
    leash = null
    assert.ok(await collectUntil(() => Animal.liveCount() <= before), 'releasing the leash releases the dog')
  })
})

describe('Iterator', () => {
  test('is a lazy JS iterable', () => {
    assert.deepEqual([...addon.fibonacci(10)], [0, 1, 1, 2, 3, 5, 8, 13, 21, 34])
    assert.deepEqual(Array.from(addon.fibonacci(0)), [])
    const it = addon.fibonacci(2)
    assert.equal(it[Symbol.iterator](), it)
    assert.deepEqual(it.next(), { value: 0, done: false })
    assert.deepEqual(it.next(), { value: 1, done: false })
    assert.deepEqual(it.next(), { value: undefined, done: true })
    assert.deepEqual(it.next(), { value: undefined, done: true })
  })

  test('for...of with early exit', () => {
    const seen = []
    for (const n of addon.fibonacci(1_000_000)) {
      if (n > 50) break
      seen.push(n)
    }
    assert.deepEqual(seen, [0, 1, 1, 2, 3, 5, 8, 13, 21, 34])
  })

  test('allocating items, errors, and a detached next', () => {
    assert.deepEqual([...addon.upperWords('to be or not')], ['TO', 'BE', 'OR', 'NOT'])
    const it = addon.upperWords('ok boom never')
    assert.equal(it.next().value, 'OK')
    assert.throws(() => it.next(), { code: 'Boom' })
    assert.equal(it.next().done, true, 'an iterator that failed is finished')
    const { next } = addon.fibonacci(3)
    assert.throws(() => next(), { name: 'TypeError', message: /incompatible receiver/ })
  })

  test('deinit runs when the iterator is collected', async () => {
    const before = addon.liveWordIterators()
    ;(() => {
      for (let i = 0; i < 20; i++) addon.upperWords('a b c').next()
    })()
    assert.ok(await collectUntil(() => addon.liveWordIterators() <= before))
  })
})

describe('AbortSignal cancellation', () => {
  const FOREVER = 2 ** 40

  test('without a signal the task completes', async () => {
    assert.equal(await addon.spin(1000), 1000)
    assert.equal(await addon.spin(1000, null), 1000)
    assert.equal(await addon.spin(1000, new AbortController().signal), 1000)
  })

  test('an already aborted signal rejects without running', async () => {
    await assert.rejects(addon.spin(FOREVER, AbortSignal.abort()), { name: 'AbortError' })
    const reason = new Error('nope')
    await assert.rejects(addon.spin(FOREVER, AbortSignal.abort(reason)), (err) => err === reason)
  })

  test('aborting stops a running task through its CancelToken', async () => {
    const controller = new AbortController()
    const started = Date.now()
    const promise = addon.spin(FOREVER, controller.signal)
    setTimeout(() => controller.abort(), 20)
    await assert.rejects(promise, { name: 'AbortError' })
    assert.ok(Date.now() - started < 5000, 'the worker should stop promptly')
  })

  test('queued tasks are cancelled before they start', async () => {
    const controller = new AbortController()
    // More tasks than the libuv pool has threads: some never get to run.
    const promises = Array.from({ length: 16 }, () => addon.spin(FOREVER, controller.signal))
    setTimeout(() => controller.abort(new RangeError('too slow')), 20)
    const results = await Promise.allSettled(promises)
    assert.ok(results.every((r) => r.status === 'rejected' && r.reason instanceof RangeError && r.reason.message === 'too slow'))
  })

  test('AbortSignal.timeout', async () => {
    await assert.rejects(addon.spin(FOREVER, AbortSignal.timeout(20)), { name: 'TimeoutError' })
  })

  test('rejects non-signals', () => {
    assert.throws(() => addon.spin(1, {}), { name: 'TypeError', message: /expected an AbortSignal/ })
  })
})

describe('env cleanup hooks', () => {
  test('run when a worker thread shuts down', async () => {
    const before = addon.teardownCount()
    await new Promise((resolve, reject) => {
      const worker = new Worker(
        `require(require('node:worker_threads').workerData).trackTeardown()`,
        { eval: true, workerData: addonPath },
      )
      worker.once('error', reject)
      worker.once('exit', resolve)
    })
    assert.equal(addon.teardownCount(), before + 1)
  })
})
