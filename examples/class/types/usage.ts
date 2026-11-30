// Type-level test: this file must compile against the generated index.d.ts.
import * as addon from 'class'

const counter = new addon.Counter(1, 'hits')
const unnamed = new addon.Counter(1)
counter.value = counter.inc() + counter.add(2) + counter.step
export const name: string = counter.name
export const greater: boolean = counter.isGreater(unnamed)
export const stepped: addon.Counter = addon.Counter.withStep(0, 5)
export const live: number = addon.Counter.liveCount()
const vec = new addon.Vec2({ x: 1 }).plus(new addon.Vec2())
export const length: number = vec.length()

const temperature = new addon.Temperature(20)
temperature.fahrenheit = temperature.fahrenheit + 1
export const freezing: boolean = temperature.isFreezing
export const chained: addon.Temperature = temperature.warm(1).warm(2)
const dog = new addon.Dog('Rex')
export const animal: addon.Animal = dog
export const dogName: string = dog.name
export const legs: number = addon.legCount(dog)
export const kingdom: string = addon.Dog.kingdom()
export const held: addon.Dog = new addon.Leash(dog, 1).dog

// @ts-expect-error pointer-carrying fields are read-only
counter.name = 'other'
// @ts-expect-error hidden field
counter._allocator
// @ts-expect-error computed property without a setter
temperature.isFreezing = true
// @ts-expect-error an Animal is not a Dog
new addon.Leash(new addon.Animal('cat', 4), 1)
