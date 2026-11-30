import { test, describe } from 'node:test'
import assert from 'node:assert/strict'
import { addon, runtime } from '../load.mjs'

const { Ticket } = addon

describe('napi_members: symbol keys and attributes (1.8)', () => {
  test('well-known symbols name the protocols', () => {
    const ticket = new Ticket(7)
    assert.equal(Object.prototype.toString.call(ticket), '[object Ticket]')
    assert.equal(ticket[Symbol.toStringTag], 'Ticket')
    assert.equal(+ticket, 7)
    assert.equal(ticket + 1, 8)
    assert.equal(`${ticket}`, 'ticket #')
    assert.equal(ticket.punch(), 1)
    ticket.punch()
    assert.deepEqual([...ticket], [1, 2])
    ticket.close()
    assert.throws(() => ticket.punch(), { code: 'Closed' })
  })

  test('a static member keyed by Symbol.hasInstance', () => {
    assert.equal(new Ticket(1) instanceof Ticket, true)
    assert.equal({ id: 3 } instanceof Ticket, true)
    assert.equal({} instanceof Ticket, false)
    assert.equal(typeof Ticket[Symbol.hasInstance], 'function')
  })

  test('Symbol.for keys are shared through the registry', () => {
    const ticket = new Ticket(2)
    const key = Symbol.for('napi-zig.example.owner')
    ticket[key] = 42
    assert.equal(ticket[key], 42)
    assert.equal(new Ticket(2)[key], 42)
    assert.equal(ticket[Symbol('napi-zig.example.owner')], undefined)
    assert.deepEqual(Object.getOwnPropertySymbols(Ticket.prototype).includes(key), true)
  })

  test('symbol-keyed and renamed members are not string-keyed', () => {
    const names = Object.getOwnPropertyNames(Ticket.prototype)
    for (const name of ['tag', 'toPrimitive', 'punches', 'owner', 'useOnce', 'isTicket']) {
      assert.equal(names.includes(name), false, name)
    }
    assert.equal(names.includes('punch'), true)
    assert.equal(Object.getOwnPropertyNames(Ticket).includes('isTicket'), false)
    const symbols = Object.getOwnPropertySymbols(Ticket.prototype)
    assert.equal(symbols.length, 4)
    for (const symbol of [Symbol.iterator, Symbol.toPrimitive, Symbol.toStringTag, Symbol.for('napi-zig.example.owner')]) {
      assert.ok(symbols.includes(symbol), String(symbol))
    }
    assert.deepEqual(Object.getOwnPropertySymbols(Ticket), [Symbol.hasInstance])
  })

  test('per-member attributes', () => {
    const ticket = new Ticket(5)
    const proto = Ticket.prototype
    const descriptor = (key) => Object.getOwnPropertyDescriptor(proto, key)
    // A read-only field: a getter and no setter.
    assert.equal(descriptor('id').set, undefined)
    assert.throws(() => { ticket.id = 9 }, TypeError)
    assert.equal(ticket.id, 5)
    // Not enumerable.
    assert.equal(descriptor('uses').enumerable, false)
    assert.equal(descriptor('closed').enumerable, true)
    // A method listed by `for...in`.
    assert.equal(descriptor('describe').enumerable, true)
    assert.equal(descriptor('punch').enumerable, false)
    const keys = []
    for (const key in ticket) keys.push(key)
    assert.deepEqual(keys.sort(), ['closed', 'describe', 'id'])
    // ... that cannot be reassigned. (Deno defines every method of a
    // class as writable, whatever the attributes say.)
    if (runtime !== 'deno') {
      assert.equal(descriptor('describe').writable, false)
      assert.throws(() => { ticket.describe = () => '' }, TypeError)
    }
    assert.equal(ticket.describe(), 'ticket 5, used 0 times')
    assert.equal(descriptor('punch').writable, true)
  })
})
