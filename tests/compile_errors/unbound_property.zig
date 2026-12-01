// A run-time property bound to data must take that data first.
const napi = @import("napi");

const Scale = struct { factor: f64 };

fn scaled(value: f64) f64 {
    return value;
}

pub fn make(env: napi.Env) !napi.Value {
    const scale = try napi.bind(env, Scale{ .factor = 2 });
    return napi.defineClass(env, "Scaled", noop, &[_]napi.Property{
        .method("scaled", scaled, scale),
    });
}

fn noop() void {}

comptime {
    napi.module(@This());
}
