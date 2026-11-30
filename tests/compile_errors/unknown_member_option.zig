// An option of napi_members that does not exist is an error.
const napi = @import("napi");

pub const Box = struct {
    size: u32,

    pub const napi_members = .{ .size = .{ .readonly = true } };

    pub fn grow(self: *Box) void {
        self.size += 1;
    }
};

comptime {
    napi.module(@This());
}
