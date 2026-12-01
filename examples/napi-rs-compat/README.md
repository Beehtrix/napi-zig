# napi-rs compatibility suite

How much of [napi-rs](https://github.com/napi-rs/napi-rs)'s own test suite
can napi-zig pass? napi-rs tests its bindings through an example addon
(`examples/napi` in napi-rs) and 53 ava spec files (plus fixtures) that call it; 23 of them are copied here (plus the `worker.js` fixture they run in workers). This
directory holds:

- `__tests__/`: napi-rs's test files, copied unchanged apart from a header
  comment (source path and commit `dae6320222b0713312a8ad410554eae5ccad81f8`;
  MIT license in [`__tests__/NOTICE.md`](__tests__/NOTICE.md));
- `src/lib.zig`: napi-zig's own implementation of the same JS API (same
  export names, same behaviour), written as an ordinary napi-zig addon. No
  Rust code is copied; only names and observable behaviour follow napi-rs;
- `index.cjs`: what the test files import (`../index.cjs`): loads the addon
  and names every export of napi-rs's example, so that the files link even
  where this addon lacks a function (those tests fail, as recorded);
- `harness/`: the runner and the shims that let the files run unchanged and
  offline (below);
- `harness/manifest.mjs`: the expected outcome of every test that does not
  pass, with the reason.

```sh
zig build test-napi-rs-compat          # from the repository root (Node.js >= 22.6)
cd examples/napi-rs-compat && zig build && node harness/run.mjs zig-out/napi-rs-compat.node
node harness/run.mjs --markdown --only=values.spec.ts <addon>   # the table below, one file
```

## Results

