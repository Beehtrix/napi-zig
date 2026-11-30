//! Hand-written declarations of the Node-API C ABI (Node-API version 8).
//!
//! Declaring the ABI in Zig (instead of translating `node_api.h`) means an
//! addon compiles without any C header or C toolchain. The upstream headers
//! are vendored in `vendor/node-api-headers` for reference; `zig build test`
//! checks that every symbol declared here exists in the upstream `.def` files.

pub const napi_env = ?*opaque {};
pub const napi_value = ?*opaque {};
pub const napi_ref = ?*opaque {};
pub const napi_handle_scope = ?*opaque {};
pub const napi_escapable_handle_scope = ?*opaque {};
pub const napi_callback_info = ?*opaque {};
pub const napi_deferred = ?*opaque {};
pub const napi_async_work = ?*opaque {};
pub const napi_threadsafe_function = ?*opaque {};

pub const napi_status = enum(c_uint) {
    ok,
    invalid_arg,
    object_expected,
    string_expected,
    name_expected,
    function_expected,
    number_expected,
    boolean_expected,
    array_expected,
    generic_failure,
    pending_exception,
    cancelled,
    escape_called_twice,
    handle_scope_mismatch,
    callback_scope_mismatch,
    queue_full,
    closing,
    bigint_expected,
    date_expected,
    arraybuffer_expected,
    detachable_arraybuffer_expected,
    would_deadlock,
    no_external_buffers_allowed,
    cannot_run_js,
    _,
};

pub const napi_valuetype = enum(c_uint) {
    undefined,
    null,
    boolean,
    number,
    string,
    symbol,
    object,
    function,
    external,
    bigint,
    _,
};

pub const napi_typedarray_type = enum(c_uint) {
    int8_array,
    uint8_array,
    uint8_clamped_array,
    int16_array,
    uint16_array,
    int32_array,
    uint32_array,
    float32_array,
    float64_array,
    bigint64_array,
    biguint64_array,
    float16_array,
    _,
};

pub const napi_property_attributes = c_uint;
pub const napi_default: napi_property_attributes = 0;
pub const napi_writable: napi_property_attributes = 1 << 0;
pub const napi_enumerable: napi_property_attributes = 1 << 1;
pub const napi_configurable: napi_property_attributes = 1 << 2;
pub const napi_static: napi_property_attributes = 1 << 10;
pub const napi_default_method: napi_property_attributes = napi_writable | napi_configurable;
pub const napi_default_jsproperty: napi_property_attributes = napi_writable | napi_enumerable | napi_configurable;

pub const napi_threadsafe_function_release_mode = enum(c_uint) { release, abort };
pub const napi_threadsafe_function_call_mode = enum(c_uint) { nonblocking, blocking };

pub const napi_callback = ?*const fn (env: napi_env, info: napi_callback_info) callconv(.c) napi_value;
pub const napi_finalize = ?*const fn (env: napi_env, data: ?*anyopaque, hint: ?*anyopaque) callconv(.c) void;
pub const napi_async_execute_callback = ?*const fn (env: napi_env, data: ?*anyopaque) callconv(.c) void;
pub const napi_async_complete_callback = ?*const fn (env: napi_env, status: napi_status, data: ?*anyopaque) callconv(.c) void;
pub const napi_threadsafe_function_call_js = ?*const fn (env: napi_env, js_callback: napi_value, context: ?*anyopaque, data: ?*anyopaque) callconv(.c) void;

pub const napi_property_descriptor = extern struct {
    utf8name: ?[*:0]const u8 = null,
    name: napi_value = null,
    method: napi_callback = null,
    getter: napi_callback = null,
    setter: napi_callback = null,
    value: napi_value = null,
    attributes: napi_property_attributes = napi_default,
    data: ?*anyopaque = null,
};

pub const napi_extended_error_info = extern struct {
    error_message: ?[*:0]const u8,
    engine_reserved: ?*anyopaque,
    engine_error_code: u32,
    error_code: napi_status,
};

