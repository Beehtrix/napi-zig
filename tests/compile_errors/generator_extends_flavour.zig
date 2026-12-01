// A generator class may extend a generator class (1.15), even through a
// plain class, but only one of its own flavour: its prototype would get
// both protocols otherwise.
const napi = @import("napi");

pub const Base = struct {
    id: u32 = 0,
    pub const napi_iterator = .async;
    pub fn next(_: *Base) ?u32 {
        return null;
    }
};

pub const Middle = struct {
    base: Base = .{},
    pub const napi_extends = Base;
    pub fn get(self: *Middle) u32 {
        return self.base.id;
    }
};

pub const Gen = struct {
    middle: Middle = .{},
    pub const napi_extends = Middle;
    pub const napi_iterator = .sync;
    pub fn next(_: *Gen) ?u32 {
        return null;
    }
};

comptime {
    napi.module(@This());
}
