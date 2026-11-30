//! A thread-safe allocator for threaded WebAssembly.
//!
//! The standard library's wasm allocator is single-threaded only, and the
//! threaded wasm build links no libc, so napi-zig brings a small allocator
//! of its own: power-of-two size classes with intrusive free lists, backed
//! by `memory.grow`, behind one spin lock (critical sections are a handful
//! of instructions; threads here are coarse-grained workers).
//!
//! Small blocks (up to half a page) are carved out of 64 KiB pages; larger
//! ones take a power-of-two number of pages. Freed blocks go back to the
//! free list of their class and are reused; memory is never returned to the
//! engine, which WebAssembly cannot do anyway.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Alignment = std.mem.Alignment;

const page_size = 64 * 1024;
const min_shift = 4; // 16 bytes: room for the free-list link, and max scalar alignment
const page_shift = 16;
const small_classes = page_shift - min_shift; // 16 B .. 32 KiB
const large_classes = 16; // 1 page .. 2 GiB

var locked = std.atomic.Value(bool).init(false);
var small_free: [small_classes]usize = @splat(0);
var large_free: [large_classes]usize = @splat(0);
/// The unused tail of the page currently being carved for each small class.
var small_next: [small_classes]usize = @splat(0);
var small_end: [small_classes]usize = @splat(0);

pub const allocator: Allocator = .{
    .ptr = undefined,
    .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free },
};

fn lock() void {
    while (locked.cmpxchgWeak(false, true, .acquire, .monotonic) != null) std.atomic.spinLoopHint();
}

fn unlock() void {
    locked.store(false, .release);
}

/// The size of the slot that holds `len` bytes at `alignment`: a power of
/// two, so the slot is naturally aligned to anything up to its own size.
fn slotShift(len: usize, alignment: Alignment) ?u6 {
    const needed = @max(len, alignment.toByteUnits(), 1 << min_shift);
    const size = std.math.ceilPowerOfTwo(usize, needed) catch return null;
    return @intCast(std.math.log2(size));
}

fn growPages(count: usize) usize {
    const index = @wasmMemoryGrow(0, count);
    if (index == -1) return 0;
    return @as(usize, @intCast(index)) * page_size;
}

fn alloc(_: *anyopaque, len: usize, alignment: Alignment, _: usize) ?[*]u8 {
    const shift = slotShift(len, alignment) orelse return null;
    lock();
    defer unlock();

    if (shift < page_shift) {
        const class = shift - min_shift;
        if (small_free[class] != 0) {
            const address = small_free[class];
            small_free[class] = @as(*usize, @ptrFromInt(address)).*;
            return @ptrFromInt(address);
        }
        if (small_next[class] == small_end[class]) {
            const page = growPages(1);
            if (page == 0) return null;
            small_next[class] = page;
            small_end[class] = page + page_size;
        }
        const address = small_next[class];
        small_next[class] += @as(usize, 1) << @intCast(shift);
        return @ptrFromInt(address);
    }

    const class = shift - page_shift;
    if (class >= large_classes) return null;
    if (large_free[class] != 0) {
        const address = large_free[class];
        large_free[class] = @as(*usize, @ptrFromInt(address)).*;
        return @ptrFromInt(address);
    }
    const address = growPages(@as(usize, 1) << @intCast(class));
    return if (address == 0) null else @ptrFromInt(address);
}

/// A block can change length in place as long as it stays in its slot.
fn resize(_: *anyopaque, memory: []u8, alignment: Alignment, new_len: usize, _: usize) bool {
    const old = slotShift(memory.len, alignment) orelse return false;
    const new = slotShift(new_len, alignment) orelse return false;
    return old == new;
}

fn remap(context: *anyopaque, memory: []u8, alignment: Alignment, new_len: usize, ra: usize) ?[*]u8 {
    return if (resize(context, memory, alignment, new_len, ra)) memory.ptr else null;
}

fn free(_: *anyopaque, memory: []u8, alignment: Alignment, _: usize) void {
    const shift = slotShift(memory.len, alignment) orelse return;
    const address = @intFromPtr(memory.ptr);
    lock();
    defer unlock();
    const list = if (shift < page_shift) &small_free[shift - min_shift] else &large_free[shift - page_shift];
    @as(*usize, @ptrFromInt(address)).* = list.*;
    list.* = address;
}
