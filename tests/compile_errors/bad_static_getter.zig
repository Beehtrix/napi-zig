const napi = @import("napi");

pub const Config = struct {
    level: u32,

    pub const napi_static_accessors = .{
        .default_level = .{ .get = defaultLevel },
    };

    fn defaultLevel(fallback: u32) u32 {
        return fallback;
    }

    pub fn get(self: *Config) u32 {
        return self.level;
    }
};

comptime {
    napi.module(@This());
}
