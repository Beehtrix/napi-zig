// The part of sinon the copied tests use: `spy()` with `callCount`,
// `calledOnce` and `args`.
export function spy() {
  const fake = function (...args) {
    fake.args.push(args)
    fake.callCount++
    fake.calledOnce = fake.callCount === 1
    fake.called = true
  }
  fake.args = []
  fake.callCount = 0
  fake.calledOnce = false
  fake.called = false
  return fake
}

export default { spy }
