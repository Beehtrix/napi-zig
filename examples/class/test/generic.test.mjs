import { test, describe } from 'node:test'
import assert from 'node:assert/strict'
import { addon } from '../load.mjs'

const { NumberStack, StringStack, FloatStack } = addon

describe('generic classes', () => {
  test('each exported instantiation is a class named after its declaration', () => {
    assert.equal(NumberStack.name, 'NumberStack')
    assert.equal(StringStack.name, 'StringStack')
    const numbers = new NumberStack()
    numbers.push(1.5)
    numbers.push(2)
    assert.equal(numbers.size(), 2)
    assert.equal(addon.sumStack(numbers), 3.5)
    assert.equal(numbers.pop(), 2)
    const strings = new StringStack()
    strings.push('a')
    strings.push('héllo')
    assert.equal(strings.pop(), 'héllo')
    assert.equal(strings.pop(), 'a')
    assert.equal(strings.pop(), null)
  })

  test('instantiations are distinct classes with their own element type', () => {
    const numbers = new NumberStack()
    const strings = new StringStack()
    assert.ok(!(numbers instanceof StringStack))
    assert.throws(() => numbers.push('x'), TypeError)
    assert.throws(() => strings.push(1), TypeError)
    assert.throws(() => numbers.takeAll(strings), { name: 'TypeError', message: /expected an instance of NumberStack/ })
    assert.throws(() => addon.sumStack(strings), { name: 'TypeError', message: /expected an instance of NumberStack/ })
    const more = new NumberStack()
    more.push(4)
    numbers.takeAll(more)
    assert.equal(numbers.size(), 1)
    assert.equal(more.size(), 0)
  })

  test('the shared interface is a type only', () => {
    // index.d.ts declares `interface Stack<T>`; nothing of that name exists at runtime.
    assert.equal('Stack' in addon, false)
  })

  test('a second export of the same instantiation is the same class', () => {
    assert.equal(FloatStack, NumberStack)
    assert.ok(new FloatStack() instanceof NumberStack)
  })
})
