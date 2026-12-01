// A generator class that extends another replaces its protocol members, so
// they keep their types (the .d.ts would not type-check otherwise): here
// the items.
const napi = @import("napi");

pub const Base = struct {
    id: u32 = 0,
    pub const napi_iterator = .sync;
    pub fn next(_: *Base) ?u32 {
        return null;
    }
};

pub const Gen = struct {
    base: Base = .{},
    pub const napi_extends = Base;
    pub const napi_iterator = .sync;
    pub fn next(_: *Gen) ?[]const u8 {
        return null;
    }
};

comptime {
    napi.module(@This());
}
