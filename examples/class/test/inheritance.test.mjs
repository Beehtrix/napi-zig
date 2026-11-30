import { test, describe } from 'node:test'
import assert from 'node:assert/strict'
import { addon, gc, runtime, wasm } from '../load.mjs'

const { Temperature, Animal, Dog, Leash } = addon

async function collectUntil(condition) {
  for (let attempt = 0; attempt < 30 && !condition(); attempt++) {
    gc()
    await new Promise((resolve) => setImmediate(resolve))
  }
  return condition()
}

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
    // Known limitation: V8 under Node.js ties each native method to its own
    // class, so the base's function objects cannot be borrowed for a derived
    // instance. (Derived instances get their own copies of inherited
    // methods.) Bun, Deno and emnapi (WebAssembly) do not, and napi-zig's
    // own receiver check accepts a derived instance.
    if (runtime === 'node' && !wasm) {
      assert.throws(() => Animal.prototype.describe.call(new Dog('Rex')), TypeError)
    } else {
      assert.equal(Animal.prototype.describe.call(new Dog('Rex')), 'Rex has 4 legs')
    }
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
    // The leash is only reachable through `holder` (a heap object), and
    // only touched in short-lived frames: Bun's collector scans the stack
    // conservatively and could otherwise keep it alive.
    const holder = { leash: (() => new Leash(new Dog('Ghost'), 1))() }
    for (let i = 0; i < 5; i++) {
      gc()
      await new Promise((resolve) => setImmediate(resolve))
    }
    assert.equal(Animal.liveCount(), before + 1, 'the dog is only reachable through the native reference')
    assert.equal((() => holder.leash.dog.name)(), 'Ghost')
    holder.leash = null
    assert.ok(await collectUntil(() => Animal.liveCount() <= before), 'releasing the leash releases the dog')
  })
})
