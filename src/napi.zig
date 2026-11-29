//! napi-zig: write Node.js native addons in plain Zig.
//!
//!     const napi = @import("napi");
//!
//!     pub fn sum(a: i32, b: i32) i32 {
//!         return a + b;
//!     }
//!
//!     comptime {
//!         napi.module(@This());
//!     }

const std = @import("std");

/// Raw Node-API C ABI, for anything the wrappers do not cover yet.
pub const c = @import("c.zig");
pub const config = @import("config.zig");

pub const Env = @import("env.zig").Env;
pub const Error = @import("env.zig").Error;
pub const ErrorKind = @import("env.zig").ErrorKind;
pub const Value = @import("value.zig").Value;
pub const Ref = @import("value.zig").Ref;
pub const This = @import("value.zig").This;

pub const Buffer = @import("types.zig").Buffer;
pub const ArrayBuffer = @import("types.zig").ArrayBuffer;
pub const TypedArray = @import("types.zig").TypedArray;
pub const BigInt = @import("types.zig").BigInt;
pub const Function = @import("types.zig").Function;

pub const Async = @import("async.zig").Async;
pub const ThreadsafeFunction = @import("tsfn.zig").ThreadsafeFunction;
pub const Class = @import("class.zig").Class;

pub const module = @import("module.zig").module;

pub const convert = @import("convert.zig");
pub const fromJs = convert.fromJs;
pub const toJs = convert.toJs;
pub const jsName = @import("naming.zig").jsName;

/// `.d.ts` generation (comptime); used by the build step.
pub const typegen = @import("typegen.zig");

/// The allocator napi-zig uses internally. See `config.allocator`.
pub const allocator = config.allocator;

test {
    _ = @import("naming.zig");
    _ = @import("typegen.zig");
    _ = @import("tsfn.zig");
}
