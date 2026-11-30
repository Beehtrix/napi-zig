// A small `ava`-compatible test API on top of `node:test` and `node:assert`,
// so that napi-rs's test files run unchanged (they `import test from 'ava'`,
// or get it through `__tests__/test.framework.js`).
//
// What is implemented is what the copied files use: `test`, `.serial`,
// `.skip`, `.skipIf`, `.only`, `.todo`, `.failing`, the `before`/`after`
// hooks, and the assertions `is`, `not`, `deepEqual`, `notDeepEqual`,
// `like`, `true`, `false`, `truthy`, `falsy`, `regex`, `notRegex`, `throws`,
// `throwsAsync`, `notThrows`, `notThrowsAsync`, `pass`, `fail`, `assert`,
// `plan`, `timeout`, `teardown`, `log`, `snapshot`. A test may return a
// promise or an observable (`subscribe`), as in ava.
//
// Differences from ava, on purpose:
// - tests of a file run one after the other (ava runs them concurrently);
// - `t.snapshot` does not compare against ava's binary `.snap` files: it is
//   recorded as an unchecked assertion (see README.md);
// - every test is looked up in `manifest.mjs`, which says whether it is
//   expected to pass, expected to fail (a known gap: it still runs, and
//   passing is reported so the manifest gets updated), or skipped with a
//   reason (not applicable to napi-zig). The outcome of every test is
//   written to $NAPI_RS_COMPAT_RESULTS for `run.mjs`.
import nodeTest from 'node:test'
import assert from 'node:assert/strict'
import { isDeepStrictEqual, inspect } from 'node:util'
import { writeFileSync } from 'node:fs'
import { basename } from 'node:path'
import { manifest } from './manifest.mjs'

const specFile = basename(process.argv[1] ?? '')
const entries = manifest[specFile] ?? {}
const results = []
const defaultTimeout = Number(process.env.NAPI_RS_COMPAT_TIMEOUT ?? 30000)

function record(title, outcome, reason, error) {
  results.push({ title, outcome, reason, error })
}

function flush() {
  const out = process.env.NAPI_RS_COMPAT_RESULTS
  if (out) writeFileSync(out, JSON.stringify({ file: specFile, results }, null, 2))
}
process.on('exit', flush)

class AssertionCount {
  count = 0
  planned = undefined
}

function describeExpectation(expectation) {
  return inspect(expectation, { depth: 2 })
}

// ava's `throws` expectations: { instanceOf, is, message, name, code, any }.
function checkThrown(error, expectation, message) {
  if (expectation === null || expectation === undefined) {
    if (!(error instanceof Error) && !isErrorLike(error)) {
      assert.fail(message ?? `Function threw a non-error: ${inspect(error)}`)
    }
    return
  }
  if (typeof expectation === 'function') {
    // ava 6+ dropped constructors here, but accept them like `instanceOf`.
    assert.ok(error instanceof expectation, message ?? `Expected instance of ${expectation.name}, got ${inspect(error)}`)
    return
  }
  if (!expectation.any && !(error instanceof Error) && !isErrorLike(error)) {
    assert.fail(message ?? `Function threw a non-error: ${inspect(error)}`)
  }
  if ('is' in expectation) assert.ok(Object.is(error, expectation.is), message ?? `Thrown value is not the expected one: ${inspect(error)}`)
  if (expectation.instanceOf) {
    assert.ok(error instanceof expectation.instanceOf, message ?? `Expected instance of ${expectation.instanceOf.name}, got ${inspect(error)}`)
  }
  if ('message' in expectation && expectation.message !== undefined) {
    const m = expectation.message
    const actual = error?.message
    if (typeof m === 'string') assert.equal(actual, m, message)
    else if (m instanceof RegExp) assert.match(String(actual), m, message)
    else if (typeof m === 'function') assert.ok(m(actual), message ?? `message ${inspect(actual)} rejected by predicate`)
  }
  if ('name' in expectation && expectation.name !== undefined) assert.equal(error?.name, expectation.name, message)
  if ('code' in expectation && expectation.code !== undefined) assert.equal(error?.code, expectation.code, message)
}

