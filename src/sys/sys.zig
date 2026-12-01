//! Hand-written declarations of the Node-API C ABI (Node-API version 8).
//!
//! Declaring the ABI in Zig (instead of translating `node_api.h`) means an
//! addon compiles without any C header or C toolchain. The upstream headers
//! are vendored in `vendor/node-api-headers` for reference; `zig build test`
//! checks that every symbol declared here exists in the upstream `.def` files.
//!
//! Layout: types first, then `sig` (one function type per Node-API function,
//! the single source of truth), then generated `pub inline fn` wrappers so
//! that callers simply write `c.napi_create_object(env, &result)`.
//!
//! How a call reaches Node.js is `binding`:
//!   - `.import`: a normal import, bound by the loader when the addon is
//!     loaded (ELF/Mach-O lazy lookup against the host process);
//!   - `.delay_load`: import binding on Windows. The addon imports nothing
//!     from its host; each function is resolved on its first call from the
//!     module of the process that provides Node-API - the executable
//!     (`node.exe`, `bun.exe`, `deno.exe`, `electron.exe`, ...), else
//!     `node.dll` / `libnode.dll` - which is what node-gyp's delay-load hook
//!     achieves, without a delay-load helper or an import library;
//!   - `.dynamic` (`config.dynamic_host`): every function is looked up at
//!     registration by `bindHost()` (see `host.zig`), on every platform,
//!     with no import library at all.

const std = @import("std");
const builtin = @import("builtin");
const config = @import("napi_build_options");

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
pub const napi_key_collection_mode = enum(c_uint) { include_prototypes, own_only };
pub const napi_key_filter = c_uint;
pub const napi_key_all_properties: napi_key_filter = 0;
pub const napi_key_writable: napi_key_filter = 1;
pub const napi_key_enumerable: napi_key_filter = 1 << 1;
pub const napi_key_configurable: napi_key_filter = 1 << 2;
pub const napi_key_skip_strings: napi_key_filter = 1 << 3;
pub const napi_key_skip_symbols: napi_key_filter = 1 << 4;
pub const napi_key_conversion = enum(c_uint) { keep_numbers, numbers_to_strings };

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

pub const NAPI_AUTO_LENGTH: usize = std.math.maxInt(usize);

