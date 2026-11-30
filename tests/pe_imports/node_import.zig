//! The control for `main.zig`: an addon linked the traditional way, against
//! the `node.exe` import library, which the checker must see importing it.

extern fn napi_create_object(env: ?*anyopaque, result: *?*anyopaque) callconv(.c) c_int;

export fn napi_register_module_v1(env: ?*anyopaque, exports: ?*anyopaque) callconv(.c) ?*anyopaque {
    var object: ?*anyopaque = null;
    _ = napi_create_object(env, &object);
    return exports;
}