// Errors from another realm (a vm context, a worker) are not `instanceof Error`.
function isErrorLike(value) {
  return Object.prototype.toString.call(value) === '[object Error]'
}

function likeSelect(actual, selector) {
  if (selector === null || typeof selector !== 'object' || Array.isArray(selector)) return actual
  if (actual === null || typeof actual !== 'object') return actual
  const out = {}
  for (const key of Object.keys(selector)) out[key] = likeSelect(actual[key], selector[key])
  return out
}

function makeContext(count, teardowns, nodeCtx) {
  const bump = () => {
    count.count++
  }
  const t = {
    context: {},
    title: nodeCtx.name,
    is(actual, expected, message) {
      bump()
      if (!Object.is(actual, expected)) {
        assert.fail(message ?? `t.is: ${inspect(actual)} !== ${inspect(expected)}`)
      }
    },
    not(actual, expected, message) {
      bump()
      if (Object.is(actual, expected)) assert.fail(message ?? `t.not: both are ${inspect(actual)}`)
    },
    deepEqual(actual, expected, message) {
      bump()
      assert.deepStrictEqual(actual, expected, message)
    },
    notDeepEqual(actual, expected, message) {
      bump()
      assert.notDeepStrictEqual(actual, expected, message)
    },
    like(actual, selector, message) {
      bump()
      assert.deepStrictEqual(likeSelect(actual, selector), selector, message)
    },
    true(actual, message) {
      bump()
      if (actual !== true) assert.fail(message ?? `t.true: got ${inspect(actual)}`)
    },
    false(actual, message) {
      bump()
      if (actual !== false) assert.fail(message ?? `t.false: got ${inspect(actual)}`)
    },
    truthy(actual, message) {
      bump()
      assert.ok(actual, message ?? `t.truthy: got ${inspect(actual)}`)
    },
    falsy(actual, message) {
      bump()
      assert.ok(!actual, message ?? `t.falsy: got ${inspect(actual)}`)
    },
    assert(actual, message) {
      bump()
      assert.ok(actual, message)
    },
    regex(actual, re, message) {
      bump()
      assert.match(actual, re, message)
    },
    notRegex(actual, re, message) {
      bump()
      assert.doesNotMatch(actual, re, message)
    },
    pass() {
      bump()
    },
    fail(message) {
      bump()
      assert.fail(message ?? 'Test failed via `t.fail()`')
    },
    throws(fn, expectation, message) {
      bump()
      let error
      try {
        fn()
      } catch (e) {
        error = { value: e }
      }
      if (!error) assert.fail(message ?? 'Function was expected to throw, but did not')
      checkThrown(error.value, expectation, message)
      return error.value
    },
    async throwsAsync(thrower, expectation, message) {
      bump()
      let error
      try {
        await (typeof thrower === 'function' ? thrower() : thrower)
      } catch (e) {
        error = { value: e }
      }
      if (!error) assert.fail(message ?? 'Promise was expected to reject, but resolved')
      checkThrown(error.value, expectation, message)
      return error.value
    },
    notThrows(fn, message) {
      bump()
      try {
        fn()
      } catch (e) {
        assert.fail(message ?? `Function threw: ${inspect(e)}`)
      }
    },
    async notThrowsAsync(thrower, message) {
      bump()
      try {
        await (typeof thrower === 'function' ? thrower() : thrower)
      } catch (e) {
        assert.fail(message ?? `Promise rejected: ${inspect(e)}`)
      }
    },
    plan(n) {
      count.planned = n
    },
    timeout() {},
    teardown(fn) {
      teardowns.push(fn)
    },
    log(...args) {
      nodeCtx.diagnostic(args.map((a) => (typeof a === 'string' ? a : inspect(a))).join(' '))
    },
    snapshot() {
      bump()
      nodeCtx.diagnostic('t.snapshot: not compared (no ava snapshot support in the shim)')
    },
  }
  return t
}

function awaitObservable(observable) {
  return new Promise((resolve, reject) => {
    observable.subscribe({ error: reject, complete: resolve })
  })
}

