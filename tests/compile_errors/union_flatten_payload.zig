// A flattened union's payloads must be plain structs (or void): a number
// has no fields to put next to the tag.
const napi = @import("napi");

pub const Shape = union(enum) {
    pub const napi_union = .{ .tag = "kind", .flatten = true };

    circle: f64,
    empty,
};

pub fn area(shape: Shape) f64 {
    return switch (shape) {
        .circle => |r| r * r,
        .empty => 0,
    };
}

comptime {
    napi.module(@This());
}
