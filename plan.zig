const std = @import("std");

pub const seed = 0x49535946;
pub const Input = struct { name: []const u8, args: []const u32 };
pub const Spec = struct {
    a: u8,
    b: u8, // zero for unary
    result: u8, // one denotes bool

    pub fn domain(s: Spec) u128 {
        return @as(u128, 1) << @intCast(s.a + s.b);
    }

    pub fn width(s: Spec) usize {
        return @max(1, s.result / 8);
    }

    pub fn unpack(s: Spec, key: u64) [2]u32 {
        return .{ @intCast(key >> @intCast(s.b)), @intCast(key & mask(s.b)) };
    }

    pub fn pack(s: Spec, args: []const u32) !u64 {
        if (args.len != @as(usize, if (s.b == 0) 1 else 2)) return error.WrongArity;
        const b = if (s.b == 0) 0 else args[1];
        if (args[0] > mask(s.a) or b > mask(s.b)) return error.OutOfRange;
        return (@as(u64, args[0]) << @intCast(s.b)) | b;
    }
};

fn mask(bits: u8) u64 {
    return (@as(u64, 1) << @intCast(bits)) - 1;
}

pub const Record = struct {
    name: []const u8,
    spec: ?Spec = null,
    mode: enum { skipped, exhaustive, stratified } = .skipped,
    examined: usize = 0,
    remaining: u128 = 0,
    little_endian_hex: []const u8 = "",
};

// Index in this ordered set is also the offset in the result vector, in elements.
pub const Keys = std.AutoArrayHashMapUnmanaged(u64, void);

pub fn cases(alloc: std.mem.Allocator, s: Spec, name: []const u8, inputs: []const Input) !Keys {
    var keys: Keys = .empty;
    errdefer keys.deinit(alloc);
    if (s.domain() <= 65536) {
        try keys.ensureTotalCapacity(alloc, @intCast(s.domain()));
        for (0..@intCast(s.domain())) |i| keys.putAssumeCapacity(i, {});
    } else {
        // Cartesian boundaries, then one draw per equal interval of the packed domain.
        const x = mask(s.a);
        const y = mask(s.b);
        for ([_]u64{ 0, 1, x - 1, x }) |a| {
            for ([_]u64{ 0, 1, y -| 1, y }) |b| {
                if (b <= y) try keys.put(alloc, (a << @intCast(s.b)) | b, {});
            }
        }
        var rng = std.Random.DefaultPrng.init(seed);
        const shift: u6 = @intCast(s.a + s.b - 12);
        for (0..4096) |i| {
            const low = rng.random().int(u64) & mask(shift);
            try keys.put(alloc, (@as(u64, i) << shift) | low, {});
        }
    }
    for (inputs) |input| {
        if (std.mem.eql(u8, input.name, name)) try keys.put(alloc, try s.pack(input.args), {});
    }
    return keys;
}

test "exhaustive byte pair has every input once, including a repeated rule" {
    const s = Spec{ .a = 8, .b = 8, .result = 16 };
    var keys = try cases(std.testing.allocator, s, "f", &.{.{ .name = "f", .args = &.{ 1, 2 } }});
    defer keys.deinit(std.testing.allocator);
    try std.testing.expectEqual(65536, keys.count());
    for (keys.keys(), 0..) |key, i| try std.testing.expectEqual(i, key);
    try std.testing.expectError(error.OutOfRange, s.pack(&.{ 256, 0 }));
}

test "64-bit domain counts in u128 and covers every stratum and corner" {
    const s = Spec{ .a = 32, .b = 32, .result = 1 };
    var keys = try cases(std.testing.allocator, s, "f", &.{});
    defer keys.deinit(std.testing.allocator);
    try std.testing.expectEqual(1 << 64, s.domain());
    try std.testing.expect(keys.contains(std.math.maxInt(u64)));
    var seen = [_]bool{false} ** 4096;
    for (keys.keys()) |key| seen[key >> 52] = true;
    try std.testing.expect(std.mem.allEqual(bool, &seen, true));
}