Each test is one of: **pass**; **gap** - napi-zig cannot express what it
tests yet (listed below; a gap in `values.spec.ts` runs and must fail, the
other files' gaps are not run); **N/A** - it tests something specific to
Rust or napi-rs (serde, tokio, Rust lifetimes and borrow tracking, napi-rs's
error texts, its generated `.d.ts`, napi-rs-internal regression fixtures),
skipped with the reason; **not ported** - the napi-zig side is not written
yet (not run); **skipped upstream** - `test.skip` / `skipIf` in napi-rs.
The runner fails if a test expected to pass fails, or if a test marked as a
gap or not ported passes (so the manifest stays honest).

| Spec file | Pass | Gap (fails) | N/A (skipped) | Not ported | Skipped upstream |
| --- | ---: | ---: | ---: | ---: | ---: |
| `async-arg-refs.spec.ts` | 0 | 0 | 6 | 0 | 0 |
| `async-exit.spec.ts` | 1 | 0 | 0 | 0 | 0 |
| `async-generator-gc.spec.ts` | 0 | 0 | 0 | 0 | 3 |
| `async-task-settle.spec.ts` | 0 | 0 | 31 | 0 | 0 |
| `constructor-typedef.spec.ts` | 0 | 0 | 3 | 0 | 0 |
| `copy-from.spec.ts` | 0 | 0 | 15 | 0 | 0 |
| `deferred-abandon-release.spec.ts` | 0 | 0 | 10 | 0 | 0 |
| `deferred-drop.spec.ts` | 0 | 0 | 27 | 0 | 0 |
| `define-class-closure.spec.ts` | 4 | 0 | 0 | 0 | 0 |
| `error-msg.spec.ts` | 0 | 0 | 1 | 0 | 0 |
| `external.spec.ts` | 5 | 0 | 6 | 0 | 0 |
| `generator.spec.ts` | 24 | 0 | 0 | 0 | 0 |
| `hidden-property.spec.ts` | 2 | 0 | 1 | 0 | 0 |
| `multi-env.spec.ts` | 1 | 0 | 3 | 0 | 0 |
| `object-attr.spec.ts` | 2 | 0 | 0 | 0 | 0 |
| `property-names.spec.ts` | 0 | 0 | 4 | 0 | 0 |
| `strict.spec.ts` | 1 | 0 | 17 | 0 | 0 |
| `symbol-for.spec.mjs` | 12 | 0 | 1 | 0 | 0 |
| `type-tag.spec.ts` | 5 | 0 | 1 | 0 | 0 |
| `typed-array-input-gc.spec.ts` | 1 | 0 | 1 | 0 | 0 |
| `typed-array-sync.spec.ts` | 0 | 0 | 8 | 0 | 0 |
| `values.spec.ts` | 175 | 0 | 43 | 0 | 1 |
| `well-known-symbol.spec.ts` | 10 | 0 | 1 | 0 | 0 |
| **Total** | **243** | **0** | **179** | **0** | **4** |

`values.spec.ts` (napi-rs's main suite: numbers, strings, arrays, maps,
sets, enums, objects, classes, callbacks, promises, async tasks, abort
signals, BigInt, dates, buffers and typed arrays, thread-safe functions,
handle scopes, ...): all 175 of its tests that are not specific to Rust or
napi-rs pass (173, with 2 not ported, before napi-zig 1.12; 170, 0 and 5
before 1.11; 164, 6 and 5 before 1.10; 144, 27 and 6 before 1.9; 126, 45 and 6 before 1.8 -
see the gaps closed below).

Not copied: napi-rs's other 30 spec files - the `wasi-*` files (napi-rs's
own WebAssembly loader and packaging), issue reproductions of napi-rs
internals, `worker-thread`, `disposable`, `reflect-preload`, `unload`, the
custom GC and teardown files - and `memory-testing/` (leak checks of the
same fixtures, through napi-rs's serde and tokio examples). The `*.js`
fixtures that copied files load are copied with them.

### How the addon maps napi-rs features

Mostly one to one: functions, classes (`init` = constructor, static
functions = factories, `napi_accessors` = getters/setters), `napi.Async`
for `AsyncTask` / `async fn`, `napi.Promise` + `napi.Deferred` for
`PromiseRaw`, `napi.ThreadsafeFunction` for `ThreadsafeFunction`,
`napi.AbortSignal`, `napi.TypedArray`/`Buffer`/`ArrayBuffer`/`Bytes`,
`napi.ExternalString` for napi-rs's external Latin-1 / UTF-16 strings,
`napi.Record` for `HashMap`, `napi.Date`, `i128` / `napi.BigInt` for
`BigInt`. Where napi-zig has no declarative equivalent the addon does it by
hand with `napi.Value` and `napi.c` - that is noted in the source:

- **napi-rs `ThreadsafeFunction::call_async` / `call_with_return_value`**:
  `Pending.poll` in an `Async` task, or `callWait` on a thread, with
  `napi.Outcome` as the result;
- **napi-rs `External<T>`**: `napi.External(T)`; the type error is
  rethrown with napi-rs's code (`InvalidArg`) and text;
- **napi-rs `#[napi(js_name = ...)]`, symbol keys, `writable = false`**:
  `napi_members`; napi-rs's static members default to no attributes,
  napi-zig's to writable and configurable, so the compat classes spell
  them out;
- **Either / untagged unions**: a `napi.Value` (typed with `napi.Typed`) the
  function dispatches on;
- **structured enums** (`#[napi(discriminant = "type2")]`): a flattened
  `napi_union` with that tag (1.10); napi-rs's tag error texts and its
  omission of `None` fields are done by hand;
- **`Env::define_class`, `Property::with_getter_closure`**:
  `napi.defineClass` / `napi.defineProperties` with functions bound to
  `napi.bind` data (1.10). A Node-API property has one data pointer, so
  napi-rs's separate getter and setter captures live in one bound value;
- **`#[napi(module_exports)]`**: `napi_init` (1.10);
- **numeric enums** (`Kind.Dog === 0`): exported as constant objects
  (napi-zig's enums are string unions);
- **`Set`**, **`Uint8ClampedArray` results**, **objects without `null`
  fields**: built through the global constructors / `napi.c`;
- **napi-rs's err-first callbacks**: a `ThreadsafeFunction(fn (?anyerror, u32) void)`
  (or `?u32` where no error is ever passed) called with `null` first;
- **settle-time callbacks** (`AsyncTask::finally`, a callback run when a
  task resolves): the task's result type has a `toNapi` hook, which runs on
  the JS thread when the task settles;
- **a Rust `panic!` caught by napi-rs**: an error return (a Zig panic is not
  recoverable).

## Gaps, by value

Closed in napi-zig 1.12 (with tests in the regular suites; 29 more copied
tests pass, and nothing is left to port):

- **Generator classes** (26): `pub const napi_iterator = .sync` / `.async`
  - `Fib`, `Fib2` (factory-only), `Fib3`, `Fib4` (object items, a
  `toJSON` member, JS subclasses), `AsyncFib`, `DelayedCounter` (blocking
  sleeps on the pool, counted by `SleepOverlapProbe`; a `ret` hook so that
  `return(123)` fails conversion as in napi-rs), `AsyncDataSource`,
  `FailingGenerator` / `FailingAsyncGenerator` (napi-rs's conversion error
  codes and texts - with NUL bytes - from `fromNapi` / `toNapi` hooks of
  the argument and item types; the `throw` hook is napi-rs's `catch`), and
  `CounterRepro`, whose `[Symbol.asyncIterator]()` returns, by hand, an
  object of its own with enumerable `next` / `return` / `throw` bound to
  the instance (napi-zig's returns the instance itself). `async-generator-gc`
  is skipped upstream except on macOS arm64; its three tests pass when run
  here, so they are no longer marked as not ported;
- **`CssStyleSheet` / `CssRuleList`** (1): a rule list created on first
  use and kept with a `napi.Ref`, its parent held with a `napi.WeakRef`;
- **`extendsJavascriptError`** (1): constructs the given `Error` subclass;
- **`fetch`** (`async-exit`, 1): an HTTP/1.0 GET over `std.Io.net` in a
  `napi.Async` task, the result made into a `Response` as the task
  settles - only what the test needs (a plain `http://<ip>:<port>/` URL),
  against the test's own local server;
- `type-tag`'s manual-wrap test is N/A: it drives napi-rs's `wrap_and_tag`
  and its factory flag on a constructed instance (napi-zig wraps and tags
  in one call, and has no manual wrap of a class instance).

Closed in napi-zig 1.11 (with tests in the regular suites; 5 more copied
tests pass, and 52 more are N/A once read test by test):

- **Creating a JS `ReadableStream` from Zig** (3): `napi.ReadableStream(Iter)`,
  an async iterator's producer pulled by a stream the host constructs
  (`createReadableStream`, `createReadableStreamWithObject`, and
  `createReadableStreamFromClass` with a given class -
  `web-streams-polyfill` resolves to `harness/web-streams-polyfill.mjs`, a
  subclass of the host's `ReadableStream`); `createErroringReadableStream`
  is ported too, so the heap-corruption regression test now drains real
  errored streams (it passed before only because the export was missing);
- **`strict.spec`**: the `Option<T>` test passes (`validateOptional`); the
  other 17 assert napi-rs's `#[napi(strict)]` / `return_if_invalid`
  error codes and texts (N/A: napi-zig always validates and throws its own
  `TypeError`);
- **`multi-env.spec`**: two loads of the addon in one worker keep their own
  references (passes as is). The Reflect cache and the env-less class
  lookup are napi-rs internals (N/A). Each load builds, accepts and checks
  its own classes, but napi-zig recognizes instances by a type tag that
  belongs to the image, not the env, so one load accepts another load's
  instance where napi-rs throws its own text (N/A, a deliberate
  difference: same code, same layout, same thread);
- **`async-task-settle.spec`** (31): every test asserts napi-rs's settle
  mode or settle counters (N/A);
- **`hidden-property.spec`**: one test asserts the attributes of napi-rs's
  internal `[[InstanceRef]]` property (N/A); the other two need a
  generator class (not ported).

Closed in napi-zig 1.10 (with tests in the regular suites; 10 more copied
tests pass, and 6 newly ported ones):

- **Run-time classes and accessors from closures** (6): `napi.defineClass`,
  `napi.defineProperties`, `napi.Property`, `napi.bind` - all four
  `define-class-closure` scenarios (closures released once per env, kept
  after the class is collected, usable at exit) and the two
  `values.spec` tests;
- **Flattened tagged unions with a custom tag name** (2): `napi_union`
  (`.tag`, `.flatten`);
- **A module-init hook** (1): `napi_init`;
- **Async errors with the caller's stack** (1): recorded when a
  `napi.Async` task starts;
- **Per-member attributes for plain objects**: `napi_members` on a plain
  struct (no copied test needs it; `returnObjectOnlyToJs` uses it to name
  the key `@napi-rs/cli`);
- newly ported: `type-tag` (5 of 6; napi-zig already tags every instance,
  only napi-rs's error text is reproduced) and `typed-array-input-gc` (1;
  the other asserts napi-rs's error texts).

Closed in napi-zig 1.9 (with tests in the regular suites; 20 more copied
tests pass):

- **Reading a JS `ReadableStream` from Zig** (18):
  `napi.ReadableStreamReader(T)` - `next` with a `napi.Waker` in a
  polling `Async` task, `cancel` (queued) and `cancelNow` (on the JS
  thread), `share()` for napi-rs's cancel handle. `worker.js` is copied
  for the two tests that use a handle from another env. The test that
  counts napi-rs's Rust `Waker` clones is N/A;
- **Namespaces** (2): `napi_namespace` (also on a function: `deep()`),
  with `napi_members` `.name` for `xxh3_64`;
- **Factory-only classes**: `napi_constructor = false`; the `class
  factory` test now differs only in napi-rs's error text (N/A).

Closed in napi-zig 1.8 (with tests in the regular suites; 47 more copied
tests pass):

- **Awaitable / value-returning thread-safe function calls** (16):
  `ThreadsafeFunction.callWait` / `start` + `Pending` (wait, timed wait,
  poll with a `napi.Waker`), `napi.Outcome` / `napi.Captured` so that what
  the callback threw comes back as itself, Zig errors as `Error` objects
  for err-first callbacks, any JS value through a thread-safe function;
- **Symbol-keyed class members** (22 in `well-known-symbol`,
  `symbol-for`): `napi_members` with `.symbol` / `.symbol_for` (the two
  tests that read napi-rs's generated `index.d.cts` are N/A);
- **`napi.External(T)`** (7; the 6 `external.spec` tests about napi-rs's
  run-time borrow tracking are N/A);
- **Per-member property attributes** (2): `napi_members` with
  `.writable` / `.enumerable` / `.configurable`.

No gap is open and nothing is left to port. Worked around rather than
expressed directly:

- **Static data for `napi.ExternalString`**: it always frees what it is
  given, so static text must be copied first (napi-rs `from_static`);
  handing it a no-op allocator is not enough, since `Allocator.free`
  scribbles over the memory in safe builds;
- **an async generator's `[Symbol.asyncIterator]()` returning another
  object** (`CounterRepro`): done by hand, as napi-zig's returns `this`.

Fixed in napi-zig along the way (with tests in the regular suites):

- strings over ~250 bytes whose 256th byte fell inside a multi-byte
  character were silently **truncated** (`[]const u8` arguments); found by
  the `string` test;
- `napi.createFunction(env, name, func)`: a JS function made at run time
  from a Zig function, converted like an export (`createFunction`);
- `napi.c` lacked 30 Node-API functions (`napi_run_script`,
  `napi_get_value_string_latin1` / `_utf16`, escapable handle scopes,
  `node_api_create_syntax_error`, `node_api_get_module_file_name`,
  `napi_get_all_property_names`, `napi_add_finalizer`, data views, ...).

## The harness

- `harness/register.mjs` (`node --import`) maps the test-only dependencies
  to local stand-ins: `ava` -> `harness/ava.mjs`, `sinon` (`spy`) and `rxjs`
  (`Subject`, `take`) to tiny shims, `web-streams-polyfill` to a subclass
  of the host's `ReadableStream`, `core-js/*` to an empty module (Node.js
  has the polyfills). `__tests__/test.framework.js` is napi-rs's own file:
  it imports `ava` and so gets the shim.
- `harness/ava.mjs` implements the part of ava's API the files use on top
  of `node:test` and `node:assert` (`test`, `.serial`, `.skip`, `.skipIf`,
  `.failing`, hooks; `is`, `deepEqual`, `like`, `throws`, `throwsAsync`
  with ava's expectations, `notThrows*`, `true`/`false`/`truthy`/`falsy`,
  `regex`, `plan`, `teardown`, observables returned from a test). Tests of
  a file run one after another (ava runs them concurrently). `t.snapshot`
  is not compared (napi-rs's `.snap` files are not copied); only two
  snapshot assertions exist, both in tests that are N/A.
- TypeScript runs through Node.js's built-in type stripping (all copied
  files strip cleanly).
- `harness/run.mjs` runs each file in its own process (`--expose-gc`),
  collects the outcome of every test and prints the table. The tests load
  a copy of the addon named like napi-rs's (`example.napi-zig.node`):
  some files find the loaded addon by that name.