pub const napi_type_tag = extern struct {
    lower: u64,
    upper: u64,
};

pub const napi_node_version = extern struct {
    major: u32,
    minor: u32,
    patch: u32,
    release: ?[*:0]const u8,
};

pub const NAPI_AUTO_LENGTH: usize = @import("std").math.maxInt(usize);

// --- errors -----------------------------------------------------------------
pub extern fn napi_get_last_error_info(env: napi_env, result: *?*const napi_extended_error_info) napi_status;
pub extern fn napi_throw(env: napi_env, @"error": napi_value) napi_status;
pub extern fn napi_throw_error(env: napi_env, code: ?[*:0]const u8, msg: [*:0]const u8) napi_status;
pub extern fn napi_throw_type_error(env: napi_env, code: ?[*:0]const u8, msg: [*:0]const u8) napi_status;
pub extern fn napi_throw_range_error(env: napi_env, code: ?[*:0]const u8, msg: [*:0]const u8) napi_status;
pub extern fn napi_create_error(env: napi_env, code: napi_value, msg: napi_value, result: *napi_value) napi_status;
pub extern fn napi_create_type_error(env: napi_env, code: napi_value, msg: napi_value, result: *napi_value) napi_status;
pub extern fn napi_create_range_error(env: napi_env, code: napi_value, msg: napi_value, result: *napi_value) napi_status;
pub extern fn napi_is_error(env: napi_env, value: napi_value, result: *bool) napi_status;
pub extern fn napi_is_exception_pending(env: napi_env, result: *bool) napi_status;
pub extern fn napi_get_and_clear_last_exception(env: napi_env, result: *napi_value) napi_status;
pub extern fn napi_fatal_error(location: ?[*]const u8, location_len: usize, message: ?[*]const u8, message_len: usize) noreturn;

// --- singletons / primitives --------------------------------------------------
pub extern fn napi_get_undefined(env: napi_env, result: *napi_value) napi_status;
pub extern fn napi_get_null(env: napi_env, result: *napi_value) napi_status;
pub extern fn napi_get_global(env: napi_env, result: *napi_value) napi_status;
pub extern fn napi_get_boolean(env: napi_env, value: bool, result: *napi_value) napi_status;
pub extern fn napi_typeof(env: napi_env, value: napi_value, result: *napi_valuetype) napi_status;

pub extern fn napi_create_double(env: napi_env, value: f64, result: *napi_value) napi_status;
pub extern fn napi_create_int32(env: napi_env, value: i32, result: *napi_value) napi_status;
pub extern fn napi_create_uint32(env: napi_env, value: u32, result: *napi_value) napi_status;
pub extern fn napi_create_int64(env: napi_env, value: i64, result: *napi_value) napi_status;
pub extern fn napi_create_bigint_int64(env: napi_env, value: i64, result: *napi_value) napi_status;
pub extern fn napi_create_bigint_uint64(env: napi_env, value: u64, result: *napi_value) napi_status;
pub extern fn napi_create_bigint_words(env: napi_env, sign_bit: c_int, word_count: usize, words: [*]const u64, result: *napi_value) napi_status;
pub extern fn napi_create_string_utf8(env: napi_env, str: ?[*]const u8, length: usize, result: *napi_value) napi_status;
pub extern fn napi_create_symbol(env: napi_env, description: napi_value, result: *napi_value) napi_status;

