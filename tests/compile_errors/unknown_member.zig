// napi_members must name members of the class: a typo is an error, not an
// option that silently does nothing.
const napi = @import("napi");

pub const Box = struct {
    size: u32,

    pub const napi_members = .{ .sise = .{ .writable = false } };

    pub fn grow(self: *Box) void {
        self.size += 1;
    }
};

comptime {
    napi.module(@This());
}
