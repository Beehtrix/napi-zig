//! Host-side `.d.ts` generator.
//!
//! Built by `napi.addAddon` with the addon's root file imported as `addon`
//! and the `napi` module in typegen mode. Usage:
//!
//!     typegen <output.d.ts> [addon-root-source.zig]

const std = @import("std");
const napi = @import("napi");
const addon = @import("addon");

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    if (args.len < 2) {
        std.debug.print("usage: {s} <output.d.ts> [source.zig]\n", .{args[0]});
        return error.InvalidArguments;
    }

    var source_info: ?napi.typegen.SourceInfo = null;
    if (args.len >= 3) {
        const source = try std.Io.Dir.cwd().readFileAllocOptions(init.io, args[2], arena, .unlimited, .of(u8), 0);
        source_info = try napi.typegen.SourceInfo.parse(arena, source);
    }

    const text = try napi.typegen.declarations(arena, addon, if (source_info) |*s| s else null);
    try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = args[1], .data = text });
}
