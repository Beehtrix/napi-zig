//! UTF-8 -> Latin-1 / UTF-16 transcoding for `Env.createString`.
//!
//! V8 builds a string from UTF-8 with a decoder that is fast for ASCII and
//! slow for everything else, while Latin-1 and UTF-16 input is copied as
//! is. So a large string that is mostly not ASCII is cheaper to transcode
//! here and hand over as UTF-16 (or Latin-1, when every character fits),
//! and a pure ASCII string is handed over as Latin-1 (no validation).
//! napi-rs 3 makes the same choices.

const std = @import("std");

const Block = @Vector(16, u8);

/// The length of the ASCII prefix of `str`.
pub fn asciiPrefix(str: []const u8) usize {
    var i: usize = 0;
    while (i + 16 <= str.len) : (i += 16) {
        const block: Block = str[i..][0..16].*;
        if (@reduce(.Or, block) >= 0x80) break;
    }
    while (i < str.len and str[i] < 0x80) i += 1;
    return i;
}

/// True if no byte of `str` can start a character above U+00FF (bytes
/// below 0xC4): if `str` is valid UTF-8, it fits in Latin-1.
pub fn fitsLatin1(str: []const u8) bool {
    var i: usize = 0;
    while (i + 16 <= str.len) : (i += 16) {
        const block: Block = str[i..][0..16].*;
        if (@reduce(.Max, block) >= 0xC4) return false;
    }
    for (str[i..]) |byte| if (byte >= 0xC4) return false;
    return true;
}

/// Copies the ASCII run at `str[i.*..]` into `out[o.*..]`, widening each
/// byte to `T`.
inline fn copyAscii(comptime T: type, str: []const u8, out: []T, i: *usize, o: *usize) void {
    while (i.* + 16 <= str.len) {
        const block: Block = str[i.*..][0..16].*;
        if (@reduce(.Or, block) >= 0x80) break;
        out[o.*..][0..16].* = @as(@Vector(16, T), block);
        i.* += 16;
        o.* += 16;
    }
    while (i.* < str.len and str[i.*] < 0x80) {
        out[o.*] = str[i.*];
        i.* += 1;
        o.* += 1;
    }
}

/// Transcodes `str`, which `fitsLatin1`, into `out` (at least `str.len`
/// bytes) and returns the number of bytes written, or null if `str` is not
/// valid UTF-8.
pub fn toLatin1(str: []const u8, out: []u8) ?usize {
    var i: usize = 0;
    var o: usize = 0;
    while (i < str.len) {
        copyAscii(u8, str, out, &i, &o);
        if (i == str.len) break;
        // Only 0xC2 and 0xC3 lead characters that fit (0xC0 and 0xC1 are overlong).
        if (str[i] < 0xC2 or i + 1 == str.len or str[i + 1] & 0xC0 != 0x80) return null;
        out[o] = (str[i] << 6) | (str[i + 1] & 0x3F);
        i += 2;
        o += 1;
    }
    return o;
}

/// Transcodes `str` into `out` (at least `str.len` units) and returns the
/// number of UTF-16 code units written, or null if `str` is not valid UTF-8.
pub fn toUtf16(str: []const u8, out: []u16) ?usize {
    var i: usize = 0;
    var o: usize = 0;
    while (i < str.len) {
        copyAscii(u16, str, out, &i, &o);
        if (i == str.len) break;
        const len = std.unicode.utf8ByteSequenceLength(str[i]) catch return null;
        if (i + len > str.len) return null;
        const cp = switch (len) {
            2 => std.unicode.utf8Decode2(str[i..][0..2].*),
            3 => std.unicode.utf8Decode3(str[i..][0..3].*),
            4 => std.unicode.utf8Decode4(str[i..][0..4].*),
            else => unreachable,
        } catch return null;
        i += len;
        if (cp < 0x10000) {
            out[o] = @intCast(cp);
            o += 1;
        } else {
            const v = cp - 0x10000;
            out[o] = @intCast(0xD800 + (v >> 10));
            out[o + 1] = @intCast(0xDC00 + (v & 0x3FF));
            o += 2;
        }
    }
    return o;
}

test asciiPrefix {
    try std.testing.expectEqual(0, asciiPrefix(""));
    try std.testing.expectEqual(5, asciiPrefix("hello"));
    try std.testing.expectEqual(20, asciiPrefix("abcdefghijklmnopqrst\xc3\xa9"));
    try std.testing.expectEqual(2, asciiPrefix("ab\xe6\x97\xa5abcdefghijklmnopqrstuvwxyz"));
}

test fitsLatin1 {
    try std.testing.expect(fitsLatin1("caf\xc3\xa9 cr\xc3\xa8me br\xc3\xbbl\xc3\xa9e, \xc2\xa9"));
    try std.testing.expect(!fitsLatin1("\xc4\x80"));
    try std.testing.expect(!fitsLatin1("abcdefghijklmnopqrstuvwxyz \xe6\x97\xa5"));
}

test toLatin1 {
    var out: [64]u8 = undefined;
    const text = "caf\xc3\xa9 - abcdefghijklmnopqrstuvwxyz - \xc2\xa9\xc3\xbf";
    const n = toLatin1(text, &out).?;
    try std.testing.expectEqualSlices(u8, "caf\xe9 - abcdefghijklmnopqrstuvwxyz - \xa9\xff", out[0..n]);
    try std.testing.expectEqual(null, toLatin1("\xc3", &out)); // truncated
    try std.testing.expectEqual(null, toLatin1("\xc3x", &out)); // not a continuation
    try std.testing.expectEqual(null, toLatin1("\xc1\x81", &out)); // overlong
    try std.testing.expectEqual(null, toLatin1("\xa9", &out)); // stray continuation
}

test toUtf16 {
    const text = "abc \xe6\x97\xa5\xe6\x9c\xac abcdefghijklmnopqrstuvwxyz \xf0\x9f\x9a\x80 \xc3\xa9";
    var out: [text.len]u16 = undefined;
    const n = toUtf16(text, &out).?;
    const expected = std.unicode.utf8ToUtf16LeStringLiteral(text);
    try std.testing.expectEqualSlices(u16, expected, out[0..n]);
    try std.testing.expectEqual(null, toUtf16("\xe6\x97", &out)); // truncated
    try std.testing.expectEqual(null, toUtf16("\xed\xa0\x80", &out)); // surrogate
    try std.testing.expectEqual(null, toUtf16("\xff", &out));
}
