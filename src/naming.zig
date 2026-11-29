//! Comptime name mapping between Zig and JavaScript conventions.
//!
//! Zig fields and functions are often `snake_case`; JavaScript expects
//! `camelCase`. Both the runtime binding and the `.d.ts` generator use
//! `jsName`, so the two can never disagree.

const std = @import("std");

/// Converts `snake_case` to `camelCase` at comptime.
///
/// Names without a lowercase letter (`MAX_SIZE`) and leading/trailing
/// underscores are kept as they are.
pub fn jsName(comptime name: []const u8) [:0]const u8 {
    comptime {
        var has_lower = false;
        var has_inner_underscore = false;
        for (name, 0..) |ch, i| {
            if (std.ascii.isLower(ch)) has_lower = true;
            if (ch == '_' and i != 0 and i != name.len - 1) has_inner_underscore = true;
        }
        if (!has_lower or !has_inner_underscore) return name ++ "";

        var buf: [name.len]u8 = undefined;
        var len: usize = 0;
        var upper_next = false;
        for (name, 0..) |ch, i| {
            if (ch == '_' and i != 0 and i != name.len - 1) {
                upper_next = len != 0;
                if (len == 0) {
                    buf[len] = ch;
                    len += 1;
                }
                continue;
            }
            buf[len] = if (upper_next) std.ascii.toUpper(ch) else ch;
            upper_next = false;
            len += 1;
        }
        const final = buf[0..len].*;
        return &final ++ "";
    }
}

test jsName {
    try std.testing.expectEqualStrings("fooBar", comptime jsName("foo_bar"));
    try std.testing.expectEqualStrings("fooBarBaz", comptime jsName("foo_bar_baz"));
    try std.testing.expectEqualStrings("alreadyCamel", comptime jsName("alreadyCamel"));
    try std.testing.expectEqualStrings("MAX_SIZE", comptime jsName("MAX_SIZE"));
    try std.testing.expectEqualStrings("_private", comptime jsName("_private"));
    try std.testing.expectEqualStrings("x", comptime jsName("x"));
    try std.testing.expectEqualStrings("http2Server", comptime jsName("http2_server"));
}
