const napi = @import("napi");

pub fn resize(width: u32, pixels: [*]const u8) void {
    _ = .{ width, pixels };
}

comptime {
    napi.module(@This());
}