/// The C signature of every Node-API function napi-zig knows about.
pub const sig = struct {
    // --- errors -----------------------------------------------------------------
    pub const napi_get_last_error_info = fn (env: napi_env, result: *?*const napi_extended_error_info) callconv(.c) napi_status;
    pub const napi_throw = fn (env: napi_env, @"error": napi_value) callconv(.c) napi_status;
    pub const napi_throw_error = fn (env: napi_env, code: ?[*:0]const u8, msg: [*:0]const u8) callconv(.c) napi_status;
    pub const napi_throw_type_error = fn (env: napi_env, code: ?[*:0]const u8, msg: [*:0]const u8) callconv(.c) napi_status;
    pub const napi_throw_range_error = fn (env: napi_env, code: ?[*:0]const u8, msg: [*:0]const u8) callconv(.c) napi_status;
    pub const napi_create_error = fn (env: napi_env, code: napi_value, msg: napi_value, result: *napi_value) callconv(.c) napi_status;
    pub const napi_create_type_error = fn (env: napi_env, code: napi_value, msg: napi_value, result: *napi_value) callconv(.c) napi_status;
    pub const napi_create_range_error = fn (env: napi_env, code: napi_value, msg: napi_value, result: *napi_value) callconv(.c) napi_status;
    pub const napi_is_error = fn (env: napi_env, value: napi_value, result: *bool) callconv(.c) napi_status;
    pub const napi_is_exception_pending = fn (env: napi_env, result: *bool) callconv(.c) napi_status;
    pub const napi_get_and_clear_last_exception = fn (env: napi_env, result: *napi_value) callconv(.c) napi_status;
    pub const napi_fatal_exception = fn (env: napi_env, err: napi_value) callconv(.c) napi_status;
    pub const node_api_create_syntax_error = fn (env: napi_env, code: napi_value, msg: napi_value, result: *napi_value) callconv(.c) napi_status;
    pub const node_api_throw_syntax_error = fn (env: napi_env, code: ?[*:0]const u8, msg: [*:0]const u8) callconv(.c) napi_status;
    pub const napi_fatal_error = fn (location: ?[*]const u8, location_len: usize, message: ?[*]const u8, message_len: usize) callconv(.c) noreturn;

    // --- singletons / primitives --------------------------------------------------
    pub const napi_get_undefined = fn (env: napi_env, result: *napi_value) callconv(.c) napi_status;
    pub const napi_get_null = fn (env: napi_env, result: *napi_value) callconv(.c) napi_status;
    pub const napi_get_global = fn (env: napi_env, result: *napi_value) callconv(.c) napi_status;
    pub const napi_get_boolean = fn (env: napi_env, value: bool, result: *napi_value) callconv(.c) napi_status;
    pub const napi_typeof = fn (env: napi_env, value: napi_value, result: *napi_valuetype) callconv(.c) napi_status;

    pub const napi_create_double = fn (env: napi_env, value: f64, result: *napi_value) callconv(.c) napi_status;
    pub const napi_create_int32 = fn (env: napi_env, value: i32, result: *napi_value) callconv(.c) napi_status;
    pub const napi_create_uint32 = fn (env: napi_env, value: u32, result: *napi_value) callconv(.c) napi_status;
    pub const napi_create_int64 = fn (env: napi_env, value: i64, result: *napi_value) callconv(.c) napi_status;
    pub const napi_create_bigint_int64 = fn (env: napi_env, value: i64, result: *napi_value) callconv(.c) napi_status;
    pub const napi_create_bigint_uint64 = fn (env: napi_env, value: u64, result: *napi_value) callconv(.c) napi_status;
    pub const napi_create_bigint_words = fn (env: napi_env, sign_bit: c_int, word_count: usize, words: [*]const u64, result: *napi_value) callconv(.c) napi_status;
    pub const napi_create_string_utf8 = fn (env: napi_env, str: ?[*]const u8, length: usize, result: *napi_value) callconv(.c) napi_status;
    pub const napi_create_string_latin1 = fn (env: napi_env, str: ?[*]const u8, length: usize, result: *napi_value) callconv(.c) napi_status;
    pub const napi_create_string_utf16 = fn (env: napi_env, str: ?[*]const u16, length: usize, result: *napi_value) callconv(.c) napi_status;
    // Node-API 10. Only referenced when the addon declares that version (or
    // binds dynamically, where availability is checked at run time).
    pub const node_api_create_external_string_latin1 = fn (env: napi_env, str: [*]u8, length: usize, finalize_callback: napi_finalize, finalize_hint: ?*anyopaque, result: *napi_value, copied: ?*bool) callconv(.c) napi_status;
    pub const node_api_create_external_string_utf16 = fn (env: napi_env, str: [*]u16, length: usize, finalize_callback: napi_finalize, finalize_hint: ?*anyopaque, result: *napi_value, copied: ?*bool) callconv(.c) napi_status;
    pub const napi_create_symbol = fn (env: napi_env, description: napi_value, result: *napi_value) callconv(.c) napi_status;

    pub const napi_get_value_double = fn (env: napi_env, value: napi_value, result: *f64) callconv(.c) napi_status;
    pub const napi_get_value_int32 = fn (env: napi_env, value: napi_value, result: *i32) callconv(.c) napi_status;
    pub const napi_get_value_uint32 = fn (env: napi_env, value: napi_value, result: *u32) callconv(.c) napi_status;
    pub const napi_get_value_int64 = fn (env: napi_env, value: napi_value, result: *i64) callconv(.c) napi_status;
    pub const napi_get_value_bool = fn (env: napi_env, value: napi_value, result: *bool) callconv(.c) napi_status;
    pub const napi_get_value_bigint_int64 = fn (env: napi_env, value: napi_value, result: *i64, lossless: *bool) callconv(.c) napi_status;
    pub const napi_get_value_bigint_uint64 = fn (env: napi_env, value: napi_value, result: *u64, lossless: *bool) callconv(.c) napi_status;
    pub const napi_get_value_bigint_words = fn (env: napi_env, value: napi_value, sign_bit: ?*c_int, word_count: *usize, words: ?[*]u64) callconv(.c) napi_status;
    pub const napi_get_value_string_latin1 = fn (env: napi_env, value: napi_value, buf: ?[*]u8, bufsize: usize, result: ?*usize) callconv(.c) napi_status;
    pub const napi_get_value_string_utf8 = fn (env: napi_env, value: napi_value, buf: ?[*]u8, bufsize: usize, result: ?*usize) callconv(.c) napi_status;
    pub const napi_get_value_string_utf16 = fn (env: napi_env, value: napi_value, buf: ?[*]u16, bufsize: usize, result: ?*usize) callconv(.c) napi_status;

    pub const napi_coerce_to_bool = fn (env: napi_env, value: napi_value, result: *napi_value) callconv(.c) napi_status;
    pub const napi_coerce_to_number = fn (env: napi_env, value: napi_value, result: *napi_value) callconv(.c) napi_status;
    pub const napi_coerce_to_string = fn (env: napi_env, value: napi_value, result: *napi_value) callconv(.c) napi_status;
    pub const napi_strict_equals = fn (env: napi_env, lhs: napi_value, rhs: napi_value, result: *bool) callconv(.c) napi_status;
    pub const napi_instanceof = fn (env: napi_env, object: napi_value, constructor: napi_value, result: *bool) callconv(.c) napi_status;

    // --- objects ------------------------------------------------------------------
    pub const napi_create_object = fn (env: napi_env, result: *napi_value) callconv(.c) napi_status;
    pub const napi_get_property = fn (env: napi_env, object: napi_value, key: napi_value, result: *napi_value) callconv(.c) napi_status;
    pub const napi_set_property = fn (env: napi_env, object: napi_value, key: napi_value, value: napi_value) callconv(.c) napi_status;
    pub const napi_has_property = fn (env: napi_env, object: napi_value, key: napi_value, result: *bool) callconv(.c) napi_status;
    pub const napi_get_named_property = fn (env: napi_env, object: napi_value, utf8name: [*:0]const u8, result: *napi_value) callconv(.c) napi_status;
    pub const napi_set_named_property = fn (env: napi_env, object: napi_value, utf8name: [*:0]const u8, value: napi_value) callconv(.c) napi_status;
    pub const napi_has_named_property = fn (env: napi_env, object: napi_value, utf8name: [*:0]const u8, result: *bool) callconv(.c) napi_status;
    pub const napi_get_property_names = fn (env: napi_env, object: napi_value, result: *napi_value) callconv(.c) napi_status;
    pub const napi_define_properties = fn (env: napi_env, object: napi_value, property_count: usize, properties: [*]const napi_property_descriptor) callconv(.c) napi_status;
    pub const napi_object_freeze = fn (env: napi_env, object: napi_value) callconv(.c) napi_status;
    pub const napi_object_seal = fn (env: napi_env, object: napi_value) callconv(.c) napi_status;
    pub const napi_has_own_property = fn (env: napi_env, object: napi_value, key: napi_value, result: *bool) callconv(.c) napi_status;
    pub const napi_delete_property = fn (env: napi_env, object: napi_value, key: napi_value, result: ?*bool) callconv(.c) napi_status;
    pub const napi_get_all_property_names = fn (env: napi_env, object: napi_value, key_mode: napi_key_collection_mode, key_filter: napi_key_filter, key_conversion: napi_key_conversion, result: *napi_value) callconv(.c) napi_status;
    pub const napi_get_prototype = fn (env: napi_env, object: napi_value, result: *napi_value) callconv(.c) napi_status;
    pub const napi_coerce_to_object = fn (env: napi_env, value: napi_value, result: *napi_value) callconv(.c) napi_status;
    pub const node_api_create_property_key_latin1 = fn (env: napi_env, str: ?[*]const u8, length: usize, result: *napi_value) callconv(.c) napi_status;
    pub const node_api_create_property_key_utf8 = fn (env: napi_env, str: ?[*]const u8, length: usize, result: *napi_value) callconv(.c) napi_status;
    pub const node_api_create_property_key_utf16 = fn (env: napi_env, str: ?[*]const u16, length: usize, result: *napi_value) callconv(.c) napi_status;

    // --- arrays -------------------------------------------------------------------
    pub const napi_create_array_with_length = fn (env: napi_env, length: usize, result: *napi_value) callconv(.c) napi_status;
    pub const napi_is_array = fn (env: napi_env, value: napi_value, result: *bool) callconv(.c) napi_status;
    pub const napi_get_array_length = fn (env: napi_env, value: napi_value, result: *u32) callconv(.c) napi_status;
    pub const napi_get_element = fn (env: napi_env, object: napi_value, index: u32, result: *napi_value) callconv(.c) napi_status;
    pub const napi_set_element = fn (env: napi_env, object: napi_value, index: u32, value: napi_value) callconv(.c) napi_status;
    pub const napi_create_array = fn (env: napi_env, result: *napi_value) callconv(.c) napi_status;
    pub const napi_has_element = fn (env: napi_env, object: napi_value, index: u32, result: *bool) callconv(.c) napi_status;
    pub const napi_delete_element = fn (env: napi_env, object: napi_value, index: u32, result: ?*bool) callconv(.c) napi_status;

    // --- binary data --------------------------------------------------------------
    pub const napi_create_arraybuffer = fn (env: napi_env, byte_length: usize, data: ?*?*anyopaque, result: *napi_value) callconv(.c) napi_status;
    pub const napi_is_arraybuffer = fn (env: napi_env, value: napi_value, result: *bool) callconv(.c) napi_status;
    pub const napi_get_arraybuffer_info = fn (env: napi_env, arraybuffer: napi_value, data: ?*?*anyopaque, byte_length: ?*usize) callconv(.c) napi_status;
    pub const napi_create_typedarray = fn (env: napi_env, @"type": napi_typedarray_type, length: usize, arraybuffer: napi_value, byte_offset: usize, result: *napi_value) callconv(.c) napi_status;
    pub const napi_is_typedarray = fn (env: napi_env, value: napi_value, result: *bool) callconv(.c) napi_status;
    pub const napi_get_typedarray_info = fn (env: napi_env, typedarray: napi_value, @"type": ?*napi_typedarray_type, length: ?*usize, data: ?*?*anyopaque, arraybuffer: ?*napi_value, byte_offset: ?*usize) callconv(.c) napi_status;
    pub const napi_create_buffer = fn (env: napi_env, length: usize, data: ?*?*anyopaque, result: *napi_value) callconv(.c) napi_status;
    pub const napi_create_buffer_copy = fn (env: napi_env, length: usize, data: ?*const anyopaque, result_data: ?*?*anyopaque, result: *napi_value) callconv(.c) napi_status;
    pub const napi_is_buffer = fn (env: napi_env, value: napi_value, result: *bool) callconv(.c) napi_status;
    pub const napi_get_buffer_info = fn (env: napi_env, value: napi_value, data: ?*?*anyopaque, length: ?*usize) callconv(.c) napi_status;

    pub const napi_create_external_buffer = fn (env: napi_env, length: usize, data: ?*anyopaque, finalize_cb: napi_finalize, finalize_hint: ?*anyopaque, result: *napi_value) callconv(.c) napi_status;
    pub const napi_create_external_arraybuffer = fn (env: napi_env, external_data: ?*anyopaque, byte_length: usize, finalize_cb: napi_finalize, finalize_hint: ?*anyopaque, result: *napi_value) callconv(.c) napi_status;
    pub const napi_detach_arraybuffer = fn (env: napi_env, arraybuffer: napi_value) callconv(.c) napi_status;
    pub const napi_is_detached_arraybuffer = fn (env: napi_env, value: napi_value, result: *bool) callconv(.c) napi_status;
    pub const napi_create_dataview = fn (env: napi_env, length: usize, arraybuffer: napi_value, byte_offset: usize, result: *napi_value) callconv(.c) napi_status;
    pub const napi_is_dataview = fn (env: napi_env, value: napi_value, result: *bool) callconv(.c) napi_status;
    pub const napi_get_dataview_info = fn (env: napi_env, dataview: napi_value, bytelength: ?*usize, data: ?*?*anyopaque, arraybuffer: ?*napi_value, byte_offset: ?*usize) callconv(.c) napi_status;
    pub const node_api_create_buffer_from_arraybuffer = fn (env: napi_env, arraybuffer: napi_value, byte_offset: usize, byte_length: usize, result: *napi_value) callconv(.c) napi_status;

    // --- dates --------------------------------------------------------------------
    pub const napi_create_date = fn (env: napi_env, time: f64, result: *napi_value) callconv(.c) napi_status;
    pub const napi_is_date = fn (env: napi_env, value: napi_value, is_date: *bool) callconv(.c) napi_status;
    pub const napi_get_date_value = fn (env: napi_env, value: napi_value, result: *f64) callconv(.c) napi_status;

    // --- functions ----------------------------------------------------------------
    pub const napi_create_function = fn (env: napi_env, utf8name: ?[*]const u8, length: usize, cb: napi_callback, data: ?*anyopaque, result: *napi_value) callconv(.c) napi_status;
    pub const napi_call_function = fn (env: napi_env, recv: napi_value, func: napi_value, argc: usize, argv: ?[*]const napi_value, result: ?*napi_value) callconv(.c) napi_status;
    pub const napi_get_cb_info = fn (env: napi_env, cbinfo: napi_callback_info, argc: ?*usize, argv: ?[*]napi_value, this_arg: ?*napi_value, data: ?*?*anyopaque) callconv(.c) napi_status;
    pub const napi_get_new_target = fn (env: napi_env, cbinfo: napi_callback_info, result: *napi_value) callconv(.c) napi_status;
    pub const napi_new_instance = fn (env: napi_env, constructor: napi_value, argc: usize, argv: ?[*]const napi_value, result: *napi_value) callconv(.c) napi_status;

    // --- classes / wrapping -------------------------------------------------------
    pub const napi_define_class = fn (env: napi_env, utf8name: [*]const u8, length: usize, constructor: napi_callback, data: ?*anyopaque, property_count: usize, properties: ?[*]const napi_property_descriptor, result: *napi_value) callconv(.c) napi_status;
    pub const napi_wrap = fn (env: napi_env, js_object: napi_value, native_object: ?*anyopaque, finalize_cb: napi_finalize, finalize_hint: ?*anyopaque, result: ?*napi_ref) callconv(.c) napi_status;
    pub const napi_unwrap = fn (env: napi_env, js_object: napi_value, result: *?*anyopaque) callconv(.c) napi_status;
    pub const napi_remove_wrap = fn (env: napi_env, js_object: napi_value, result: ?*?*anyopaque) callconv(.c) napi_status;
    pub const napi_type_tag_object = fn (env: napi_env, value: napi_value, type_tag: *const napi_type_tag) callconv(.c) napi_status;
    pub const napi_check_object_type_tag = fn (env: napi_env, value: napi_value, type_tag: *const napi_type_tag, result: *bool) callconv(.c) napi_status;
    pub const napi_create_external = fn (env: napi_env, data: ?*anyopaque, finalize_cb: napi_finalize, finalize_hint: ?*anyopaque, result: *napi_value) callconv(.c) napi_status;
    pub const napi_get_value_external = fn (env: napi_env, value: napi_value, result: *?*anyopaque) callconv(.c) napi_status;
    pub const napi_add_finalizer = fn (env: napi_env, js_object: napi_value, finalize_data: ?*anyopaque, finalize_cb: napi_finalize, finalize_hint: ?*anyopaque, result: ?*napi_ref) callconv(.c) napi_status;

    // --- references / scopes ------------------------------------------------------
    pub const napi_create_reference = fn (env: napi_env, value: napi_value, initial_refcount: u32, result: *napi_ref) callconv(.c) napi_status;
    pub const napi_delete_reference = fn (env: napi_env, ref: napi_ref) callconv(.c) napi_status;
    pub const napi_reference_ref = fn (env: napi_env, ref: napi_ref, result: ?*u32) callconv(.c) napi_status;
    pub const napi_reference_unref = fn (env: napi_env, ref: napi_ref, result: ?*u32) callconv(.c) napi_status;
    pub const napi_get_reference_value = fn (env: napi_env, ref: napi_ref, result: *napi_value) callconv(.c) napi_status;
    pub const napi_open_handle_scope = fn (env: napi_env, result: *napi_handle_scope) callconv(.c) napi_status;
    pub const napi_close_handle_scope = fn (env: napi_env, scope: napi_handle_scope) callconv(.c) napi_status;
    pub const napi_open_escapable_handle_scope = fn (env: napi_env, result: *napi_escapable_handle_scope) callconv(.c) napi_status;
    pub const napi_close_escapable_handle_scope = fn (env: napi_env, scope: napi_escapable_handle_scope) callconv(.c) napi_status;
    pub const napi_escape_handle = fn (env: napi_env, scope: napi_escapable_handle_scope, escapee: napi_value, result: *napi_value) callconv(.c) napi_status;
    /// Not for an addon built with napi-zig: napi-zig keeps its per-env
    /// state here, and a call would replace it (classes, `Captured`, wakers
    /// and more break; a safe build panics). Use `napi.InstanceData(T)`.
    pub const napi_set_instance_data = fn (env: napi_env, data: ?*anyopaque, finalize_cb: napi_finalize, finalize_hint: ?*anyopaque) callconv(.c) napi_status;
    pub const napi_get_instance_data = fn (env: napi_env, data: *?*anyopaque) callconv(.c) napi_status;
    pub const napi_adjust_external_memory = fn (env: napi_env, change_in_bytes: i64, adjusted_value: *i64) callconv(.c) napi_status;

    // --- promises -----------------------------------------------------------------
    pub const napi_create_promise = fn (env: napi_env, deferred: *napi_deferred, promise: *napi_value) callconv(.c) napi_status;
    pub const napi_resolve_deferred = fn (env: napi_env, deferred: napi_deferred, resolution: napi_value) callconv(.c) napi_status;
    pub const napi_reject_deferred = fn (env: napi_env, deferred: napi_deferred, rejection: napi_value) callconv(.c) napi_status;
    pub const napi_is_promise = fn (env: napi_env, value: napi_value, is_promise: *bool) callconv(.c) napi_status;

    // --- async work ---------------------------------------------------------------
    pub const napi_create_async_work = fn (env: napi_env, async_resource: napi_value, async_resource_name: napi_value, execute: napi_async_execute_callback, complete: napi_async_complete_callback, data: ?*anyopaque, result: *napi_async_work) callconv(.c) napi_status;
    pub const napi_delete_async_work = fn (env: napi_env, work: napi_async_work) callconv(.c) napi_status;
    pub const napi_queue_async_work = fn (env: napi_env, work: napi_async_work) callconv(.c) napi_status;
    pub const napi_cancel_async_work = fn (env: napi_env, work: napi_async_work) callconv(.c) napi_status;

    // --- thread-safe functions ----------------------------------------------------
    pub const napi_create_threadsafe_function = fn (env: napi_env, func: napi_value, async_resource: napi_value, async_resource_name: napi_value, max_queue_size: usize, initial_thread_count: usize, thread_finalize_data: ?*anyopaque, thread_finalize_cb: napi_finalize, context: ?*anyopaque, call_js_cb: napi_threadsafe_function_call_js, result: *napi_threadsafe_function) callconv(.c) napi_status;
    pub const napi_call_threadsafe_function = fn (func: napi_threadsafe_function, data: ?*anyopaque, is_blocking: napi_threadsafe_function_call_mode) callconv(.c) napi_status;
    pub const napi_acquire_threadsafe_function = fn (func: napi_threadsafe_function) callconv(.c) napi_status;
    pub const napi_release_threadsafe_function = fn (func: napi_threadsafe_function, mode: napi_threadsafe_function_release_mode) callconv(.c) napi_status;
    pub const napi_ref_threadsafe_function = fn (env: napi_env, func: napi_threadsafe_function) callconv(.c) napi_status;
    pub const napi_unref_threadsafe_function = fn (env: napi_env, func: napi_threadsafe_function) callconv(.c) napi_status;
    pub const napi_get_threadsafe_function_context = fn (func: napi_threadsafe_function, result: *?*anyopaque) callconv(.c) napi_status;

    // --- cleanup hooks ------------------------------------------------------------
    pub const napi_add_env_cleanup_hook = fn (env: napi_env, fun: ?*const fn (arg: ?*anyopaque) callconv(.c) void, arg: ?*anyopaque) callconv(.c) napi_status;
    pub const napi_remove_env_cleanup_hook = fn (env: napi_env, fun: ?*const fn (arg: ?*anyopaque) callconv(.c) void, arg: ?*anyopaque) callconv(.c) napi_status;

    // --- misc ---------------------------------------------------------------------
    pub const napi_get_version = fn (env: napi_env, result: *u32) callconv(.c) napi_status;
    pub const napi_get_node_version = fn (env: napi_env, version: *?*const napi_node_version) callconv(.c) napi_status;
    pub const napi_run_script = fn (env: napi_env, script: napi_value, result: *napi_value) callconv(.c) napi_status;
    pub const node_api_get_module_file_name = fn (env: napi_env, result: *?[*:0]const u8) callconv(.c) napi_status;
    pub const node_api_symbol_for = fn (env: napi_env, utf8description: ?[*]const u8, length: usize, result: *napi_value) callconv(.c) napi_status;
};

