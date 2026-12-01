// A generator class (napi_iterator) keeps its iteration state in its own
// box, so it cannot extend another class.
const napi = @import("napi");

pub const Base = struct {
    id: u32 = 0,
    pub fn get(self: *Base) u32 {
        return self.id;
    }
};

pub const Gen = struct {
    base: Base = .{},
    pub const napi_extends = Base;
    pub const napi_iterator = .sync;
    pub fn next(_: *Gen) ?u32 {
        return null;
    }
};

comptime {
    napi.module(@This());
}
