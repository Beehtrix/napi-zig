// A namespace's napi_members only renames: other options are an error.
const napi = @import("napi");

pub const ns = struct {
    pub const napi_namespace = true;
    pub const napi_members = .{ .hello = .{ .writable = false } };

    pub fn hello() u32 {
        return 1;
    }
};

comptime {
    napi.module(@This());
}
