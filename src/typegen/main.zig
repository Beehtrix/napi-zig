//! Host-side `.d.ts` writer.
//!
//!     typegen <output.d.ts> <model.o> [addon-root-source.zig]
//!
//! `model.o` is the object file built from `embed.zig` for the addon's
//! target; it contains the addon's type model as JSON. This tool finds it,
//! adds what reflection cannot know - parameter names and doc comments,
//! recovered from the source file - and prints the declarations.

const std = @import("std");
const typegen = @import("napi").typegen;

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    if (args.len < 3) {
        std.debug.print("usage: {s} <output.d.ts> <model.o> [source.zig]\n", .{args[0]});
        return error.InvalidArguments;
    }
    const cwd = std.Io.Dir.cwd();

    const object = try cwd.readFileAlloc(init.io, args[2], arena, .unlimited);
    const json = typegen.findEmbedded(object) orelse {
        std.debug.print("napi-zig: no type model found in {s}\n", .{args[2]});
        return error.ModelNotFound;
    };
    const decls = try typegen.decode(arena, json);

    var source_info: ?typegen.SourceInfo = null;
    if (args.len >= 4) {
        const source = try cwd.readFileAllocOptions(init.io, args[3], arena, .unlimited, .of(u8), 0);
        source_info = try typegen.SourceInfo.parse(arena, source);
    }

    var out: std.Io.Writer.Allocating = .init(arena);
    try typegen.render(&out.writer, decls, if (source_info) |*s| s else null);
    try cwd.writeFile(init.io, .{ .sub_path = args[1], .data = out.written() });
}
