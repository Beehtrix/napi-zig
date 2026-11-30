const std = @import("std");
const napi = @import("napi");

const Hidden = struct {
    value: u32,

    pub fn get(self: Hidden) u32 {
        return self.value;
    }
};

pub fn make() Hidden {
    return .{ .value = 1 };
}

comptime {
    napi.module(@This());
}
