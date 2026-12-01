import { test, describe } from 'node:test'
import assert from 'node:assert/strict'
import { addon } from '../load.mjs'

// 1.13 (#31): a conversion error names the path to the value that failed.
describe('conversion errors name the failing path', () => {
  const point = { x: 0, y: 0 }
  const fails = (drawing, name, message) => assert.throws(() => addon.drawingSize(drawing), (err) => {
    assert.equal(err.name, name)
    assert.equal(err.message, message)
    return true
  })

  test('struct fields and array elements', () => {
    assert.equal(addon.drawingSize({ lines: [{ at: point, to: point }] }), 1)
    fails({ lines: [{ at: point, to: point }, { at: { x: 'a', y: 0 }, to: point }] }, 'TypeError', 'lines[1].at.x: expected number, got string')
    fails({ lines: [{ at: point, to: point }, { at: point }] }, 'TypeError', "lines[1]: missing property 'to' (Line)")
    fails({ lines: [point, 7] }, 'TypeError', "lines[0]: missing property 'at' (Line)")
    fails({ lines: [{ at: point, to: 7 }] }, 'TypeError', 'lines[0].to: expected an object (Point)')
    fails({ lines: [{ at: { x: 1, y: 2, label: 3 }, to: point }] }, 'TypeError', 'lines[0].at.label: expected string, got number')
    fails({ lines: 'no' }, 'TypeError', 'lines: expected an array')
  })

  test('tuples and fixed-length arrays', () => {
    fails({ span: [1, { x: 1, y: true }] }, 'TypeError', 'span[1].y: expected number, got boolean')
    fails({ span: [-1, point] }, 'RangeError', 'span[0]: -1 does not fit in u32')
    fails({ weights: new Map([['a', [1, 2]], ['b', [1, 'x']]]) }, 'TypeError', 'weights["b"][1]: expected number, got string')
    fails({ weights: new Map([['a', [1]]]) }, 'TypeError', 'weights["a"]: expected an array of length 2, got length 1')
  })

  test('records and maps', () => {
    assert.equal(addon.drawingSize({ layers: { base: [point] }, weights: new Map([['a', [1, 2]]]) }), 2)
    fails({ layers: { base: [point, { x: 1, y: null }] } }, 'TypeError', 'layers.base[1].y: expected number, got null')
    fails({ layers: { 'top layer': [{ x: 1 }] } }, 'TypeError', `layers["top layer"][0]: missing property 'y' (Point)`)
    fails({ layers: { 3: 4 } }, 'TypeError', 'layers["3"]: expected an array')
    fails({ weights: new Map([[1, [1, 2]]]) }, 'TypeError', 'weights[entry 0].key: expected string, got number')
  })

  test('unions, with the payload under value or flattened', () => {
    assert.equal(addon.drawingSize({ shapes: [{ type: 'circle', value: 1 }], events: [{ kind: 'close' }] }), 2)
    fails({ shapes: [{ type: 'empty' }, { type: 'circle', value: '1' }] }, 'TypeError', 'shapes[1].value: expected number, got string')
    fails({ shapes: [{ type: 7 }] }, 'TypeError', 'shapes[0].type: expected string, got number')
    fails({ events: [{ kind: 'click', x: 1, y: 2.5 }] }, 'TypeError', 'events[0].y: expected an integer, got 2.5')
    fails({ events: [{ kind: 'key', code: 'a', repeat: 'yes' }] }, 'TypeError', 'events[0].repeat: expected boolean, got string')
    // (Messages about the union itself are unchanged, but placed.)
    fails({ shapes: [{ type: 'hexagon' }] }, 'TypeError', "shapes[0]: invalid type 'hexagon' for union Shape")
  })

  test('top-level arguments and JS errors are left as they were', () => {
    assert.throws(() => addon.sum('1', 2), { name: 'TypeError', message: 'expected number, got string' })
    const boom = new Error('boom')
    const drawing = { lines: [{ at: point, get to() { throw boom } }] }
    assert.throws(() => addon.drawingSize(drawing), (err) => err === boom && err.message === 'boom')
    // The same error object is not given a path twice.
    const again = { lines: [{ at: { x: 'a', y: 0 }, to: point }] }
    fails(again, 'TypeError', 'lines[0].at.x: expected number, got string')
    fails(again, 'TypeError', 'lines[0].at.x: expected number, got string')
  })
})