const symbol_names = @typeInfo(sig).@"struct".decl_names;

// ---------------------------------------------------------------------------
// Reaching the host
// ---------------------------------------------------------------------------

pub const host_lookup = @import("host.zig");

/// How the Node-API functions are reached (see the top of this file).
pub const Binding = enum { import, delay_load, dynamic };

pub const binding: Binding = if (config.dynamic_host)
    .dynamic
else if (builtin.os.tag == .windows or config.delay_load)
    // A load-time import would have to name the host executable, and
    // Windows binds imports by file name: an addon importing from
    // `node.exe` cannot load in `bun.exe`. (`config.delay_load` elsewhere
    // is a testing aid that runs this code path on any platform.)
    .delay_load
else
    .import;

/// Runtime-resolved entry points (dynamic host binding and delay loading).
/// Dynamic binding fills every slot in `bindHost`; delay loading fills a
/// slot on the first call of its function. A filled slot is callable:
/// functions the host does not have point to a stub that fails with
/// `generic_failure`.
var table: [symbol_names.len]?*const anyopaque = @splat(null);
var available: [symbol_names.len]bool = @splat(false);
var provider: host_lookup.Provider = .{ .source = .none };
var bound = std.atomic.Value(bool).init(false);
/// 1 + index of the last missing function that was called, 0 for none.
var missing_called = std.atomic.Value(usize).init(0);

