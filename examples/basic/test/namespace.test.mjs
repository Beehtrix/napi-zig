import { test } from 'node:test'
import assert from 'node:assert/strict'
import { addon } from '../load.mjs'

test('a napi_namespace struct is a nested object', () => {
  const { geometry } = addon
  assert.equal(typeof geometry, 'object')
  assert.equal(geometry.UNIT, 1)
  assert.equal(geometry.circleArea(1), Math.PI)
  assert.equal(geometry.area_v2(2, 3), 6, 'renamed with napi_members')
  assert.equal(geometry.areaV2, undefined)
  assert.deepEqual(geometry.midpoint({ x: 0, y: 0 }, { x: 2, y: 4 }), { x: 1, y: 2 })
  assert.deepEqual(Object.keys(geometry).sort(), ['Ruler', 'UNIT', 'area_v2', 'circleArea', 'midpoint', 'shapes'])
  // Plain structs keep their meaning: type-only, not exported.
  assert.equal(geometry.Pos, undefined)
})

test('classes and namespaces nest', () => {
  const { Ruler, shapes } = addon.geometry
  const r = new Ruler(2)
  assert.equal(r.fits({ x: 1, y: -2 }), true)
  assert.equal(r.fits({ x: 3, y: 0 }), false)
  const unit = shapes.unitRuler()
  assert.ok(unit instanceof Ruler, 'a class keeps its identity across namespaces')
  assert.equal(unit.length, 1)
  assert.equal(addon.geometry.Ruler.name, 'Ruler')
})

test('a namespace can be a function', () => {
  const { version } = addon
  assert.equal(typeof version, 'function')
  assert.equal(version(), '2.1.0')
  assert.equal(version.name, 'version')
  assert.equal(version.major, 2)
  assert.equal(version.atLeast(2), true)
  assert.deepEqual(Object.keys(version).sort(), ['atLeast', 'major'])
})