pub extern fn napi_get_value_double(env: napi_env, value: napi_value, result: *f64) napi_status;
pub extern fn napi_get_value_int32(env: napi_env, value: napi_value, result: *i32) napi_status;
pub extern fn napi_get_value_uint32(env: napi_env, value: napi_value, result: *u32) napi_status;
pub extern fn napi_get_value_int64(env: napi_env, value: napi_value, result: *i64) napi_status;
pub extern fn napi_get_value_bool(env: napi_env, value: napi_value, result: *bool) napi_status;
pub extern fn napi_get_value_bigint_int64(env: napi_env, value: napi_value, result: *i64, lossless: *bool) napi_status;
pub extern fn napi_get_value_bigint_uint64(env: napi_env, value: napi_value, result: *u64, lossless: *bool) napi_status;
pub extern fn napi_get_value_bigint_words(env: napi_env, value: napi_value, sign_bit: ?*c_int, word_count: *usize, words: ?[*]u64) napi_status;
pub extern fn napi_get_value_string_utf8(env: napi_env, value: napi_value, buf: ?[*]u8, bufsize: usize, result: ?*usize) napi_status;

pub extern fn napi_coerce_to_bool(env: napi_env, value: napi_value, result: *napi_value) napi_status;
pub extern fn napi_coerce_to_number(env: napi_env, value: napi_value, result: *napi_value) napi_status;
pub extern fn napi_coerce_to_string(env: napi_env, value: napi_value, result: *napi_value) napi_status;
pub extern fn napi_strict_equals(env: napi_env, lhs: napi_value, rhs: napi_value, result: *bool) napi_status;
pub extern fn napi_instanceof(env: napi_env, object: napi_value, constructor: napi_value, result: *bool) napi_status;

// --- objects ------------------------------------------------------------------
pub extern fn napi_create_object(env: napi_env, result: *napi_value) napi_status;
pub extern fn napi_get_property(env: napi_env, object: napi_value, key: napi_value, result: *napi_value) napi_status;
pub extern fn napi_set_property(env: napi_env, object: napi_value, key: napi_value, value: napi_value) napi_status;
pub extern fn napi_has_property(env: napi_env, object: napi_value, key: napi_value, result: *bool) napi_status;
pub extern fn napi_get_named_property(env: napi_env, object: napi_value, utf8name: [*:0]const u8, result: *napi_value) napi_status;
pub extern fn napi_set_named_property(env: napi_env, object: napi_value, utf8name: [*:0]const u8, value: napi_value) napi_status;
pub extern fn napi_has_named_property(env: napi_env, object: napi_value, utf8name: [*:0]const u8, result: *bool) napi_status;
pub extern fn napi_get_property_names(env: napi_env, object: napi_value, result: *napi_value) napi_status;
pub extern fn napi_define_properties(env: napi_env, object: napi_value, property_count: usize, properties: [*]const napi_property_descriptor) napi_status;
pub extern fn napi_object_freeze(env: napi_env, object: napi_value) napi_status;

// --- arrays -------------------------------------------------------------------
pub extern fn napi_create_array_with_length(env: napi_env, length: usize, result: *napi_value) napi_status;
pub extern fn napi_is_array(env: napi_env, value: napi_value, result: *bool) napi_status;
pub extern fn napi_get_array_length(env: napi_env, value: napi_value, result: *u32) napi_status;
pub extern fn napi_get_element(env: napi_env, object: napi_value, index: u32, result: *napi_value) napi_status;
pub extern fn napi_set_element(env: napi_env, object: napi_value, index: u32, value: napi_value) napi_status;

// --- binary data --------------------------------------------------------------
pub extern fn napi_create_arraybuffer(env: napi_env, byte_length: usize, data: ?*?*anyopaque, result: *napi_value) napi_status;
pub extern fn napi_is_arraybuffer(env: napi_env, value: napi_value, result: *bool) napi_status;
pub extern fn napi_get_arraybuffer_info(env: napi_env, arraybuffer: napi_value, data: ?*?*anyopaque, byte_length: ?*usize) napi_status;
pub extern fn napi_create_typedarray(env: napi_env, @"type": napi_typedarray_type, length: usize, arraybuffer: napi_value, byte_offset: usize, result: *napi_value) napi_status;
pub extern fn napi_is_typedarray(env: napi_env, value: napi_value, result: *bool) napi_status;
pub extern fn napi_get_typedarray_info(env: napi_env, typedarray: napi_value, @"type": ?*napi_typedarray_type, length: ?*usize, data: ?*?*anyopaque, arraybuffer: ?*napi_value, byte_offset: ?*usize) napi_status;
pub extern fn napi_create_buffer(env: napi_env, length: usize, data: ?*?*anyopaque, result: *napi_value) napi_status;
pub extern fn napi_create_buffer_copy(env: napi_env, length: usize, data: ?*const anyopaque, result_data: ?*?*anyopaque, result: *napi_value) napi_status;
pub extern fn napi_is_buffer(env: napi_env, value: napi_value, result: *bool) napi_status;
pub extern fn napi_get_buffer_info(env: napi_env, value: napi_value, data: ?*?*anyopaque, length: ?*usize) napi_status;

