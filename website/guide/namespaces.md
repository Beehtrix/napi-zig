# Namespaces & `napi_init`

## Namespaces

A struct marked `pub const napi_namespace = true;` is exported as a nested
object holding its own `pub` declarations - functions, classes, constants,
types and further namespaces. The `.d.ts` gets an
`export declare namespace`.

```zig
/// Geometry helpers, exported as a nested object: `geometry.circleArea(1)`.
pub const geometry = struct {
    pub const napi_namespace = true;
    /// Exact JS names for members the camelCase mapping would mangle.
    pub const napi_members = .{ .area_v2 = .{ .name = "area_v2" } };

    pub const UNIT: f64 = 1;

    /// The area of a circle of radius `r`.
    pub fn circle_area(r: f64) f64 {
        return std.math.pi * r * r;
    }

    pub fn area_v2(w: f64, h: f64) f64 {
        return w * h;
    }

    /// A plain object type, declared inside the namespace.
    pub const Pos = struct { x: f64, y: f64 };

    pub fn midpoint(a: Pos, b: Pos) Pos {
        return .{ .x = (a.x + b.x) / 2, .y = (a.y + b.y) / 2 };
    }

    /// A class in a namespace.
    pub const Ruler = struct {
        length: f64,

        pub fn init(length: f64) Ruler {
            return .{ .length = length };
        }

        pub fn fits(self: *const Ruler, p: Pos) bool {
            return @abs(p.x) <= self.length and @abs(p.y) <= self.length;
        }
    };

    pub const shapes = struct {
        pub const napi_namespace = true;

        /// Uses a class of the enclosing namespace.
        pub fn unit_ruler() Ruler {
            return .{ .length = 1 };
        }
    };
};
```

```js
addon.geometry.circleArea(1)              // 3.141592653589793
addon.geometry.area_v2(2, 3)              // 6 (kept as written by napi_members)
new addon.geometry.Ruler(2).fits({ x: 1, y: 1 }) // true
addon.geometry.shapes.unitRuler()         // a geometry.Ruler
```

```ts
/** Geometry helpers, exported as a nested object: `geometry.circleArea(1)`. */
export declare namespace geometry {
  export const UNIT: number
  /** The area of a circle of radius `r`. */
  export function circleArea(r: number): number
  export function area_v2(w: number, h: number): number
  /** A plain object type, declared inside the namespace. */
  export interface Pos {
    x: number
    y: number
  }
  export function midpoint(a: geometry.Pos, b: geometry.Pos): geometry.Pos
  /** A class in a namespace. */
  export class Ruler {
    constructor(length: number)
    length: number
    fits(p: geometry.Pos): boolean
  }
  export namespace shapes {
    /** Uses a class of the enclosing namespace. */
    export function unitRuler(): geometry.Ruler
  }
}
```

Types inside namespaces are written qualified (`geometry.Pos`) everywhere,
so a signature in one namespace can name a class of another. In a namespace
`napi_members` accepts only `.name`. A struct *without* the marker keeps
its usual meaning (an object type, or a class if it has methods).

### A namespace that is also a function

Set `napi_namespace` to a function and the namespace *is* that function,
with the other declarations as its properties:

```zig
/// A namespace that is also a function: `version()` and `version.major`.
pub const version = struct {
    pub const napi_namespace = versionString;

    fn versionString() []const u8 {
        return "2.1.0";
    }

    pub const major: u32 = 2;

    pub fn at_least(m: u32) bool {
        return major >= m;
    }
};
```

```js
addon.version()           // '2.1.0'
addon.version.major       // 2
addon.version.atLeast(1)  // true
```

## `napi_init`: exports no declaration can name

`pub fn napi_init(env: napi.Env, exports: napi.Value) !void` in the root
file runs once per env, after the declarations have been exported. Use it
for what a declaration cannot express: symbol-keyed exports, values
computed at load time, a different `module.exports` shape.

```zig
/// Runs once per env after the declarations are exported: adds an export
/// a declaration cannot name.
pub fn napi_init(env: napi.Env, exports: napi.Value) !void {
    try exports.setProperty(try napi.Symbol.forKey(env, "basic.initialized"), true);
}
```

```js
addon[Symbol.for('basic.initialized')] // true
```

An error returned from `napi_init` fails the load. It does not appear in
the `.d.ts` (describe what it adds with your own declarations), and any
other signature is a compile error.

## One addon, many envs

An addon can be loaded by several envs at once - the main thread and each
`worker_threads` worker, or Electron's processes. napi-zig keeps no JS
state in globals (class constructors live in per-env data), so this works
out of the box; `napi_init` and cleanup hooks run per env. Your own Zig
globals, on the other hand, are shared by every env of the process.
