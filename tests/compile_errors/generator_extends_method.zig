// A plain class that extends a generator class inherits its protocol: a
// method named `next` would replace the iterator's next().
const napi = @import("napi");

pub const Base = struct {
    id: u32 = 0,
    pub const napi_iterator = .sync;
    pub fn next(_: *Base) ?u32 {
        return null;
    }
};

pub const Plain = struct {
    base: Base = .{},
    pub const napi_extends = Base;
    pub fn next(self: *Plain) u32 {
        return self.base.id;
    }
};

comptime {
    napi.module(@This());
}
