// A payload field named like the tag of a flattened union would overwrite it.
const napi = @import("napi");

pub const Message = union(enum) {
    pub const napi_union = .{ .flatten = true };

    note: struct { type: []const u8, text: []const u8 },
    quit,
};

pub fn echo(message: Message) Message {
    return message;
}

comptime {
    napi.module(@This());
}
