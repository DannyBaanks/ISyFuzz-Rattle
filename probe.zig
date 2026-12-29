// Compiled with the selected Git blob or the candidate, never with the answer key.
const std = @import("std");
const plan = @import("plan.zig");
const target = @import("target.zig");

fn bits(comptime T: type) u8 {
    return if (T == u8 or T == u16 or T == u32) @bitSizeOf(T) else 0;
}

fn signature(comptime f: std.builtin.Type.Fn) ?plan.Spec {
    if (f.is_generic or f.is_var_args or f.params.len < 1 or f.params.len > 2) return null;
    const a = bits(f.params[0].type.?);
    const b = if (f.params.len == 2) bits(f.params[1].type.?) else 0;
    const r = if (f.return_type.? == bool) 1 else bits(f.return_type.?);
    if (a == 0 or (f.params.len == 2 and b == 0) or r == 0) return null;
    return .{ .a = a, .b = b, .result = r };
}

fn measure(alloc: std.mem.Allocator, comptime name: []const u8, inputs: []const plan.Input) !plan.Record {
    const func = @field(target, name);
    const f = @typeInfo(@TypeOf(func)).@"fn";
    const s = (comptime signature(f)) orelse return .{ .name = name };
    const keys = try plan.cases(alloc, s, name, inputs);
    const hex = try alloc.alloc(u8, keys.count() * s.width() * 2);
    const digits = "0123456789abcdef";
    var pos: usize = 0;
    for (keys.keys()) |key| {
        const args = s.unpack(key);
        const result = if (s.b == 0) func(@intCast(args[0])) else func(@intCast(args[0]), @intCast(args[1]));
        const value: u32 = if (s.result == 1) @intFromBool(result) else result;
        for (0..s.width()) |i| {
            const byte: u8 = @truncate(value >> @intCast(8 * i));
            hex[pos] = digits[byte >> 4];
            hex[pos + 1] = digits[byte & 15];
            pos += 2;
        }
    }
    return .{ .name = name, .spec = s, .mode = if (s.domain() <= 65536) .exhaustive else .stratified, .examined = keys.count(), .remaining = s.domain() - keys.count(), .little_endian_hex = hex };
}

fn selected(comptime name: []const u8) bool {
    @setEvalBranchQuota(1_000_000);
    const scope = @embedFile("scope");
    if (scope.len == 0) return true;
    var names = std.mem.tokenizeScalar(u8, scope, 0);
    while (names.next()) |item| if (std.mem.eql(u8, item, name)) return true;
    return false;
}

pub fn main(init: std.process.Init) !void {
    const inputs = try std.json.parseFromSliceLeaky([]plan.Input, init.arena.allocator(), @embedFile("inputs.json"), .{});
    var buffer: [8192]u8 = undefined;
    var output = std.Io.File.stdout().writer(init.io, &buffer);
    inline for (@typeInfo(target).@"struct".decls) |decl| {
        if (comptime !selected(decl.name)) continue;
        if (@typeInfo(@TypeOf(@field(target, decl.name))) == .@"fn") {
            var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
            defer arena.deinit();
            const record = try measure(arena.allocator(), decl.name, inputs);
            try std.json.Stringify.value(record, .{}, &output.interface);
            try output.interface.writeByte('\n');
        }
    }
    try output.interface.flush();
}
