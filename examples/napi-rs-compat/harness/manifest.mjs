// The expected outcome of every copied napi-rs test that is not expected to
// pass, per file and test title (`'*'` applies to every test of a file
// without an entry of its own):
//
//   status 'gap'         napi-zig cannot express it yet (the test runs and
//                        must fail; if it passes, the run fails so that the
//                        entry gets removed);
//   status 'not-ported'  the napi-zig addon does not implement the
//                        functions it calls yet (runs, must fail, as 'gap');
//   status 'na'          not applicable to napi-zig: it tests something
//                        specific to Rust or to napi-rs itself (serde, tokio,
//                        Rust error texts, the generated .d.ts, ...); skipped;
//   run: false           with 'gap' / 'not-ported': do not even run it (it
//                        would crash or hang the file).
//
// Every entry carries a reason; README.md summarizes them.
export const manifest = {
  'values.spec.ts': {
    "structured enum": { status: 'gap', reason: "union(enum) maps to { type, value }: no flattened payload fields and no custom tag name (`type2`); also asserts napi-rs's conversion error texts" },
    "objects created from Rust have Object.prototype": { status: 'gap', reason: "needs validateStructuredEnum (flattened tagged union, see \"structured enum\") and serde_json values" },
    "mutable receiver is borrowed after reentrant input conversion": { status: 'na', reason: "napi-rs's RefCell-style borrow tracking of `&mut self`; napi-zig hands out plain pointers and has no borrow checker at run time" },
    "shared receiver borrow is held across return-value conversion": { status: 'na', reason: "same: napi-rs's run-time borrow errors ('cannot be borrowed mutably while another borrow is active')" },
    "define class": { status: 'gap', reason: "no way to define a class at run time from Zig (napi-rs `Env::define_class` with closures)" },
    "class factory": { status: 'gap', reason: "no factory-only classes: a struct without `init` is constructed from an object of its fields instead of refusing `new` (and the error text is napi-rs's)" },
    "should be able to into_reference": { status: 'not-ported', reason: "CssStyleSheet / CssRuleList (WeakReference to the parent instance) not implemented yet" },
    "PromiseRaw callbacks survive a double-invoking thenable": { status: 'na', reason: "napi-rs calls `then` on the thenable itself; napi.Promise adopts thenables through Promise.resolve, so a callback can never run twice (no error to throw)" },
    "PromiseRaw callback survives GC of the thenable return value": { status: 'na', reason: "same: the thenable's `then` receives a Promise.resolve reaction, not the native callback" },
    "object": { status: 'na', reason: "asserts napi-rs's conversion error texts and codes ('Object property ... type mismatch', 'StringExpected')" },
    "Result": { status: 'na', reason: "napi::Error semantics: cloning errors off the JS thread, cause reconstruction, JsError wrappers" },
    "Async error with stack trace": { status: 'gap', reason: "a rejected napi.Async carries no JS stack of the call site (the error is created when the task settles)" },
    "should throw if object type is not matched": { status: 'na', reason: "asserts napi-rs's conversion error texts ('into rust type `String`', 'Missing field')" },
    "serde-json": { status: 'na', reason: "serde / serde_json" },
    "serde-json-ref": { status: 'na', reason: "serde / serde_json" },
    "serde-roundtrip": { status: 'na', reason: "serde / serde_json" },
    "serde-number-from-js-range": { status: 'na', reason: "serde / serde_json" },
    "serde-bigint-from-js-range": { status: 'na', reason: "serde / serde_json" },
    "serde-roundtrip-depth-limit": { status: 'na', reason: "serde / serde_json" },
    "serde-large-number-precision": { status: 'na', reason: "serde / serde_json" },
    "serde-buffer-bytes": { status: 'na', reason: "serde / serde_json" },
    "serde-buffer-bytes rejects non-bytes field values": { status: 'na', reason: "serde / serde_json" },
    "get bigint json value": { status: 'na', reason: "serde_json" },
    "panic in async fn": { status: 'na', reason: "Rust panic unwinding (Zig panics are not recoverable)" },
    "class instance is rejected as AbortSignal": { status: 'na', reason: "asserts napi-rs's error text ('Value is not an AbortSignal'); napi-zig throws its own TypeError" },
    "stolen onabort rejects a foreign receiver": { status: 'na', reason: "napi-rs installs `signal.onabort`; napi-zig listens with addEventListener, so there is no onabort to steal" },
    "with abort signal handle": { status: 'na', reason: "napi-rs rejects an aborted task with 'AbortError'; napi-zig rejects with `signal.reason` (as fetch and the DOM do)" },
    "abort signal should be able to reuse with different tasks": { status: 'na', reason: "same: the rejection is `signal.reason`, not an 'AbortError' message" },
    "js mod test": { status: 'gap', reason: "no namespaces: a pub struct of declarations is not exported as a nested object (napi-rs `js_mod`)" },
    "nested namespaces": { status: 'gap', reason: "no namespaces (napi-rs `js_mod` / `namespace`)" },
    "Promise rejection is captured without coercion": { status: 'na', reason: "napi::Error capture of arbitrary rejection values (Status / reason / cause chain formatting)" },
    "a `message` accessor is never invoked": { status: 'na', reason: "napi::Error capture internals" },
    "the `cause` chain survives the capture": { status: 'na', reason: "napi::Error capture internals" },
    "capture never performs a [[Get]] on the global Reflect": { status: 'na', reason: "napi::Error capture internals" },
    "capture survives a deleted global Reflect with full fidelity": { status: 'na', reason: "napi::Error capture internals" },
    "capture ignores a post-load replacement of Reflect": { status: 'na', reason: "napi::Error capture internals" },
    "capture reads lone surrogates without re-validating UTF-8": { status: 'na', reason: "napi::Error capture internals" },
    "provide undefined to tsfn": { status: 'na', reason: "asserts napi-rs's error code ('InvalidArg') for a missing function argument; napi-zig throws a TypeError" },
    "Env::create_error never hands back a retained non-error value": { status: 'na', reason: "napi::Error / JsError wrapper internals" },
    "the JsError wrappers convert a retained value back verbatim": { status: 'na', reason: "napi::Error / JsError wrapper internals" },
    "the JsError wrappers keep their subclass when there is nothing to reuse": { status: 'na', reason: "napi::Error / JsError wrapper internals" },
    "napi::Error from a JS sync throw can be dropped on another thread": { status: 'na', reason: "napi::Error drop semantics" },
    "ThreadsafeFunction creation pins the addon image": { status: 'na', reason: "napi-rs's module-retention counter (moduleRetentionRequests)" },
    "capturing a JS value into an Error pins the addon image": { status: 'na', reason: "napi-rs's module-retention counter" },
    "Class with getter setter closures": { status: 'gap', reason: "no accessors defined at run time from closures, and no symbol-keyed accessors" },
    "get module file name": { status: 'na', reason: "asserts napi-rs's binary file name ('example.<platform>-<arch>')" },
    "a kept cancel handle does not keep the waker of a finished reader": { status: 'na', reason: "counts the clones of a Rust `Waker` (Arc strong counts) napi-rs keeps; a napi.Waker is a plain value pointing to a pooled hub, with nothing to count or leak" },
    "create readable stream from channel": { status: 'not-ported', reason: "napi.AsyncIterator / ReadableStream.from can produce it; createReadableStream not implemented yet" },
    "create readable stream from channel with object": { status: 'not-ported', reason: "createReadableStreamWithObject not implemented yet" },
    "readable stream cancellation should cleanup resources": { status: 'not-ported', reason: "createReadableStreamWithObject not implemented yet" },
    "should generate correct type def file": { status: 'na', reason: "compares napi-rs's generated index.d.cts with its snapshot" },
    "should be able to recursively hidden lifetime": { status: 'na', reason: "Rust lifetimes (esmResolve returning a PromiseRaw tied to a lifetime)" },
    "should be able to correct lifetime of spawn_future_lifetime": { status: 'na', reason: "Rust lifetimes / tokio spawn_future" },
    "extends javascript error": { status: 'not-ported', reason: "extendsJavascriptError (Reflect.construct of a JS Error subclass with a native stack) not implemented yet" },
    "module exports": { status: 'gap', reason: "no module-init hook to add arbitrary values (a Symbol.for) to the exports (napi-rs `#[napi(module_exports)]`)" },
    "struct with js_name and methods only (no constructor)": { status: 'na', reason: "a TypeScript-only check: it never calls the addon (passes vacuously)" },
  },
  "property-names.spec.ts": { '*': { status: 'na', reason: "TypeScript-only: checks how the generated .d.ts quotes property names; at run time it never calls the addon (passes vacuously)" } },
  "generator.spec.ts": { '*': { status: 'not-ported', reason: "napi-rs generator classes (next/return/throw, async generators) not implemented yet; napi.Iterator / napi.AsyncIterator are the napi-zig equivalents", run: false } },
  "error-msg.spec.ts": { '*': { status: 'na', reason: "asserts napi-rs conversion error texts (\"Failed to convert JavaScript value ... into rust type\")" } },
  "multi-env.spec.ts": { '*': { status: 'not-ported', reason: "loads the addon into several envs (workers) and checks per-env state of napi-rs fixtures; not implemented yet", run: false } },
  "async-exit.spec.ts": { '*': { status: 'not-ported', reason: "child-process regression test of napi-rs async fn teardown; fixtures not implemented yet", run: false } },
  "async-generator-gc.spec.ts": { '*': { status: 'not-ported', reason: "regression test of napi-rs async generators under GC; generator classes not implemented yet", run: false } },
  "type-tag.spec.ts": { '*': { status: 'not-ported', reason: "TypeTagA/TypeTagB fixtures not implemented yet (napi-zig tags every instance; worth porting)", run: false } },
  "strict.spec.ts": { '*': { status: 'not-ported', reason: "napi-rs strict-mode argument validation fixtures not implemented yet (most assertions are napi-rs error texts)", run: false } },
  "hidden-property.spec.ts": { '*': { status: 'not-ported', reason: "passes vacuously when CounterRepro is missing; CounterRepro (an async-iterable class) not implemented yet", run: false } },
  "well-known-symbol.spec.ts": {
    "declarations use computed well-known symbol keys": { status: 'na', reason: "compares napi-rs's generated index.d.cts (napi-zig writes `[Symbol.toStringTag]` members to its own index.d.ts)" },
  },
  "symbol-for.spec.mjs": {
    "declarations omit symbol members and retain constructor arguments": { status: 'na', reason: "reads napi-rs's generated index.d.cts (napi-zig's index.d.ts also leaves Symbol.for members out)" },
  },
  "external.spec.ts": {
    "aliased mutable External<T> arguments are rejected, distinct succeed": { status: 'na', reason: "napi-rs's run-time borrow tracking of External<T> (aliased &mut borrows, re-entrancy barriers); napi-zig hands out a plain pointer" },
    "aliased External<T> inside Option, Vec, and Either containers is rejected": { status: 'na', reason: "napi-rs's run-time borrow tracking of External<T> (aliased &mut borrows, re-entrancy barriers); napi-zig hands out a plain pointer" },
    "ExternalRef<T> shares borrow tracking with External<T> and JsExternal::create_ref": { status: 'na', reason: "napi-rs's run-time borrow tracking of External<T> (aliased &mut borrows, re-entrancy barriers); napi-zig hands out a plain pointer" },
    "re-entrant callbacks and in-body object getters obey External<T> borrow rules": { status: 'na', reason: "napi-rs's run-time borrow tracking of External<T> (aliased &mut borrows, re-entrancy barriers); napi-zig hands out a plain pointer" },
    "closure trampoline, Promise, and ThreadsafeFunction reject borrowed External<T>": { status: 'na', reason: "napi-rs's run-time borrow tracking of External<T> (aliased &mut borrows, re-entrancy barriers); napi-zig hands out a plain pointer" },
    "borrowed External<T> AsyncTask and async fn settle and release borrow guard": { status: 'na', reason: "napi-rs's run-time borrow tracking of External<T> (aliased &mut borrows, re-entrancy barriers); napi-zig hands out a plain pointer (its borrow gate fixtures)" },
  },
  "constructor-typedef.spec.ts": { '*': { status: 'na', reason: "type-checks napi-rs generated declarations with tsc" } },
  "copy-from.spec.ts": { '*': { status: 'na', reason: "pins napi-rs copy_from constructors of its typed-array wrappers" } },
  "typed-array-sync.spec.ts": { '*': { status: 'na', reason: "pins napi-rs TypedArray::sync (napi-zig borrows the JS memory directly: there is nothing to sync)" } },
  "typed-array-input-gc.spec.ts": { '*': { status: 'not-ported', reason: "eitherUint16OrFloat64Array and the GC probes not implemented yet", run: false } },
  "define-class-closure.spec.ts": { '*': { status: 'gap', reason: "no classes defined at run time from closures (napi-rs Env::define_class)", run: false } },
  "deferred-drop.spec.ts": { '*': { status: 'na', reason: "regression test of napi-rs JsDeferred dropped unsettled (thread-safe function bookkeeping)" } },
  "deferred-abandon-release.spec.ts": { '*': { status: 'na', reason: "regression test of napi-rs JsDeferred dropped unsettled" } },
  "async-arg-refs.spec.ts": { '*': { status: 'na', reason: "regression test of the references a napi-rs async fn holds to its &T arguments" } },
  "async-task-settle.spec.ts": { '*': { status: 'not-ported', reason: "napi-rs AsyncTask settle-mode fixtures (child processes, worker termination) not implemented yet", run: false } },
}