fn symbolIndex(comptime name: []const u8) usize {
    for (symbol_names, 0..) |candidate, i| {
        if (std.mem.eql(u8, candidate, name)) return i;
    }
    @compileError("unknown Node-API symbol '" ++ name ++ "'");
}

inline fn host(comptime name: [:0]const u8) *const @field(sig, name) {
    switch (binding) {
        .dynamic => {
            @setEvalBranchQuota(100_000);
            return @ptrCast(@alignCast(table[comptime symbolIndex(name)].?));
        },
        .delay_load => {
            @setEvalBranchQuota(100_000);
            const index = comptime symbolIndex(name);
            // A slot only ever goes from null to an address in a module
            // that stays loaded, so a relaxed load is enough here.
            const address = @atomicLoad(?*const anyopaque, &table[index], .monotonic) orelse delayLoad(index);
            return @ptrCast(@alignCast(address));
        },
        // On WebAssembly the functions are imports from the "napi" module,
        // which is what emnapi provides.
        .import => return @extern(*const @field(sig, name), .{
            .name = name,
            .library_name = if (builtin.cpu.arch.isWasm()) "napi" else null,
        }),
    }
}

/// Stands in for a function the host does not export. Every Node-API
/// function uses the C calling convention and (bar one) returns a status,
/// so a stub that ignores its arguments can replace any of them: the call
/// fails cleanly instead of jumping to a null pointer.
fn MissingStub(comptime index: usize) type {
    return struct {
        fn call() callconv(.c) napi_status {
            missing_called.store(index + 1, .release);
            return .generic_failure;
        }

        fn abort() callconv(.c) noreturn {
            std.process.abort();
        }
    };
}

/// The stub for each function, indexed like `symbol_names`.
const stubs = blk: {
    @setEvalBranchQuota(100_000);
    var list: [symbol_names.len]*const anyopaque = undefined;
    for (symbol_names, 0..) |name, i| {
        const returns = @typeInfo(@field(sig, name)).@"fn".return_type.?;
        list[i] = if (returns == noreturn) &MissingStub(i).abort else &MissingStub(i).call;
    }
    break :blk list;
};

/// Resolves the Node-API entry points from the running process. Called by
/// the module registration before anything else; a no-op with load-time
/// import binding. With dynamic binding it fills the whole table; with
/// delay loading it only finds the module the functions will come from.
/// Safe to call repeatedly and from several threads (they all compute the
/// same result).
pub fn bindHost() void {
    switch (binding) {
        .import => return,
        .delay_load => _ = delayProvider(),
        .dynamic => {
            if (bound.load(.acquire)) return;
            const found = host_lookup.locate(config.dynamic_host_scan);
            @setEvalBranchQuota(100_000);
            inline for (symbol_names, 0..) |name, i| {
                const address = found.symbol(name);
                @atomicStore(bool, &available[i], address != null, .release);
                @atomicStore(?*const anyopaque, &table[i], address orelse stubs[i], .release);
            }
            provider = found;
            bound.store(true, .release);
        },
    }
}

/// Delay loading: the module that provides Node-API, found on first use.
/// Threads that race here all find the same module.
fn delayProvider() host_lookup.Provider {
    if (!bound.load(.acquire)) {
        const found = host_lookup.locate(false);
        @atomicStore(?*anyopaque, &provider.module, found.module, .monotonic);
        @atomicStore(host_lookup.Source, &provider.source, found.source, .monotonic);
        bound.store(true, .release);
    }
    return .{
        .source = @atomicLoad(host_lookup.Source, &provider.source, .monotonic),
        .module = @atomicLoad(?*anyopaque, &provider.module, .monotonic),
    };
}

/// Delay loading: binds function `index` on its first call (the delay-load
/// helper of a PE delay import, in effect). A function the host lacks gets
/// its stub, so the call fails with a status naming it.
noinline fn delayLoad(index: usize) *const anyopaque {
    @branchHint(.cold);
    const address = delayProvider().symbol(symbol_names[index]);
    // (`available` first: `isAvailable` reads it after seeing the slot.)
    @atomicStore(bool, &available[index], address != null, .release);
    const callable = address orelse stubs[index];
    @atomicStore(?*const anyopaque, &table[index], callable, .release);
    return callable;
}

/// Where the Node-API functions come from. `.none` after `bindHost` means
/// the process does not provide Node-API at all.
pub fn hostSource() host_lookup.Source {
    return switch (binding) {
        .import => if (builtin.os.tag == .windows) .executable else .global_scope,
        .delay_load => delayProvider().source,
        .dynamic => provider.source,
    };
}

