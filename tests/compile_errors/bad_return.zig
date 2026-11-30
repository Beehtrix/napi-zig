const napi = @import("napi");

pub const Image = struct {
    width: u32,

    pub fn pixels(self: *Image) [*]u8 {
        _ = self;
        return undefined;
    }
};

comptime {
    napi.module(@This());
}
