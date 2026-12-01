import { test, describe } from 'node:test'
import assert from 'node:assert/strict'
import { Worker } from 'node:worker_threads'
import { addon, addonPath, wasm } from '../load.mjs'

describe('classes and properties defined at run time (1.10)', () => {
  test('napi.defineClass: constructor, methods, bound accessors, statics', () => {
    const Meter = addon.defineUnitClass('Meter', 1)
    assert.equal(typeof Meter, 'function')
    assert.equal(Meter.name, 'Meter')
    const km = new Meter('km', 1000)
    assert.ok(km instanceof Meter)
    assert.equal(km.symbol, 'km')
    assert.equal(km.toBase(2.5), 2500)
    assert.equal(km.system, 'metric')
    assert.equal(km.scaled, 1000)
    assert.equal(Meter.base(), 'base x1')
    assert.equal(Meter.version, 1)
    assert.throws(() => {
      'use strict'
      Meter.version = 2
    }, TypeError)
    // Methods live on the prototype, the static ones on the constructor.
    assert.deepEqual(Object.getOwnPropertyNames(Meter.prototype).sort(), ['constructor', 'scaled', 'system', 'toBase'])
    assert.equal(Object.getOwnPropertyDescriptor(Meter.prototype, 'toBase').enumerable, false)
    assert.equal(Object.getOwnPropertyDescriptor(Meter.prototype, 'scaled').enumerable, true)
    // Arguments are converted like an export's.
    assert.throws(() => new Meter(1, 2), { name: 'TypeError', message: /expected string, got number/ })
    assert.throws(() => km.toBase('x'), TypeError)
  })

  test('bound data is shared by the class and outlives it', () => {
    const Gram = addon.defineUnitClass('Gram', 2)
    const kg = new Gram('kg', 1000)
    const mg = new Gram('mg', 0.001)
    assert.equal(kg.scaled, 2000)
    kg.scaled = 3 // the setter changes the bound scale
    assert.equal(mg.scaled, 0.003)
    assert.equal(Gram.base(), 'base x3')
    assert.throws(() => {
      kg.scaled = -1
    }, { code: 'FactorMustBePositive' })
    // An accessor taken off the prototype keeps working on its own.
    const { get } = Object.getOwnPropertyDescriptor(Gram.prototype, 'scaled')
    assert.equal(get.call({ ratio: 10 }), 30)
    // Each call makes a distinct class with its own data.
    const Other = addon.defineUnitClass('Gram', 5)
    assert.notEqual(Other, Gram)
    assert.equal(new Other('t', 1).scaled, 5)
    assert.equal(kg instanceof Other, false)
  })

  test('napi.defineProperties: accessors, symbol keys and attributes on an object', () => {
    const object = { tag: 1 }
    addon.decorate(object, 'box')
    assert.equal(object.label, 'box')
    assert.equal(object[Symbol.for('class.example.label')], 'box')
    assert.equal(object.isTagged(), true)
    assert.deepEqual(Object.keys(object), ['tag', 'label'])
    assert.equal(Object.getOwnPropertyDescriptor(object, 'isTagged').writable, false)
    const plain = {}
    addon.decorate(plain, 'other')
    assert.equal(plain.isTagged(), false)
    assert.equal(plain.label, 'other')
    assert.equal(object.label, 'box')
  })

  // The data is released with the env that bound it: a worker's when the
  // worker ends. (A wasm build loads an instance per worker, whose counter
  // the main thread cannot see.)
  test('bound data is released when its env is torn down', { skip: wasm && 'separate instance per worker' }, async () => {
    const before = addon.releasedScales()
    await new Promise((resolve, reject) => {
      const worker = new Worker(
        `const addon = require(${JSON.stringify(addonPath)})
         for (let i = 0; i < 3; i++) new (addon.defineUnitClass('U' + i, i + 1))('u', 1).toBase(1)`,
        { eval: true },
      )
      worker.once('error', reject)
      worker.once('exit', resolve)
    })
    assert.equal(addon.releasedScales() - before, 3)
  })
})