/// Whether the host provides `name`. Always true for load-time import
/// binding, where a missing function prevents the addon from loading in
/// the first place; delay loading looks the function up to answer.
pub fn isAvailable(comptime name: [:0]const u8) bool {
    const index = comptime symbolIndex(name);
    switch (binding) {
        .import => return true,
        .delay_load => if (@atomicLoad(?*const anyopaque, &table[index], .acquire) == null) {
            _ = delayLoad(index);
        },
        .dynamic => {},
    }
    return @atomicLoad(bool, &available[index], .acquire);
}

/// The first function in `names` the host lacks, if any.
pub fn firstMissing(comptime names: []const [:0]const u8) ?[:0]const u8 {
    inline for (names) |name| {
        if (!isAvailable(name)) return name;
    }
    return null;
}

/// If a missing function has been called since the last check, its name.
/// Lets the caller turn the stub's `generic_failure` into a precise error.
pub fn takeMissingCall() ?[:0]const u8 {
    if (binding == .import) return null;
    const value = missing_called.swap(0, .acq_rel);
    return if (value == 0) null else symbol_names[value - 1];
}

test "missing-function stubs fail cleanly" {
    const Stub = MissingStub(symbolIndex("napi_create_object"));
    // Called through the real signature, as `host()` would.
    const as_real: *const sig.napi_create_object = @ptrCast(&Stub.call);
    var result: napi_value = null;
    try std.testing.expectEqual(napi_status.generic_failure, as_real(null, &result));
    try std.testing.expectEqual(comptime symbolIndex("napi_create_object") + 1, missing_called.swap(0, .acq_rel));
}

test "delay loading binds a function on first use, or its stub" {
    // The test runner exports no Node-API, so the lookup finds nothing -
    // on every platform - and the slot gets the stub.
    const index = comptime symbolIndex("napi_get_undefined");
    const callable = delayLoad(index);
    try std.testing.expectEqual(stubs[index], callable);
    try std.testing.expectEqual(callable, table[index].?);
    try std.testing.expect(!available[index]);
    try std.testing.expectEqual(host_lookup.Source.none, delayProvider().source);
    var result: napi_value = null;
    const as_real: *const sig.napi_get_undefined = @ptrCast(@alignCast(callable));
    try std.testing.expectEqual(napi_status.generic_failure, as_real(null, &result));
    try std.testing.expectEqual(index + 1, missing_called.swap(0, .acq_rel));
    table[index] = null;
}

// BEGIN GENERATED WRAPPERS (tools/gen_c_wrappers.py)
pub inline fn napi_get_last_error_info(env: napi_env, result: *?*const napi_extended_error_info) napi_status {
    return host("napi_get_last_error_info")(env, result);
}

pub inline fn napi_throw(env: napi_env, @"error": napi_value) napi_status {
    return host("napi_throw")(env, @"error");
}

pub inline fn napi_throw_error(env: napi_env, code: ?[*:0]const u8, msg: [*:0]const u8) napi_status {
    return host("napi_throw_error")(env, code, msg);
}

pub inline fn napi_throw_type_error(env: napi_env, code: ?[*:0]const u8, msg: [*:0]const u8) napi_status {
    return host("napi_throw_type_error")(env, code, msg);
}

pub inline fn napi_throw_range_error(env: napi_env, code: ?[*:0]const u8, msg: [*:0]const u8) napi_status {
    return host("napi_throw_range_error")(env, code, msg);
}

pub inline fn napi_create_error(env: napi_env, code: napi_value, msg: napi_value, result: *napi_value) napi_status {
    return host("napi_create_error")(env, code, msg, result);
}

pub inline fn napi_create_type_error(env: napi_env, code: napi_value, msg: napi_value, result: *napi_value) napi_status {
    return host("napi_create_type_error")(env, code, msg, result);
}

pub inline fn napi_create_range_error(env: napi_env, code: napi_value, msg: napi_value, result: *napi_value) napi_status {
    return host("napi_create_range_error")(env, code, msg, result);
}

pub inline fn napi_is_error(env: napi_env, value: napi_value, result: *bool) napi_status {
    return host("napi_is_error")(env, value, result);
}

pub inline fn napi_is_exception_pending(env: napi_env, result: *bool) napi_status {
    return host("napi_is_exception_pending")(env, result);
}

pub inline fn napi_get_and_clear_last_exception(env: napi_env, result: *napi_value) napi_status {
    return host("napi_get_and_clear_last_exception")(env, result);
}

pub inline fn napi_fatal_exception(env: napi_env, err: napi_value) napi_status {
    return host("napi_fatal_exception")(env, err);
}

pub inline fn node_api_create_syntax_error(env: napi_env, code: napi_value, msg: napi_value, result: *napi_value) napi_status {
    return host("node_api_create_syntax_error")(env, code, msg, result);
}

pub inline fn node_api_throw_syntax_error(env: napi_env, code: ?[*:0]const u8, msg: [*:0]const u8) napi_status {
    return host("node_api_throw_syntax_error")(env, code, msg);
}

pub inline fn napi_fatal_error(location: ?[*]const u8, location_len: usize, message: ?[*]const u8, message_len: usize) noreturn {
    host("napi_fatal_error")(location, location_len, message, message_len);
}

pub inline fn napi_get_undefined(env: napi_env, result: *napi_value) napi_status {
    return host("napi_get_undefined")(env, result);
}

pub inline fn napi_get_null(env: napi_env, result: *napi_value) napi_status {
    return host("napi_get_null")(env, result);
}

pub inline fn napi_get_global(env: napi_env, result: *napi_value) napi_status {
    return host("napi_get_global")(env, result);
}

pub inline fn napi_get_boolean(env: napi_env, value: bool, result: *napi_value) napi_status {
    return host("napi_get_boolean")(env, value, result);
}

pub inline fn napi_typeof(env: napi_env, value: napi_value, result: *napi_valuetype) napi_status {
    return host("napi_typeof")(env, value, result);
}

pub inline fn napi_create_double(env: napi_env, value: f64, result: *napi_value) napi_status {
    return host("napi_create_double")(env, value, result);
}

pub inline fn napi_create_int32(env: napi_env, value: i32, result: *napi_value) napi_status {
    return host("napi_create_int32")(env, value, result);
}

pub inline fn napi_create_uint32(env: napi_env, value: u32, result: *napi_value) napi_status {
    return host("napi_create_uint32")(env, value, result);
}

pub inline fn napi_create_int64(env: napi_env, value: i64, result: *napi_value) napi_status {
    return host("napi_create_int64")(env, value, result);
}

pub inline fn napi_create_bigint_int64(env: napi_env, value: i64, result: *napi_value) napi_status {
    return host("napi_create_bigint_int64")(env, value, result);
}

pub inline fn napi_create_bigint_uint64(env: napi_env, value: u64, result: *napi_value) napi_status {
    return host("napi_create_bigint_uint64")(env, value, result);
}

pub inline fn napi_create_bigint_words(env: napi_env, sign_bit: c_int, word_count: usize, words: [*]const u64, result: *napi_value) napi_status {
    return host("napi_create_bigint_words")(env, sign_bit, word_count, words, result);
}

pub inline fn napi_create_string_utf8(env: napi_env, str: ?[*]const u8, length: usize, result: *napi_value) napi_status {
    return host("napi_create_string_utf8")(env, str, length, result);
}

pub inline fn napi_create_string_latin1(env: napi_env, str: ?[*]const u8, length: usize, result: *napi_value) napi_status {
    return host("napi_create_string_latin1")(env, str, length, result);
}

pub inline fn napi_create_string_utf16(env: napi_env, str: ?[*]const u16, length: usize, result: *napi_value) napi_status {
    return host("napi_create_string_utf16")(env, str, length, result);
}

pub inline fn node_api_create_external_string_latin1(env: napi_env, str: [*]u8, length: usize, finalize_callback: napi_finalize, finalize_hint: ?*anyopaque, result: *napi_value, copied: ?*bool) napi_status {
    return host("node_api_create_external_string_latin1")(env, str, length, finalize_callback, finalize_hint, result, copied);
}