pub extern fn napi_create_external_buffer(env: napi_env, length: usize, data: ?*anyopaque, finalize_cb: napi_finalize, finalize_hint: ?*anyopaque, result: *napi_value) napi_status;
pub extern fn napi_create_external_arraybuffer(env: napi_env, external_data: ?*anyopaque, byte_length: usize, finalize_cb: napi_finalize, finalize_hint: ?*anyopaque, result: *napi_value) napi_status;

// --- dates --------------------------------------------------------------------
pub extern fn napi_create_date(env: napi_env, time: f64, result: *napi_value) napi_status;
pub extern fn napi_is_date(env: napi_env, value: napi_value, is_date: *bool) napi_status;
pub extern fn napi_get_date_value(env: napi_env, value: napi_value, result: *f64) napi_status;

// --- functions ----------------------------------------------------------------
pub extern fn napi_create_function(env: napi_env, utf8name: ?[*]const u8, length: usize, cb: napi_callback, data: ?*anyopaque, result: *napi_value) napi_status;
pub extern fn napi_call_function(env: napi_env, recv: napi_value, func: napi_value, argc: usize, argv: ?[*]const napi_value, result: ?*napi_value) napi_status;
pub extern fn napi_get_cb_info(env: napi_env, cbinfo: napi_callback_info, argc: ?*usize, argv: ?[*]napi_value, this_arg: ?*napi_value, data: ?*?*anyopaque) napi_status;
pub extern fn napi_get_new_target(env: napi_env, cbinfo: napi_callback_info, result: *napi_value) napi_status;
pub extern fn napi_new_instance(env: napi_env, constructor: napi_value, argc: usize, argv: ?[*]const napi_value, result: *napi_value) napi_status;

// --- classes / wrapping -------------------------------------------------------
pub extern fn napi_define_class(env: napi_env, utf8name: [*]const u8, length: usize, constructor: napi_callback, data: ?*anyopaque, property_count: usize, properties: ?[*]const napi_property_descriptor, result: *napi_value) napi_status;
pub extern fn napi_wrap(env: napi_env, js_object: napi_value, native_object: ?*anyopaque, finalize_cb: napi_finalize, finalize_hint: ?*anyopaque, result: ?*napi_ref) napi_status;
pub extern fn napi_unwrap(env: napi_env, js_object: napi_value, result: *?*anyopaque) napi_status;
pub extern fn napi_remove_wrap(env: napi_env, js_object: napi_value, result: ?*?*anyopaque) napi_status;
pub extern fn napi_type_tag_object(env: napi_env, value: napi_value, type_tag: *const napi_type_tag) napi_status;
pub extern fn napi_check_object_type_tag(env: napi_env, value: napi_value, type_tag: *const napi_type_tag, result: *bool) napi_status;
pub extern fn napi_create_external(env: napi_env, data: ?*anyopaque, finalize_cb: napi_finalize, finalize_hint: ?*anyopaque, result: *napi_value) napi_status;
pub extern fn napi_get_value_external(env: napi_env, value: napi_value, result: *?*anyopaque) napi_status;

