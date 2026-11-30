// The part of rxjs the copied tests use: a `Subject` piped through
// `take(n)`, returned from a test so that it ends after n emissions.
export class Subject {
  #observers = new Set()
  next(value) {
    for (const o of [...this.#observers]) o.next?.(value)
  }
  error(error) {
    for (const o of [...this.#observers]) o.error?.(error)
  }
  complete() {
    for (const o of [...this.#observers]) o.complete?.()
  }
  subscribe(observer) {
    this.#observers.add(observer)
    return { unsubscribe: () => this.#observers.delete(observer) }
  }
  pipe(...operators) {
    return operators.reduce((source, op) => op(source), this)
  }
}

export function take(count) {
  return (source) => ({
    subscribe(observer) {
      let seen = 0
      const subscription = source.subscribe({
        next(value) {
          if (seen >= count) return
          seen++
          observer.next?.(value)
          if (seen === count) {
            subscription?.unsubscribe()
            observer.complete?.()
          }
        },
        error: (e) => observer.error?.(e),
        complete: () => observer.complete?.(),
      })
      return subscription
    },
  })
}
