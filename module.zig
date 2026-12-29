// Git trees are read by the custodian. No checkout, build script or Cargo hook runs.
const std = @import("std");
const plan = @import("plan.zig");
const Str = []const u8;
pub const Lang = enum { zig, rust };
pub const sandbox = @embedFile("sandbox.sh");
pub const Tree = struct {
    repo: Str,
    commit: Str,
    oid: Str,
    lang: Lang,

    pub fn resolve(h: anytype, repo: Str, rev: Str, path: Str, lang: Lang) !Tree {
        if (!safePath(path)) return error.InvalidModulePath;
        const spec = try std.mem.concat(h.alloc, u8, &.{ rev, "^{commit}" });
        const commit = std.mem.trimEnd(u8, try h.run(&.{ "git", "--no-replace-objects", "-C", repo, "rev-parse", "--verify", "--end-of-options", spec }), "\r\n");
        const object = try std.mem.concat(h.alloc, u8, &.{ commit, ":", path });
        const oid = std.mem.trimEnd(u8, try h.run(&.{ "git", "--no-replace-objects", "-C", repo, "rev-parse", "--verify", "--end-of-options", object }), "\r\n");
        return .{ .repo = repo, .commit = commit, .oid = oid, .lang = lang };
    }

    pub fn inventory(t: Tree, h: anytype) !Str {
        if (!std.mem.eql(u8, try h.run(&.{ "git", "--no-replace-objects", "-C", t.repo, "cat-file", "-t", t.oid }), "tree\n")) return error.NotTree;
        return h.run(&.{ "git", "--no-replace-objects", "-C", t.repo, "ls-tree", "-rz", t.oid });
    }
    pub fn stage(t: Tree, h: anytype, dir: Str) !void {
        const inventory_bytes = try t.inventory(h);
        var rows = std.mem.tokenizeScalar(u8, inventory_bytes, 0);
        var files: usize = 0;
        var total: usize = 0;
        var root = false;
        while (rows.next()) |row| {
            const tab = std.mem.indexOfScalar(u8, row, '\t') orelse return error.InvalidTree;
            if (!std.mem.startsWith(u8, row, "100644 blob ") and !std.mem.startsWith(u8, row, "100755 blob ")) return error.UnsupportedTreeEntry;
            const path = row[tab + 1 ..];
            if (!safePath(path)) return error.InvalidModulePath;
            if (!std.mem.endsWith(u8, path, if (t.lang == .zig) ".zig" else ".rs")) continue;
            if (std.mem.eql(u8, path, if (t.lang == .zig) "root.zig" else "lib.rs")) root = true;
            files += 1;
            if (files > 128) return error.TooManyFiles;
            const blob = try h.run(&.{ "git", "--no-replace-objects", "-C", t.repo, "cat-file", "blob", row[12..tab] });
            total += blob.len;
            if (total > 8 * 1024 * 1024) return error.ModuleTooLarge;
            const dest = try std.mem.concat(h.alloc, u8, &.{ dir, "/src/", path });
            try std.Io.Dir.cwd().createDirPath(h.io, std.fs.path.dirname(dest).?);
            try h.create(dest, blob);
        }
        if (!root) return error.MissingModuleRoot;
    }
};

fn safePath(path: Str) bool {
    var parts = std.mem.splitScalar(u8, path, '/');
    while (parts.next()) |part| {
        if (part.len == 0 or std.mem.eql(u8, part, ".") or std.mem.eql(u8, part, "..") or std.mem.eql(u8, part, ".git")) return false;
        for (part) |c| if (!std.ascii.isAlphanumeric(c) and c != '_' and c != '.' and c != '-') return false;
    }
    return true;
}

pub fn execute(h: anytype, dir: Str, lang: Lang) !Str {
    return h.run(&.{ "/bin/bash", "-c", sandbox, "isyfuzz", dir, @tagName(lang) });
}

// Bridge a frozen Zig signature to the real Rust compiler. Only inputs travel in.
pub fn rust(h: anytype, dir: Str, records: []const plan.Record, inputs: []const plan.Input) ![]const plan.Record {
    var code = std.Io.Writer.Allocating.init(h.alloc);
    const out = &code.writer;
    try out.writeAll(
        \\#[path="src/lib.rs"] mod target;
        \\use std::io::Write;
        \\fn main() {
        \\let mut output = std::io::BufWriter::new(std::io::stdout().lock());
        \\let mut cases = include_bytes!("vectors").chunks_exact(8);
        \\
    );
    var data: std.ArrayList(u8) = .empty;
    for (records) |r| {
        const s = r.spec orelse continue;
        if (r.name.len == 0 or std.ascii.isDigit(r.name[0])) return error.InvalidRustName;
        for (r.name) |c| if (!std.ascii.isAlphanumeric(c) and c != '_') return error.InvalidRustName;
        var keys = try plan.cases(std.heap.page_allocator, s, r.name, inputs);
        defer keys.deinit(std.heap.page_allocator);
        if (keys.count() != r.examined or data.items.len + keys.count() * 8 > 24 * 1024 * 1024) return error.BadCoverage;
        for (keys.keys()) |key| {
            var bytes: [8]u8 = undefined;
            std.mem.writeInt(u64, &bytes, key, .little);
            try data.appendSlice(h.alloc, &bytes);
        }
        try out.print("for _ in 0..{d} {{ let k=u64::from_le_bytes(cases.next().unwrap().try_into().unwrap());\n", .{r.examined});
        const result = if (s.result == 1) "bool" else try std.fmt.allocPrint(h.alloc, "u{d}", .{s.result});
        try out.print("let v: {s} = target::r#{s}((k >> {d}) as u{d}", .{ result, r.name, s.b, s.a });
        if (s.b != 0) try out.print(", k as u{d}", .{s.b});
        try out.writeAll("); output.write_all(&");
        try out.writeAll(if (s.result == 1) "[v as u8]" else "v.to_le_bytes()");
        try out.writeAll(").unwrap(); }\n");
    }
    try out.writeAll("output.flush().unwrap(); }\n");
    try h.create(try std.mem.concat(h.alloc, u8, &.{ dir, "/vectors" }), data.items);
    try h.create(try std.mem.concat(h.alloc, u8, &.{ dir, "/probe.rs" }), code.written());
    const raw = try execute(h, dir, .rust);
    const result = try h.alloc.dupe(plan.Record, records);
    var cursor: usize = 0;
    for (result) |*r| {
        const s = r.spec orelse continue;
        const end = cursor + r.examined * s.width();
        if (end > raw.len) return error.TruncatedOutput;
        r.little_endian_hex = try std.fmt.allocPrint(h.alloc, "{x}", .{raw[cursor..end]});
        cursor = end;
    }
    if (cursor != raw.len) return error.ExtraOutput;
    return result;
}