pub inline fn node_api_create_external_string_utf16(env: napi_env, str: [*]u16, length: usize, finalize_callback: napi_finalize, finalize_hint: ?*anyopaque, result: *napi_value, copied: ?*bool) napi_status {
    return host("node_api_create_external_string_utf16")(env, str, length, finalize_callback, finalize_hint, result, copied);
}

pub inline fn napi_create_symbol(env: napi_env, description: napi_value, result: *napi_value) napi_status {
    return host("napi_create_symbol")(env, description, result);
}

pub inline fn napi_get_value_double(env: napi_env, value: napi_value, result: *f64) napi_status {
    return host("napi_get_value_double")(env, value, result);
}

pub inline fn napi_get_value_int32(env: napi_env, value: napi_value, result: *i32) napi_status {
    return host("napi_get_value_int32")(env, value, result);
}

pub inline fn napi_get_value_uint32(env: napi_env, value: napi_value, result: *u32) napi_status {
    return host("napi_get_value_uint32")(env, value, result);
}

pub inline fn napi_get_value_int64(env: napi_env, value: napi_value, result: *i64) napi_status {
    return host("napi_get_value_int64")(env, value, result);
}

pub inline fn napi_get_value_bool(env: napi_env, value: napi_value, result: *bool) napi_status {
    return host("napi_get_value_bool")(env, value, result);
}

pub inline fn napi_get_value_bigint_int64(env: napi_env, value: napi_value, result: *i64, lossless: *bool) napi_status {
    return host("napi_get_value_bigint_int64")(env, value, result, lossless);
}

pub inline fn napi_get_value_bigint_uint64(env: napi_env, value: napi_value, result: *u64, lossless: *bool) napi_status {
    return host("napi_get_value_bigint_uint64")(env, value, result, lossless);
}

pub inline fn napi_get_value_bigint_words(env: napi_env, value: napi_value, sign_bit: ?*c_int, word_count: *usize, words: ?[*]u64) napi_status {
    return host("napi_get_value_bigint_words")(env, value, sign_bit, word_count, words);
}

pub inline fn napi_get_value_string_latin1(env: napi_env, value: napi_value, buf: ?[*]u8, bufsize: usize, result: ?*usize) napi_status {
    return host("napi_get_value_string_latin1")(env, value, buf, bufsize, result);
}

pub inline fn napi_get_value_string_utf8(env: napi_env, value: napi_value, buf: ?[*]u8, bufsize: usize, result: ?*usize) napi_status {
    return host("napi_get_value_string_utf8")(env, value, buf, bufsize, result);
}

pub inline fn napi_get_value_string_utf16(env: napi_env, value: napi_value, buf: ?[*]u16, bufsize: usize, result: ?*usize) napi_status {
    return host("napi_get_value_string_utf16")(env, value, buf, bufsize, result);
}

pub inline fn napi_coerce_to_bool(env: napi_env, value: napi_value, result: *napi_value) napi_status {
    return host("napi_coerce_to_bool")(env, value, result);
}

pub inline fn napi_coerce_to_number(env: napi_env, value: napi_value, result: *napi_value) napi_status {
    return host("napi_coerce_to_number")(env, value, result);
}

pub inline fn napi_coerce_to_string(env: napi_env, value: napi_value, result: *napi_value) napi_status {
    return host("napi_coerce_to_string")(env, value, result);
}

pub inline fn napi_strict_equals(env: napi_env, lhs: napi_value, rhs: napi_value, result: *bool) napi_status {
    return host("napi_strict_equals")(env, lhs, rhs, result);
}

pub inline fn napi_instanceof(env: napi_env, object: napi_value, constructor: napi_value, result: *bool) napi_status {
    return host("napi_instanceof")(env, object, constructor, result);
}

pub inline fn napi_create_object(env: napi_env, result: *napi_value) napi_status {
    return host("napi_create_object")(env, result);
}

pub inline fn napi_get_property(env: napi_env, object: napi_value, key: napi_value, result: *napi_value) napi_status {
    return host("napi_get_property")(env, object, key, result);
}

pub inline fn napi_set_property(env: napi_env, object: napi_value, key: napi_value, value: napi_value) napi_status {
    return host("napi_set_property")(env, object, key, value);
}

pub inline fn napi_has_property(env: napi_env, object: napi_value, key: napi_value, result: *bool) napi_status {
    return host("napi_has_property")(env, object, key, result);
}

pub inline fn napi_get_named_property(env: napi_env, object: napi_value, utf8name: [*:0]const u8, result: *napi_value) napi_status {
    return host("napi_get_named_property")(env, object, utf8name, result);
}

pub inline fn napi_set_named_property(env: napi_env, object: napi_value, utf8name: [*:0]const u8, value: napi_value) napi_status {
    return host("napi_set_named_property")(env, object, utf8name, value);
}

pub inline fn napi_has_named_property(env: napi_env, object: napi_value, utf8name: [*:0]const u8, result: *bool) napi_status {
    return host("napi_has_named_property")(env, object, utf8name, result);
}

pub inline fn napi_get_property_names(env: napi_env, object: napi_value, result: *napi_value) napi_status {
    return host("napi_get_property_names")(env, object, result);
}

pub inline fn napi_define_properties(env: napi_env, object: napi_value, property_count: usize, properties: [*]const napi_property_descriptor) napi_status {
    return host("napi_define_properties")(env, object, property_count, properties);
}

pub inline fn napi_object_freeze(env: napi_env, object: napi_value) napi_status {
    return host("napi_object_freeze")(env, object);
}

pub inline fn napi_object_seal(env: napi_env, object: napi_value) napi_status {
    return host("napi_object_seal")(env, object);
}

pub inline fn napi_has_own_property(env: napi_env, object: napi_value, key: napi_value, result: *bool) napi_status {
    return host("napi_has_own_property")(env, object, key, result);
}

pub inline fn napi_delete_property(env: napi_env, object: napi_value, key: napi_value, result: ?*bool) napi_status {
    return host("napi_delete_property")(env, object, key, result);
}

pub inline fn napi_get_all_property_names(env: napi_env, object: napi_value, key_mode: napi_key_collection_mode, key_filter: napi_key_filter, key_conversion: napi_key_conversion, result: *napi_value) napi_status {
    return host("napi_get_all_property_names")(env, object, key_mode, key_filter, key_conversion, result);
}

pub inline fn napi_get_prototype(env: napi_env, object: napi_value, result: *napi_value) napi_status {
    return host("napi_get_prototype")(env, object, result);
}

pub inline fn napi_coerce_to_object(env: napi_env, value: napi_value, result: *napi_value) napi_status {
    return host("napi_coerce_to_object")(env, value, result);
}

pub inline fn node_api_create_property_key_latin1(env: napi_env, str: ?[*]const u8, length: usize, result: *napi_value) napi_status {
    return host("node_api_create_property_key_latin1")(env, str, length, result);
}

pub inline fn node_api_create_property_key_utf8(env: napi_env, str: ?[*]const u8, length: usize, result: *napi_value) napi_status {
    return host("node_api_create_property_key_utf8")(env, str, length, result);
}

pub inline fn node_api_create_property_key_utf16(env: napi_env, str: ?[*]const u16, length: usize, result: *napi_value) napi_status {
    return host("node_api_create_property_key_utf16")(env, str, length, result);
}

pub inline fn napi_create_array_with_length(env: napi_env, length: usize, result: *napi_value) napi_status {
    return host("napi_create_array_with_length")(env, length, result);
}

pub inline fn napi_is_array(env: napi_env, value: napi_value, result: *bool) napi_status {
    return host("napi_is_array")(env, value, result);
}

pub inline fn napi_get_array_length(env: napi_env, value: napi_value, result: *u32) napi_status {
    return host("napi_get_array_length")(env, value, result);
}

pub inline fn napi_get_element(env: napi_env, object: napi_value, index: u32, result: *napi_value) napi_status {
    return host("napi_get_element")(env, object, index, result);
}

pub inline fn napi_set_element(env: napi_env, object: napi_value, index: u32, value: napi_value) napi_status {
    return host("napi_set_element")(env, object, index, value);
}

