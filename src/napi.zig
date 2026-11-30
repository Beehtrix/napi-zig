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
pub const OwnedBuffer = @import("types.zig").OwnedBuffer;
pub const Date = @import("types.zig").Date;
pub const Record = @import("types.zig").Record;
pub const Map = @import("types.zig").Map;

pub const Promise = @import("promise.zig").Promise;
pub const Deferred = @import("promise.zig").Deferred;

pub const Async = @import("async.zig").Async;
pub const AbortSignal = @import("async.zig").AbortSignal;
pub const CancelToken = @import("async.zig").CancelToken;
pub const Iterator = @import("iterator.zig").Iterator;
pub const ThreadsafeFunction = @import("tsfn.zig").ThreadsafeFunction;
pub const Class = @import("class.zig").Class;
pub const Reference = @import("class.zig").Reference;

pub const module = @import("module.zig").module;

pub const convert = @import("convert.zig");
pub const fromJs = convert.fromJs;
pub const toJs = convert.toJs;
pub const jsName = @import("naming.zig").jsName;

/// `.d.ts` generation (comptime); used by the build step.
pub const typegen = @import("typegen.zig");

/// The allocator napi-zig uses internally. See `config.allocator`.
pub const allocator = config.allocator;

test "c.zig only declares symbols that Node.js exports" {
    // Every extern must exist in the upstream module definition file;
    // a typo here would otherwise only show up as a load-time failure.
    const def: []const u8 = @embedFile("node_def");
    var exported: std.StringHashMapUnmanaged(void) = .empty;
    defer exported.deinit(std.testing.allocator);
    var lines = std.mem.tokenizeAny(u8, def, "\r\n");
    while (lines.next()) |line| try exported.put(std.testing.allocator, std.mem.trim(u8, line, " \t"), {});

    // The declarations are read from the source text: referencing the
    // externs themselves would require linking against node.
    const source: []const u8 = @embedFile("c.zig");
    const marker = "extern fn ";
    var checked: usize = 0;
    var rest = source;
    while (std.mem.indexOf(u8, rest, marker)) |pos| {
        rest = rest[pos + marker.len ..];
        const name = rest[0..std.mem.indexOfScalar(u8, rest, '(').?];
        if (!exported.contains(name)) {
            std.debug.print("src/c.zig declares '{s}', which node does not export\n", .{name});
            return error.UnknownSymbol;
        }
        checked += 1;
    }
    try std.testing.expect(checked > 100);
}

test {
    _ = @import("naming.zig");
    _ = @import("typegen.zig");
    _ = @import("tsfn.zig");
}
