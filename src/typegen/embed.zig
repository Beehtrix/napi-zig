//! Root of the object file that carries an addon's type model.
//!
//! `addAddon` compiles this file **for the addon's target** with the
//! addon's root imported as `addon` and `napi` in typegen mode. Only this
//! one constant is emitted: the JSON model between two markers, which the
//! host tool (`main.zig`) reads straight out of the object file. Nothing is
//! linked or run, and no function body of the addon is even analyzed - only
//! the signatures of its pub declarations.

const typegen = @import("napi").typegen;
const addon = @import("addon");

const payload = typegen.marker_begin ++ typegen.encode(addon) ++ typegen.marker_end;

export const napi_zig_typegen: [payload.len]u8 = payload[0..payload.len].*;