pub inline fn napi_create_array(env: napi_env, result: *napi_value) napi_status {
    return host("napi_create_array")(env, result);
}

pub inline fn napi_has_element(env: napi_env, object: napi_value, index: u32, result: *bool) napi_status {
    return host("napi_has_element")(env, object, index, result);
}

pub inline fn napi_delete_element(env: napi_env, object: napi_value, index: u32, result: ?*bool) napi_status {
    return host("napi_delete_element")(env, object, index, result);
}

pub inline fn napi_create_arraybuffer(env: napi_env, byte_length: usize, data: ?*?*anyopaque, result: *napi_value) napi_status {
    return host("napi_create_arraybuffer")(env, byte_length, data, result);
}

pub inline fn napi_is_arraybuffer(env: napi_env, value: napi_value, result: *bool) napi_status {
    return host("napi_is_arraybuffer")(env, value, result);
}

pub inline fn napi_get_arraybuffer_info(env: napi_env, arraybuffer: napi_value, data: ?*?*anyopaque, byte_length: ?*usize) napi_status {
    return host("napi_get_arraybuffer_info")(env, arraybuffer, data, byte_length);
}

pub inline fn napi_create_typedarray(env: napi_env, @"type": napi_typedarray_type, length: usize, arraybuffer: napi_value, byte_offset: usize, result: *napi_value) napi_status {
    return host("napi_create_typedarray")(env, @"type", length, arraybuffer, byte_offset, result);
}

pub inline fn napi_is_typedarray(env: napi_env, value: napi_value, result: *bool) napi_status {
    return host("napi_is_typedarray")(env, value, result);
}

pub inline fn napi_get_typedarray_info(env: napi_env, typedarray: napi_value, @"type": ?*napi_typedarray_type, length: ?*usize, data: ?*?*anyopaque, arraybuffer: ?*napi_value, byte_offset: ?*usize) napi_status {
    return host("napi_get_typedarray_info")(env, typedarray, @"type", length, data, arraybuffer, byte_offset);
}

pub inline fn napi_create_buffer(env: napi_env, length: usize, data: ?*?*anyopaque, result: *napi_value) napi_status {
    return host("napi_create_buffer")(env, length, data, result);
}

pub inline fn napi_create_buffer_copy(env: napi_env, length: usize, data: ?*const anyopaque, result_data: ?*?*anyopaque, result: *napi_value) napi_status {
    return host("napi_create_buffer_copy")(env, length, data, result_data, result);
}

pub inline fn napi_is_buffer(env: napi_env, value: napi_value, result: *bool) napi_status {
    return host("napi_is_buffer")(env, value, result);
}

pub inline fn napi_get_buffer_info(env: napi_env, value: napi_value, data: ?*?*anyopaque, length: ?*usize) napi_status {
    return host("napi_get_buffer_info")(env, value, data, length);
}

pub inline fn napi_create_external_buffer(env: napi_env, length: usize, data: ?*anyopaque, finalize_cb: napi_finalize, finalize_hint: ?*anyopaque, result: *napi_value) napi_status {
    return host("napi_create_external_buffer")(env, length, data, finalize_cb, finalize_hint, result);
}

pub inline fn napi_create_external_arraybuffer(env: napi_env, external_data: ?*anyopaque, byte_length: usize, finalize_cb: napi_finalize, finalize_hint: ?*anyopaque, result: *napi_value) napi_status {
    return host("napi_create_external_arraybuffer")(env, external_data, byte_length, finalize_cb, finalize_hint, result);
}

pub inline fn napi_detach_arraybuffer(env: napi_env, arraybuffer: napi_value) napi_status {
    return host("napi_detach_arraybuffer")(env, arraybuffer);
}

pub inline fn napi_is_detached_arraybuffer(env: napi_env, value: napi_value, result: *bool) napi_status {
    return host("napi_is_detached_arraybuffer")(env, value, result);
}

pub inline fn napi_create_dataview(env: napi_env, length: usize, arraybuffer: napi_value, byte_offset: usize, result: *napi_value) napi_status {
    return host("napi_create_dataview")(env, length, arraybuffer, byte_offset, result);
}

pub inline fn napi_is_dataview(env: napi_env, value: napi_value, result: *bool) napi_status {
    return host("napi_is_dataview")(env, value, result);
}

pub inline fn napi_get_dataview_info(env: napi_env, dataview: napi_value, bytelength: ?*usize, data: ?*?*anyopaque, arraybuffer: ?*napi_value, byte_offset: ?*usize) napi_status {
    return host("napi_get_dataview_info")(env, dataview, bytelength, data, arraybuffer, byte_offset);
}

pub inline fn node_api_create_buffer_from_arraybuffer(env: napi_env, arraybuffer: napi_value, byte_offset: usize, byte_length: usize, result: *napi_value) napi_status {
    return host("node_api_create_buffer_from_arraybuffer")(env, arraybuffer, byte_offset, byte_length, result);
}

pub inline fn napi_create_date(env: napi_env, time: f64, result: *napi_value) napi_status {
    return host("napi_create_date")(env, time, result);
}

pub inline fn napi_is_date(env: napi_env, value: napi_value, is_date: *bool) napi_status {
    return host("napi_is_date")(env, value, is_date);
}

pub inline fn napi_get_date_value(env: napi_env, value: napi_value, result: *f64) napi_status {
    return host("napi_get_date_value")(env, value, result);
}

pub inline fn napi_create_function(env: napi_env, utf8name: ?[*]const u8, length: usize, cb: napi_callback, data: ?*anyopaque, result: *napi_value) napi_status {
    return host("napi_create_function")(env, utf8name, length, cb, data, result);
}

pub inline fn napi_call_function(env: napi_env, recv: napi_value, func: napi_value, argc: usize, argv: ?[*]const napi_value, result: ?*napi_value) napi_status {
    return host("napi_call_function")(env, recv, func, argc, argv, result);
}

pub inline fn napi_get_cb_info(env: napi_env, cbinfo: napi_callback_info, argc: ?*usize, argv: ?[*]napi_value, this_arg: ?*napi_value, data: ?*?*anyopaque) napi_status {
    return host("napi_get_cb_info")(env, cbinfo, argc, argv, this_arg, data);
}

pub inline fn napi_get_new_target(env: napi_env, cbinfo: napi_callback_info, result: *napi_value) napi_status {
    return host("napi_get_new_target")(env, cbinfo, result);
}

pub inline fn napi_new_instance(env: napi_env, constructor: napi_value, argc: usize, argv: ?[*]const napi_value, result: *napi_value) napi_status {
    return host("napi_new_instance")(env, constructor, argc, argv, result);
}

pub inline fn napi_define_class(env: napi_env, utf8name: [*]const u8, length: usize, constructor: napi_callback, data: ?*anyopaque, property_count: usize, properties: ?[*]const napi_property_descriptor, result: *napi_value) napi_status {
    return host("napi_define_class")(env, utf8name, length, constructor, data, property_count, properties, result);
}

pub inline fn napi_wrap(env: napi_env, js_object: napi_value, native_object: ?*anyopaque, finalize_cb: napi_finalize, finalize_hint: ?*anyopaque, result: ?*napi_ref) napi_status {
    return host("napi_wrap")(env, js_object, native_object, finalize_cb, finalize_hint, result);
}

pub inline fn napi_unwrap(env: napi_env, js_object: napi_value, result: *?*anyopaque) napi_status {
    return host("napi_unwrap")(env, js_object, result);
}

pub inline fn napi_remove_wrap(env: napi_env, js_object: napi_value, result: ?*?*anyopaque) napi_status {
    return host("napi_remove_wrap")(env, js_object, result);
}

pub inline fn napi_type_tag_object(env: napi_env, value: napi_value, type_tag: *const napi_type_tag) napi_status {
    return host("napi_type_tag_object")(env, value, type_tag);
}

pub inline fn napi_check_object_type_tag(env: napi_env, value: napi_value, type_tag: *const napi_type_tag, result: *bool) napi_status {
    return host("napi_check_object_type_tag")(env, value, type_tag, result);
}

