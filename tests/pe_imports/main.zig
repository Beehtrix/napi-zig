//! Checks which DLLs a Windows PE image imports, run by `zig build
//! test-unit` on addons cross-compiled for Windows (nothing here runs them):
//!
//!     pe_imports <image> [--forbid <dll>]... [--require <dll>]...
//!
//! Prints the DLLs of the import and the delay-import directory, and fails
//! if a forbidden one is among them (or a required one is not). DLL names
//! compare case-insensitively, as the Windows loader compares them.

const std = @import("std");

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    if (args.len < 2) return usage();

    var forbidden: std.ArrayList([]const u8) = .empty;
    var required: std.ArrayList([]const u8) = .empty;
    var i: usize = 2;
    while (i < args.len) : (i += 2) {
        if (i + 1 >= args.len) return usage();
        if (std.mem.eql(u8, args[i], "--forbid")) {
            try forbidden.append(arena, args[i + 1]);
        } else if (std.mem.eql(u8, args[i], "--require")) {
            try required.append(arena, args[i + 1]);
        } else return usage();
    }

    const image = try std.Io.Dir.cwd().readFileAlloc(init.io, args[1], arena, .limited(256 << 20));
    const imports = try importedDlls(arena, image);

    var failed = false;
    for (imports) |dll| {
        for (forbidden.items) |name| {
            if (std.ascii.eqlIgnoreCase(dll.name, name)) {
                std.debug.print("{s}: imports {s} ({s}), which it must not\n", .{ args[1], dll.name, @tagName(dll.kind) });
                failed = true;
            }
        }
    }
    for (required.items) |name| {
        for (imports) |dll| {
            if (std.ascii.eqlIgnoreCase(dll.name, name)) break;
        } else {
            std.debug.print("{s}: does not import {s}\n", .{ args[1], name });
            failed = true;
        }
    }
    if (failed) {
        for (imports) |dll| std.debug.print("  {s} import: {s}\n", .{ @tagName(dll.kind), dll.name });
        std.process.exit(1);
    }
}

fn usage() void {
    std.debug.print("usage: pe_imports <image> [--forbid <dll>]... [--require <dll>]...\n", .{});
    std.process.exit(2);
}

pub const Import = struct {
    kind: enum { load_time, delay },
    name: []const u8,
};

const Error = error{ NotPe, Truncated, OutOfMemory };

/// The DLLs named by the import directory (index 1) and the delay-import
/// directory (index 13) of a PE32 or PE32+ image.
pub fn importedDlls(gpa: std.mem.Allocator, image: []const u8) Error![]Import {
    if (image.len < 0x40 or !std.mem.eql(u8, image[0..2], "MZ")) return error.NotPe;
    const pe = try read(u32, image, 0x3c);
    if (!std.mem.eql(u8, try slice(image, pe, 4), "PE\x00\x00")) return error.NotPe;
    const coff = pe + 4;
    const section_count = try read(u16, image, coff + 2);
    const optional_size = try read(u16, image, coff + 16);
    const optional = coff + 20;
    const directories: usize = switch (try read(u16, image, optional)) {
        0x10b => optional + 96, // PE32
        0x20b => optional + 112, // PE32+
        else => return error.NotPe,
    };
    const directory_count = try read(u32, image, directories - 4);
    const sections = Sections{ .image = image, .table = optional + optional_size, .count = section_count };

    var list: std.ArrayList(Import) = .empty;
    errdefer list.deinit(gpa);
    // IMAGE_IMPORT_DESCRIPTOR: 20 bytes, the name RVA at offset 12.
    // ImgDelayDescr: 32 bytes, the name RVA at offset 4. Both lists end
    // with an all-zero entry.
    const kinds = [_]struct { index: u32, size: usize, name_at: usize, kind: @FieldType(Import, "kind") }{
        .{ .index = 1, .size = 20, .name_at = 12, .kind = .load_time },
        .{ .index = 13, .size = 32, .name_at = 4, .kind = .delay },
    };
    for (kinds) |k| {
        if (k.index >= directory_count) continue;
        const rva = try read(u32, image, directories + 8 * k.index);
        if (rva == 0) continue;
        var entry = try sections.offset(rva);
        while (true) : (entry += k.size) {
            const descriptor = try slice(image, entry, k.size);
            if (std.mem.allEqual(u8, descriptor, 0)) break;
            const name = try sections.offset(std.mem.readInt(u32, descriptor[k.name_at..][0..4], .little));
            const end = std.mem.indexOfScalarPos(u8, image, name, 0) orelse return error.Truncated;
            try list.append(gpa, .{ .kind = k.kind, .name = image[name..end] });
        }
    }
    return list.toOwnedSlice(gpa);
}

const Sections = struct {
    image: []const u8,
    table: usize,
    count: usize,

    /// The file offset of a relative virtual address.
    fn offset(s: Sections, rva: u32) Error!usize {
        for (0..s.count) |n| {
            const header = s.table + 40 * n;
            const virtual_size = try read(u32, s.image, header + 8);
            const virtual_address = try read(u32, s.image, header + 12);
            const raw_size = try read(u32, s.image, header + 16);
            const raw_offset = try read(u32, s.image, header + 20);
            if (rva >= virtual_address and rva < virtual_address + @max(virtual_size, raw_size)) {
                return raw_offset + (rva - virtual_address);
            }
        }
        return error.Truncated;
    }
};

fn slice(image: []const u8, at: usize, len: usize) Error![]const u8 {
    if (at + len > image.len) return error.Truncated;
    return image[at..][0..len];
}

fn read(comptime T: type, image: []const u8, at: usize) Error!T {
    return std.mem.readInt(T, (try slice(image, at, @sizeOf(T)))[0..@sizeOf(T)], .little);
}

test "not a PE image" {
    const elf: [64]u8 = .{ 0x7f, 'E', 'L', 'F' } ++ @as([60]u8, @splat(0));
    try std.testing.expectError(error.NotPe, importedDlls(std.testing.allocator, &elf));
}
