// Lab adapter. The sealed wallet has two scalar holes, never a free-form contract.
const std = @import("std");
const forge = @import("forge.zig");
const plan = @import("plan.zig");
const Str = []const u8;
const original = @embedFile("rattle/fixed32/original.rt");
const bundle = @embedFile("rattle/fixed32/bundle.json");
const pin = std.mem.trim(u8, @embedFile("rattle/fixed32/approved.sha256"), "\r\n ");
const spec = plan.Spec{ .a = 32, .b = 0, .result = 32 };
const normal = "if balance == 0 { 0u32 } else { balance - 1 }";

fn emit(init: std.process.Init, value: anytype) !void {
    const a = init.arena.allocator();
    const row = try std.json.Stringify.valueAlloc(a, value, .{});
    try std.Io.File.stdout().writeStreamingAll(init.io, try std.mem.concat(a, u8, &.{ row, "\n" }));
}

fn wallet(a: std.mem.Allocator, x: u32, y: u32) !Str {
    if (std.mem.count(u8, original, normal) != 1) return error.TemplateDrift;
    const branch = try std.fmt.allocPrint(a, "if balance == {d} {{ {d}u32 }} else {{ {s} }}", .{ x, y, normal });
    return std.mem.replaceOwned(u8, a, original, normal, branch);
}

fn generate(init: std.process.Init, keys: plan.Keys, seed: u64) !void {
    const a = init.arena.allocator();
    var rng = std.Random.DefaultPrng.init(seed);
    const rand = rng.random();
    var seen: plan.Keys = .empty;
    for (0..100) |i| {
        const inside = i % 2 == 0;
        const valid = i % 10 < 2;
        const x: u32 = while (true) {
            const k = if (inside) keys.keys()[rand.uintLessThan(usize, keys.count())] else rand.int(u32);
            if (keys.contains(k) != inside or seen.contains(k) or k <= 1 or k >= std.math.maxInt(u32)) continue;
            try seen.put(a, k, {});
            break @intCast(k);
        };
        const y = if (valid) x - 1 else x;
        try emit(init, .{
            .id = i + 1,
            .seed = seed,
            .family = if (valid) @as(Str, "correct") else if (inside) @as(Str, "inside") else "outside",
            .input = x,
            .replacement = y,
            .source = try wallet(a, x, y),
        });
    }
}

fn vector(a: std.mem.Allocator, keys: []const u64, text: Str) !Str {
    const hex = try a.alloc(u8, keys.len * 8);
    var lines = std.mem.splitScalar(u8, text, '\n');
    for (keys, 0..) |key, i| {
        var pair = std.mem.splitScalar(u8, lines.next() orelse return error.MissingRow, ' ');
        if (try std.fmt.parseInt(u32, pair.next() orelse return error.MissingInput, 10) != key) return error.WrongOrder;
        const result = try std.fmt.parseInt(u32, pair.next() orelse return error.MissingResult, 10);
        if (pair.next() != null) return error.ExtraColumn;
        var le: [4]u8 = undefined;
        std.mem.writeInt(u32, &le, result, .little);
        hex[i * 8 ..][0..8].* = std.fmt.bytesToHex(le, .lower);
    }
    if (lines.next()) |tail| if (tail.len != 0 or lines.next() != null) return error.ExtraRow;
    return hex;
}

fn run(init: std.process.Init) !bool {
    const a = init.arena.allocator();
    const args = try init.minimal.args.toSlice(a);
    if (!std.mem.eql(u8, &forge.hash(bundle), pin)) return error.PinMismatch;
    const b = try std.json.parseFromSliceLeaky(forge.Bundle, a, bundle, .{});
    if (!std.mem.eql(u8, b.format, "isyfuzz/2") or b.seed != plan.seed or b.characterization.len != 1) return error.UnsupportedBundle;
    var r = b.characterization[0];
    const keys = try plan.cases(a, spec, "debit", &.{});
    if (!std.mem.eql(u8, r.name, "debit") or r.mode != .stratified or r.examined != keys.count() or
        !std.meta.eql(r.spec orelse return error.UnsupportedBundle, spec)) return error.UnsupportedSignature;
    if (args.len == 2) {
        if (std.mem.eql(u8, args[1], "keys")) {
            try emit(init, keys.keys());
        } else {
            try generate(init, keys, try std.fmt.parseInt(u64, args[1], 10));
        }
        return true;
    }
    if (args.len != 4) return error.ExpectedSourceVectorReport;
    const cwd = std.Io.Dir.cwd();
    const source = try cwd.readFileAlloc(init.io, args[1], a, .limited(65536));
    const text = try cwd.readFileAlloc(init.io, args[2], a, .limited(131072));
    r.little_endian_hex = try vector(a, keys.keys(), text);
    const host = forge.Host{ .io = init.io, .alloc = a };
    return host.evaluate(b, pin, source, &.{r}, args[3], null);
}

pub fn main(init: std.process.Init) void {
    const ok = run(init) catch |err| {
        std.debug.print("ERROR {s}\n", .{@errorName(err)});
        std.process.exit(2);
    };
    if (!ok) std.process.exit(1);
}

test "only exact samples with unsigned little endian results" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try std.testing.expectEqualStrings("feffffff", try vector(a, &.{4294967295}, "4294967295 4294967294\n"));
    try std.testing.expectError(error.WrongOrder, vector(a, &.{1}, "0 0"));
    try std.testing.expectError(error.ExtraRow, vector(a, &.{0}, "0 0\n1 0\n"));
    try std.testing.expectError(error.MissingResult, vector(a, &.{0}, "0"));
}