// --- references / scopes ------------------------------------------------------
pub extern fn napi_create_reference(env: napi_env, value: napi_value, initial_refcount: u32, result: *napi_ref) napi_status;
pub extern fn napi_delete_reference(env: napi_env, ref: napi_ref) napi_status;
pub extern fn napi_reference_ref(env: napi_env, ref: napi_ref, result: ?*u32) napi_status;
pub extern fn napi_reference_unref(env: napi_env, ref: napi_ref, result: ?*u32) napi_status;
pub extern fn napi_get_reference_value(env: napi_env, ref: napi_ref, result: *napi_value) napi_status;
pub extern fn napi_open_handle_scope(env: napi_env, result: *napi_handle_scope) napi_status;
pub extern fn napi_close_handle_scope(env: napi_env, scope: napi_handle_scope) napi_status;
pub extern fn napi_set_instance_data(env: napi_env, data: ?*anyopaque, finalize_cb: napi_finalize, finalize_hint: ?*anyopaque) napi_status;
pub extern fn napi_get_instance_data(env: napi_env, data: *?*anyopaque) napi_status;
pub extern fn napi_adjust_external_memory(env: napi_env, change_in_bytes: i64, adjusted_value: *i64) napi_status;

// --- promises -----------------------------------------------------------------
pub extern fn napi_create_promise(env: napi_env, deferred: *napi_deferred, promise: *napi_value) napi_status;
pub extern fn napi_resolve_deferred(env: napi_env, deferred: napi_deferred, resolution: napi_value) napi_status;
pub extern fn napi_reject_deferred(env: napi_env, deferred: napi_deferred, rejection: napi_value) napi_status;
pub extern fn napi_is_promise(env: napi_env, value: napi_value, is_promise: *bool) napi_status;

// --- async work ---------------------------------------------------------------
pub extern fn napi_create_async_work(env: napi_env, async_resource: napi_value, async_resource_name: napi_value, execute: napi_async_execute_callback, complete: napi_async_complete_callback, data: ?*anyopaque, result: *napi_async_work) napi_status;
pub extern fn napi_delete_async_work(env: napi_env, work: napi_async_work) napi_status;
pub extern fn napi_queue_async_work(env: napi_env, work: napi_async_work) napi_status;
pub extern fn napi_cancel_async_work(env: napi_env, work: napi_async_work) napi_status;

// --- thread-safe functions ----------------------------------------------------
pub extern fn napi_create_threadsafe_function(env: napi_env, func: napi_value, async_resource: napi_value, async_resource_name: napi_value, max_queue_size: usize, initial_thread_count: usize, thread_finalize_data: ?*anyopaque, thread_finalize_cb: napi_finalize, context: ?*anyopaque, call_js_cb: napi_threadsafe_function_call_js, result: *napi_threadsafe_function) napi_status;
pub extern fn napi_call_threadsafe_function(func: napi_threadsafe_function, data: ?*anyopaque, is_blocking: napi_threadsafe_function_call_mode) napi_status;
pub extern fn napi_acquire_threadsafe_function(func: napi_threadsafe_function) napi_status;
pub extern fn napi_release_threadsafe_function(func: napi_threadsafe_function, mode: napi_threadsafe_function_release_mode) napi_status;
pub extern fn napi_ref_threadsafe_function(env: napi_env, func: napi_threadsafe_function) napi_status;
pub extern fn napi_unref_threadsafe_function(env: napi_env, func: napi_threadsafe_function) napi_status;

// --- cleanup hooks ------------------------------------------------------------
pub extern fn napi_add_env_cleanup_hook(env: napi_env, fun: ?*const fn (arg: ?*anyopaque) callconv(.c) void, arg: ?*anyopaque) napi_status;
pub extern fn napi_remove_env_cleanup_hook(env: napi_env, fun: ?*const fn (arg: ?*anyopaque) callconv(.c) void, arg: ?*anyopaque) napi_status;

// --- misc ---------------------------------------------------------------------
pub extern fn napi_get_version(env: napi_env, result: *u32) napi_status;
pub extern fn napi_get_node_version(env: napi_env, version: *?*const napi_node_version) napi_status;
