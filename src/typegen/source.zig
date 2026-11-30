//! Recovers what `@typeInfo` cannot provide - parameter names and doc
//! comments - from the addon's source file, using the Zig parser that ships
//! with the standard library.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Ast = std.zig.Ast;

pub const SourceInfo = struct {
    arena: std.heap.ArenaAllocator,
    /// Keyed by `name` for top-level decls and `Container.name` for members.
    entries: std.StringHashMapUnmanaged(Entry) = .empty,

    pub const Entry = struct {
        doc: ?[]const u8 = null,
        params: []const []const u8 = &.{},
    };

    pub fn parse(gpa: Allocator, source: [:0]const u8) Allocator.Error!SourceInfo {
        var info: SourceInfo = .{ .arena = .init(gpa) };
        errdefer info.deinit();

        var tree = try Ast.parse(gpa, source, .{});
        defer tree.deinit(gpa);
        try info.walk(&tree, tree.rootDecls(), null);
        return info;
    }

    pub fn deinit(info: *SourceInfo) void {
        info.arena.deinit();
    }

    pub fn paramNames(info: *const SourceInfo, container: ?[]const u8, name: []const u8) []const []const u8 {
        const entry = info.find(container, name) orelse return &.{};
        return entry.params;
    }

    pub fn doc(info: *const SourceInfo, container: ?[]const u8, name: []const u8) ?[]const u8 {
        const entry = info.find(container, name) orelse return null;
        return entry.doc;
    }

    fn find(info: *const SourceInfo, container: ?[]const u8, name: []const u8) ?Entry {
        var buf: [512]u8 = undefined;
        const key = if (container) |c_name|
            std.fmt.bufPrint(&buf, "{s}.{s}", .{ c_name, name }) catch return null
        else
            name;
        return info.entries.get(key);
    }

    fn walk(info: *SourceInfo, tree: *const Ast, members: []const Ast.Node.Index, container: ?[]const u8) Allocator.Error!void {
        const arena = info.arena.allocator();
        for (members) |node| {
            var proto_buf: [1]Ast.Node.Index = undefined;
            if (tree.nodeTag(node) == .fn_decl) {
                const proto = tree.fullFnProto(&proto_buf, node) orelse continue;
                const name_token = proto.name_token orelse continue;
                var names: std.ArrayList([]const u8) = .empty;
                var it = proto.iterate(tree);
                while (it.next()) |param| {
                    const param_name = if (param.name_token) |t| identifier(tree.tokenSlice(t)) else "";
                    try names.append(arena, try arena.dupe(u8, param_name));
                }
                try info.put(container, identifier(tree.tokenSlice(name_token)), .{
                    .doc = try docBefore(arena, tree, proto.firstToken()),
                    .params = names.items,
                });
            } else if (tree.fullVarDecl(node)) |var_decl| {
                const name = identifier(tree.tokenSlice(var_decl.ast.mut_token + 1));
                try info.put(container, name, .{ .doc = try docBefore(arena, tree, var_decl.firstToken()) });
                // Only one level of nesting is exported, so only one is walked.
                if (container != null) continue;
                const init_node = var_decl.ast.init_node.unwrap() orelse continue;
                var container_buf: [2]Ast.Node.Index = undefined;
                const decl = tree.fullContainerDecl(&container_buf, init_node) orelse continue;
                try info.walk(tree, decl.ast.members, name);
            } else if (tree.fullContainerField(node)) |field| {
                if (field.ast.tuple_like) continue;
                const name = identifier(tree.tokenSlice(field.ast.main_token));
                try info.put(container, name, .{ .doc = try docBefore(arena, tree, field.firstToken()) });
            }
        }
    }

    fn put(info: *SourceInfo, container: ?[]const u8, name: []const u8, entry: Entry) Allocator.Error!void {
        const arena = info.arena.allocator();
        const key = if (container) |c_name|
            try std.fmt.allocPrint(arena, "{s}.{s}", .{ c_name, name })
        else
            try arena.dupe(u8, name);
        try info.entries.put(arena, key, entry);
    }

    /// Strips `@"..."` quoting from an identifier token.
    fn identifier(raw: []const u8) []const u8 {
        if (raw.len >= 3 and raw[0] == '@' and raw[1] == '"') return raw[2 .. raw.len - 1];
        return raw;
    }

    /// Collects the `///` lines immediately preceding `first_token`.
    fn docBefore(arena: Allocator, tree: *const Ast, first_token: Ast.TokenIndex) Allocator.Error!?[]const u8 {
        var start = first_token;
        while (start > 0 and tree.tokenTag(start - 1) == .doc_comment) start -= 1;
        if (start == first_token) return null;

        var out: std.ArrayList(u8) = .empty;
        var token = start;
        while (token < first_token) : (token += 1) {
            var line = tree.tokenSlice(token);
            line = line["///".len..];
            if (line.len > 0 and line[0] == ' ') line = line[1..];
            line = std.mem.trimEnd(u8, line, " \r");
            // Keep the comment from terminating the JSDoc block.
            if (out.items.len != 0) try out.append(arena, '\n');
            var rest = line;
            while (std.mem.indexOf(u8, rest, "*/")) |pos| {
                try out.appendSlice(arena, rest[0..pos]);
                try out.appendSlice(arena, "*\\/");
                rest = rest[pos + 2 ..];
            }
            try out.appendSlice(arena, rest);
        }
        return out.items;
    }
};

test SourceInfo {
    var info = try SourceInfo.parse(std.testing.allocator,
        \\const std = @import("std");
        \\
        \\/// Adds two numbers.
        \\/// Second line.
        \\pub fn sum(a: i32, b: i32) i32 {
        \\    return a + b;
        \\}
        \\
        \\/// A counter.
        \\pub const Counter = struct {
        \\    /// Current value.
        \\    value: i64,
        \\
        \\    pub fn init(start: i64) Counter {
        \\        return .{ .value = start };
        \\    }
        \\
        \\    /// Increments.
        \\    pub fn inc(self: *Counter, by: i64) void {
        \\        self.value += by;
        \\    }
        \\};
    );
    defer info.deinit();

    try std.testing.expectEqualStrings("Adds two numbers.\nSecond line.", info.doc(null, "sum").?);
    try std.testing.expectEqual(2, info.paramNames(null, "sum").len);
    try std.testing.expectEqualStrings("b", info.paramNames(null, "sum")[1]);
    try std.testing.expectEqualStrings("A counter.", info.doc(null, "Counter").?);
    try std.testing.expectEqualStrings("Current value.", info.doc("Counter", "value").?);
    try std.testing.expectEqualStrings("start", info.paramNames("Counter", "init")[0]);
    try std.testing.expectEqualStrings("by", info.paramNames("Counter", "inc")[1]);
    try std.testing.expectEqualStrings("Increments.", info.doc("Counter", "inc").?);
    try std.testing.expect(info.doc("Counter", "init") == null);
}