async function runBody(fn, nodeCtx) {
  const count = new AssertionCount()
  const teardowns = []
  const t = makeContext(count, teardowns, nodeCtx)
  try {
    let ret = fn(t)
    if (ret && typeof ret.subscribe === 'function') ret = awaitObservable(ret)
    await ret
    if (count.planned !== undefined && count.planned !== count.count) {
      assert.fail(`Planned for ${count.planned} assertions, but got ${count.count}`)
    }
  } finally {
    for (const td of teardowns.reverse()) await td()
  }
}

function register(title, fn, { skip = false, only = false, failing = false } = {}) {
  const entry = entries[title] ?? entries['*']
  if (skip) {
    record(title, 'skipped-upstream', typeof skip === 'string' ? skip : 'skipped in napi-rs too')
    nodeTest(title, { skip: typeof skip === 'string' ? skip : 'test.skip in the upstream file' }, () => {})
    return
  }
  if (entry?.status === 'na' || entry?.status === 'skip') {
    const reason = `${entry.status === 'na' ? 'N/A' : 'SKIP'}: ${entry.reason}`
    record(title, entry.status, entry.reason)
    nodeTest(title, { skip: reason }, () => {})
    return
  }
  if (entry && entry.run === false) {
    // A known gap that would bring the whole file down (a crash, a hang).
    record(title, entry.status, entry.reason)
    nodeTest(title, { skip: `${entry.status}: ${entry.reason} (not run)` }, () => {})
    return
  }
  const expectFail = entry?.status === 'gap' || entry?.status === 'not-ported'
  nodeTest(title, { only, timeout: defaultTimeout }, async (nodeCtx) => {
    let error
    try {
      await runBody(fn, nodeCtx)
    } catch (e) {
      error = e
    }
    if (failing) {
      // ava's test.failing: passes when the body fails.
      if (!error) {
        record(title, 'fail', 'test.failing passed')
        assert.fail('test.failing passed; it is expected to fail')
      }
      record(title, 'pass')
      return
    }
    if (expectFail) {
      if (error) {
        record(title, entry.status, entry.reason, String(error?.message ?? error).split('\n')[0])
        nodeCtx.todo(`${entry.status}: ${entry.reason}`)
        nodeCtx.diagnostic(`expected failure: ${String(error?.message ?? error).split('\n')[0]}`)
        return
      }
      record(title, 'xpass', entry.reason)
      assert.fail(`marked "${entry.status}" in manifest.mjs, but it passes: update the manifest`)
    }
    if (error) {
      record(title, 'fail', undefined, String(error?.message ?? error).split('\n')[0])
      throw error
    }
    record(title, 'pass')
  })
}

function test(title, fn) {
  register(title, fn)
}
test.serial = (title, fn) => register(title, fn)
test.only = (title, fn) => register(title, fn, { only: true })
test.skip = (title, fn) => register(title, fn, { skip: true })
test.failing = (title, fn) => register(title, fn, { failing: true })
test.todo = (title) => {
  record(title, 'skipped-upstream', 'test.todo upstream')
  nodeTest.todo(title)
}
test.skipIf = (condition) => (condition ? test.skip : test)
test.serial.skip = test.skip
test.serial.only = test.only
test.serial.failing = test.failing
test.serial.skipIf = test.skipIf
test.serial.todo = test.todo
test.before = (fn) => nodeTest.before(() => fn({ context: {} }))
test.after = (fn) => nodeTest.after(() => fn({ context: {} }))
test.after.always = test.after
test.beforeEach = (fn) => nodeTest.beforeEach(() => fn({ context: {} }))
test.afterEach = (fn) => nodeTest.afterEach(() => fn({ context: {} }))
test.afterEach.always = test.afterEach
test.serial.before = test.before
test.serial.after = test.after

// Ends the process once every test has run, even if an addon left a handle
// open (a leaked threadsafe function): that is reported by the runner from
// the recorded results, not by hanging.
nodeTest.after(() => {
  setTimeout(() => {
    flush()
    process.exit()
  }, 2000).unref()
})

export default test
export { test }
