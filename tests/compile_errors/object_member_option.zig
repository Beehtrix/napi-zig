// A plain object's field cannot be keyed by a symbol: napi_members of a
// plain struct only takes the options that make sense for its properties.
const napi = @import("napi");

pub const Point = struct {
    pub const napi_members = .{ .x = .{ .symbol = .iterator } };

    x: f64,
    y: f64,
};

pub fn norm(p: Point) f64 {
    return @sqrt(p.x * p.x + p.y * p.y);
}

comptime {
    napi.module(@This());
}
