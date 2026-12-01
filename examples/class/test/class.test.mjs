import { test, describe } from 'node:test'
import assert from 'node:assert/strict'
import { Worker } from 'node:worker_threads'
import { addon, addonPath, gc, wasmLoaderPath } from '../load.mjs'

const { Counter, Vec2 } = addon

describe('classes', () => {
  test('constructor maps to init', () => {
    const counter = new Counter(5, 'hits')
    assert.ok(counter instanceof Counter)
    assert.equal(Counter.name, 'Counter')
    assert.equal(counter.value, 5)
    assert.equal(counter.name, 'hits')
    assert.equal(new Counter(1).name, 'counter')
  })

  test('constructor errors and misuse', () => {
    assert.throws(() => new Counter('x'), TypeError)
    assert.throws(() => Counter(1), { name: 'TypeError', message: /cannot be invoked without 'new'/ })
  })

  test('methods', () => {
    const counter = new Counter(0)
    assert.equal(counter.inc(), 1)
    assert.equal(counter.add(41), 42)
    assert.equal(counter.get(), 42)
    assert.equal(counter.describe(), 'counter=42')
    // Results that are not safe integers are refused instead of losing precision.
    assert.throws(() => counter.add(Number.MAX_SAFE_INTEGER), { name: 'RangeError', message: /not a safe integer/ })
  })

  test('integer arguments past the safe range are a RangeError, not a TypeError', () => {
    const counter = new Counter(0)
    // 2 ** 53 is a whole number, so "expected an integer" would mislead.
    assert.throws(() => counter.add(2 ** 53), { name: 'RangeError', message: /^9007199254740992 is not a safe integer/ })
    assert.throws(() => counter.add(-(2 ** 53)), { name: 'RangeError', message: /^-9007199254740992 is not a safe integer/ })
    assert.throws(() => counter.add(1.5), { name: 'TypeError', message: /expected an integer, got 1\.5/ })
    assert.throws(() => counter.add(Infinity), { name: 'TypeError', message: /expected an integer/ })
    assert.equal(counter.get(), 0)
    // The edges of the safe range, and bigint input, still convert.
    assert.equal(counter.add(Number.MAX_SAFE_INTEGER - 1), Number.MAX_SAFE_INTEGER - 1)
    assert.equal(new Counter(2n ** 40n).get(), 2 ** 40)
  })

  test('fields are accessor properties', () => {
    const counter = new Counter(1)
    counter.value = 10
    counter.step = 5
    assert.equal(counter.inc(), 15)
    assert.throws(() => { counter.value = 'x' }, TypeError)
    assert.equal(counter.value, 15)
    // Pointer-carrying fields are read-only; underscore fields are hidden.
    assert.equal(Object.getOwnPropertyDescriptor(Counter.prototype, 'name').set, undefined)
    assert.equal('_allocator' in counter, false)
    assert.deepEqual(Object.keys(Counter.prototype), ['value', 'step', 'name'])
  })

  test('static methods and returning instances', () => {
    const counter = Counter.withStep(100, 7)
    assert.ok(counter instanceof Counter)
    assert.equal(counter.inc(), 107)
  })

  test('instances as arguments', () => {
    const a = new Counter(1)
    const b = new Counter(2)
    assert.equal(addon.sumCounters(a, b), 3)
    assert.equal(b.isGreater(a), true)
    assert.throws(() => addon.sumCounters(a, {}), { name: 'TypeError', message: /expected an instance of Counter/ })
    assert.throws(() => addon.sumCounters(a, new Vec2()), { name: 'TypeError', message: /expected an instance of Counter/ })
  })

  test('accessors reject a foreign this', () => {
    const { get, set } = Object.getOwnPropertyDescriptor(Counter.prototype, 'value')
    for (const receiver of [{}, new Vec2(), Object.create(Counter.prototype), 1, null]) {
      assert.throws(() => get.call(receiver), TypeError)
      assert.throws(() => set.call(receiver, 1), TypeError)
    }
    assert.throws(() => Reflect.construct(Object, [], Counter).inc(), TypeError)
  })

  test('methods reject a foreign this', () => {
    const inc = Counter.prototype.inc
    assert.throws(() => inc.call({}), TypeError)
    assert.throws(() => inc.call(new Vec2()), TypeError)
  })

  test('members reject an object wrapped by another addon', () => {
    // V8 checks the receiver of a method, but not of a getter or setter:
    // those used to trust any wrapped pointer as a napi-zig instance.
    const { Temperature } = addon
    const fields = Object.getOwnPropertyDescriptor(Counter.prototype, 'value')
    const computed = Object.getOwnPropertyDescriptor(Temperature.prototype, 'fahrenheit')
    const readOnly = Object.getOwnPropertyDescriptor(Temperature.prototype, 'isFreezing')
    const expected = { name: 'TypeError', message: /expected an instance of (Counter|Temperature)|Illegal invocation|incompatible/ }
    const foreign = addon.foreignWrapped()
    assert.throws(() => fields.get.call(foreign), expected)
    assert.throws(() => fields.set.call(foreign, 1), expected)
    assert.throws(() => computed.get.call(foreign), expected)
    assert.throws(() => computed.set.call(foreign, 1), expected)
    assert.throws(() => readOnly.get.call(foreign), expected)
    assert.throws(() => Counter.prototype.inc.call(foreign), TypeError)
    // The same object reached through the prototype chain.
    const disguised = Object.setPrototypeOf(addon.foreignWrapped(), Counter.prototype)
    assert.throws(() => disguised.value, expected)
    assert.throws(() => { disguised.value = 2 }, expected)
    assert.throws(() => Object.setPrototypeOf(addon.foreignWrapped(), Temperature.prototype).fahrenheit, expected)
    // Static accessors take no receiver: any receiver reads the class's value.
    const precision = Object.getOwnPropertyDescriptor(Temperature, 'precision')
    assert.equal(precision.get.call(foreign), Temperature.precision)
  })

  test('classes without init are built from their fields', () => {
    const v = new Vec2({ x: 3, y: 4 })
    assert.equal(v.length(), 5)
    v.scale(2)
    assert.deepEqual([v.x, v.y], [6, 8])
    const zero = new Vec2()
    assert.deepEqual([zero.x, zero.y], [0, 0])
    const total = v.plus(new Vec2({ x: 1 }))
    assert.ok(total instanceof Vec2)
    assert.deepEqual([total.x, total.y], [7, 8])
  })

  test('deinit runs when instances are collected', async () => {
    const before = Counter.liveCount()
    ;(() => {
      for (let i = 0; i < 50; i++) new Counter(i, 'temp')
    })()
    assert.equal(Counter.liveCount(), before + 50)
    for (let attempt = 0; attempt < 50 && Counter.liveCount() > before; attempt++) {
      gc()
      await new Promise((resolve) => setImmediate(resolve))
    }
    assert.ok(Counter.liveCount() <= before, `expected finalizers to run, live=${Counter.liveCount()} before=${before}`)
  })

  test('the addon can be loaded in worker threads', async () => {
    const results = await Promise.all([1, 2].map((id) => new Promise((resolve, reject) => {
      const worker = new Worker(
        `const { parentPort, workerData } = require('node:worker_threads')
         // (A wasm build: an instance of the module per worker, as emnapi does.)
         const addon = workerData.wasmLoaderPath ? require(workerData.wasmLoaderPath)(workerData.addonPath) : require(workerData.addonPath)
         const counter = addon.Counter.withStep(workerData.id, 10)
         counter.inc()
         parentPort.postMessage({ value: counter.value })`,
        { eval: true, workerData: { addonPath, wasmLoaderPath, id } },
      )
      worker.once('message', resolve)
      worker.once('error', reject)
    })))
    assert.deepEqual(results, [{ value: 11 }, { value: 12 }])
  })
})