pub inline fn napi_create_external(env: napi_env, data: ?*anyopaque, finalize_cb: napi_finalize, finalize_hint: ?*anyopaque, result: *napi_value) napi_status {
    return host("napi_create_external")(env, data, finalize_cb, finalize_hint, result);
}

pub inline fn napi_get_value_external(env: napi_env, value: napi_value, result: *?*anyopaque) napi_status {
    return host("napi_get_value_external")(env, value, result);
}

pub inline fn napi_add_finalizer(env: napi_env, js_object: napi_value, finalize_data: ?*anyopaque, finalize_cb: napi_finalize, finalize_hint: ?*anyopaque, result: ?*napi_ref) napi_status {
    return host("napi_add_finalizer")(env, js_object, finalize_data, finalize_cb, finalize_hint, result);
}

pub inline fn napi_create_reference(env: napi_env, value: napi_value, initial_refcount: u32, result: *napi_ref) napi_status {
    return host("napi_create_reference")(env, value, initial_refcount, result);
}

pub inline fn napi_delete_reference(env: napi_env, ref: napi_ref) napi_status {
    return host("napi_delete_reference")(env, ref);
}

pub inline fn napi_reference_ref(env: napi_env, ref: napi_ref, result: ?*u32) napi_status {
    return host("napi_reference_ref")(env, ref, result);
}

pub inline fn napi_reference_unref(env: napi_env, ref: napi_ref, result: ?*u32) napi_status {
    return host("napi_reference_unref")(env, ref, result);
}

pub inline fn napi_get_reference_value(env: napi_env, ref: napi_ref, result: *napi_value) napi_status {
    return host("napi_get_reference_value")(env, ref, result);
}

pub inline fn napi_open_handle_scope(env: napi_env, result: *napi_handle_scope) napi_status {
    return host("napi_open_handle_scope")(env, result);
}

pub inline fn napi_close_handle_scope(env: napi_env, scope: napi_handle_scope) napi_status {
    return host("napi_close_handle_scope")(env, scope);
}

pub inline fn napi_open_escapable_handle_scope(env: napi_env, result: *napi_escapable_handle_scope) napi_status {
    return host("napi_open_escapable_handle_scope")(env, result);
}

pub inline fn napi_close_escapable_handle_scope(env: napi_env, scope: napi_escapable_handle_scope) napi_status {
    return host("napi_close_escapable_handle_scope")(env, scope);
}

pub inline fn napi_escape_handle(env: napi_env, scope: napi_escapable_handle_scope, escapee: napi_value, result: *napi_value) napi_status {
    return host("napi_escape_handle")(env, scope, escapee, result);
}

pub inline fn napi_set_instance_data(env: napi_env, data: ?*anyopaque, finalize_cb: napi_finalize, finalize_hint: ?*anyopaque) napi_status {
    return host("napi_set_instance_data")(env, data, finalize_cb, finalize_hint);
}

pub inline fn napi_get_instance_data(env: napi_env, data: *?*anyopaque) napi_status {
    return host("napi_get_instance_data")(env, data);
}

pub inline fn napi_adjust_external_memory(env: napi_env, change_in_bytes: i64, adjusted_value: *i64) napi_status {
    return host("napi_adjust_external_memory")(env, change_in_bytes, adjusted_value);
}

pub inline fn napi_create_promise(env: napi_env, deferred: *napi_deferred, promise: *napi_value) napi_status {
    return host("napi_create_promise")(env, deferred, promise);
}

pub inline fn napi_resolve_deferred(env: napi_env, deferred: napi_deferred, resolution: napi_value) napi_status {
    return host("napi_resolve_deferred")(env, deferred, resolution);
}

pub inline fn napi_reject_deferred(env: napi_env, deferred: napi_deferred, rejection: napi_value) napi_status {
    return host("napi_reject_deferred")(env, deferred, rejection);
}

pub inline fn napi_is_promise(env: napi_env, value: napi_value, is_promise: *bool) napi_status {
    return host("napi_is_promise")(env, value, is_promise);
}

pub inline fn napi_create_async_work(env: napi_env, async_resource: napi_value, async_resource_name: napi_value, execute: napi_async_execute_callback, complete: napi_async_complete_callback, data: ?*anyopaque, result: *napi_async_work) napi_status {
    return host("napi_create_async_work")(env, async_resource, async_resource_name, execute, complete, data, result);
}

pub inline fn napi_delete_async_work(env: napi_env, work: napi_async_work) napi_status {
    return host("napi_delete_async_work")(env, work);
}

pub inline fn napi_queue_async_work(env: napi_env, work: napi_async_work) napi_status {
    return host("napi_queue_async_work")(env, work);
}

pub inline fn napi_cancel_async_work(env: napi_env, work: napi_async_work) napi_status {
    return host("napi_cancel_async_work")(env, work);
}

pub inline fn napi_create_threadsafe_function(env: napi_env, func: napi_value, async_resource: napi_value, async_resource_name: napi_value, max_queue_size: usize, initial_thread_count: usize, thread_finalize_data: ?*anyopaque, thread_finalize_cb: napi_finalize, context: ?*anyopaque, call_js_cb: napi_threadsafe_function_call_js, result: *napi_threadsafe_function) napi_status {
    return host("napi_create_threadsafe_function")(env, func, async_resource, async_resource_name, max_queue_size, initial_thread_count, thread_finalize_data, thread_finalize_cb, context, call_js_cb, result);
}

pub inline fn napi_call_threadsafe_function(func: napi_threadsafe_function, data: ?*anyopaque, is_blocking: napi_threadsafe_function_call_mode) napi_status {
    return host("napi_call_threadsafe_function")(func, data, is_blocking);
}

pub inline fn napi_acquire_threadsafe_function(func: napi_threadsafe_function) napi_status {
    return host("napi_acquire_threadsafe_function")(func);
}

pub inline fn napi_release_threadsafe_function(func: napi_threadsafe_function, mode: napi_threadsafe_function_release_mode) napi_status {
    return host("napi_release_threadsafe_function")(func, mode);
}

pub inline fn napi_ref_threadsafe_function(env: napi_env, func: napi_threadsafe_function) napi_status {
    return host("napi_ref_threadsafe_function")(env, func);
}

pub inline fn napi_unref_threadsafe_function(env: napi_env, func: napi_threadsafe_function) napi_status {
    return host("napi_unref_threadsafe_function")(env, func);
}

pub inline fn napi_get_threadsafe_function_context(func: napi_threadsafe_function, result: *?*anyopaque) napi_status {
    return host("napi_get_threadsafe_function_context")(func, result);
}

pub inline fn napi_add_env_cleanup_hook(env: napi_env, fun: ?*const fn (arg: ?*anyopaque) callconv(.c) void, arg: ?*anyopaque) napi_status {
    return host("napi_add_env_cleanup_hook")(env, fun, arg);
}

pub inline fn napi_remove_env_cleanup_hook(env: napi_env, fun: ?*const fn (arg: ?*anyopaque) callconv(.c) void, arg: ?*anyopaque) napi_status {
    return host("napi_remove_env_cleanup_hook")(env, fun, arg);
}

pub inline fn napi_get_version(env: napi_env, result: *u32) napi_status {
    return host("napi_get_version")(env, result);
}

pub inline fn napi_get_node_version(env: napi_env, version: *?*const napi_node_version) napi_status {
    return host("napi_get_node_version")(env, version);
}

pub inline fn napi_run_script(env: napi_env, script: napi_value, result: *napi_value) napi_status {
    return host("napi_run_script")(env, script, result);
}

pub inline fn node_api_get_module_file_name(env: napi_env, result: *?[*:0]const u8) napi_status {
    return host("node_api_get_module_file_name")(env, result);
}

pub inline fn node_api_symbol_for(env: napi_env, utf8description: ?[*]const u8, length: usize, result: *napi_value) napi_status {
    return host("node_api_symbol_for")(env, utf8description, length, result);
}
// END GENERATED WRAPPERS
