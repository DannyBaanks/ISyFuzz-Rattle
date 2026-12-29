const std = @import("std");
const module = @import("module.zig");
const builtin = @import("builtin");
const plan = @import("plan.zig");
const Str = []const u8;
const Record = plan.Record;
const Rule = struct { name: Str, args: []const u32, expected: u32 };
const version = "0.16.0";
const target = @tagName(builtin.cpu.arch) ++ "-" ++ @tagName(builtin.os.tag);
const adapter = @embedFile("probe.zig");
const generator = @embedFile("plan.zig");
const limit = 32 * 1024 * 1024;
pub const Bundle = struct {
    format: Str,
    zig: Str,
    platform: Str,
    adapter_sha256: Str,
    commit: Str,
    path: Str,
    source_sha256: Str,
    tree_oid: ?Str = null,
    rustc: ?Str = null,
    policy_sha256: ?Str = null,
    seed: u64,
    acceptance: []const Rule,
    characterization: []const Record,
};

fn eq(a: Str, b: Str) bool {
    return std.mem.eql(u8, a, b);
}

pub fn hash(bytes: Str) [64]u8 {
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(bytes, &digest, .{});
    return std.fmt.bytesToHex(digest, .lower);
}

fn lookup(records: []const Record, name: Str) ?Record {
    for (records) |r| if (eq(r.name, name)) return r;
    return null;
}

pub const Host = struct {
    io: std.Io,
    alloc: std.mem.Allocator,

    tree: ?module.Tree = null,

    pub fn run(h: Host, argv: []const Str) !Str {
        const result = try std.process.run(h.alloc, h.io, .{
            .argv = argv,
            .stdout_limit = .limited(limit),
            .stderr_limit = .limited(256 * 1024),
            .timeout = (std.Io.Timeout{ .duration = .{ .raw = .fromSeconds(60), .clock = .awake } }).toDeadline(h.io),
        });
        if (result.term != .exited or result.term.exited != 0) {
            std.debug.print("{s}: {any}\n{s}\n", .{ argv[0], result.term, result.stderr });
            return error.ChildFailed;
        }
        return result.stdout;
    }

    fn read(h: Host, path: Str) !Str {
        return std.Io.Dir.cwd().readFileAlloc(h.io, path, h.alloc, .limited(limit));
    }

    pub fn create(h: Host, path: Str, bytes: Str) !void {
        if (bytes.len >= limit) return error.TooLarge;
        try std.Io.Dir.cwd().writeFile(h.io, .{ .sub_path = path, .data = bytes, .flags = .{ .exclusive = true } });
    }

    fn inputsFor(h: Host, rules: []const Rule) ![]const plan.Input {
        const items = try h.alloc.alloc(plan.Input, rules.len);
        for (rules, items) |r, *item| item.* = .{ .name = r.name, .args = r.args };
        return items;
    }

    fn observe(h: Host, source: Str, inputs: []const plan.Input, frozen: ?[]const Record) ![]const Record {
        const compiler = std.mem.trimEnd(u8, try h.run(&.{ "zig", "version" }), "\r\n");
        if (!eq(compiler, version) or !eq(builtin.zig_version_string, version)) return error.WrongCompiler;
        var nonce: [16]u8 = undefined;
        h.io.random(&nonce);
        const dir = try std.fmt.allocPrint(h.alloc, ".zig-cache/isyfuzz-{x}", .{&nonce});
        const cwd = std.Io.Dir.cwd();
        try cwd.createDirPath(h.io, ".zig-cache");
        try cwd.createDir(h.io, dir, .default_dir);
        const root = try std.mem.concat(h.alloc, u8, &.{ dir, "/probe.zig" });
        if (h.tree) |t| {
            try t.stage(h, dir);
            if (t.lang == .rust) return module.rust(h, dir, frozen orelse return error.ZigReferenceRequired, inputs);
            try h.create(root, try std.mem.replaceOwned(u8, h.alloc, adapter, "target.zig", "src/root.zig"));
        } else {
            try h.create(root, adapter);
            try h.create(try std.mem.concat(h.alloc, u8, &.{ dir, "/target.zig" }), source);
        }
        try h.create(try std.mem.concat(h.alloc, u8, &.{ dir, "/plan.zig" }), generator);
        try h.create(try std.mem.concat(h.alloc, u8, &.{ dir, "/inputs.json" }), try std.json.Stringify.valueAlloc(h.alloc, inputs, .{}));
        // Only previously covered functions are eligible to run in a candidate.
        var scope: std.ArrayList(u8) = .empty;
        if (frozen) |records| {
            for (records) |r| {
                if (r.spec == null) continue;
                try scope.appendSlice(h.alloc, r.name);
                try scope.append(h.alloc, 0);
            }
            if (scope.items.len == 0) return error.EmptyInventory;
        }
        try h.create(try std.mem.concat(h.alloc, u8, &.{ dir, "/scope" }), scope.items);
        const data = if (h.tree != null) isolated: {
            const first = try module.execute(h, dir, .zig);
            if (frozen == null and !eq(first, try module.execute(h, dir, .zig))) return error.UnstableReference;
            break :isolated first;
        } else legacy: {
            const exe = try std.mem.concat(h.alloc, u8, &.{ dir, "/probe" });
            const emit = try std.mem.concat(h.alloc, u8, &.{ "-femit-bin=", exe });
            _ = try h.run(&.{ "zig", "build-exe", "-O", "ReleaseSafe", "-fno-llvm", "-fstrip", root, emit });
            const first = try h.run(&.{exe});
            if (frozen == null and !eq(first, try h.run(&.{exe}))) return error.UnstableReference;
            break :legacy first;
        };
        var records: std.ArrayList(Record) = .empty;
        var lines = std.mem.tokenizeScalar(u8, data, '\n');
        var tested: usize = 0;
        while (lines.next()) |row| {
            const r = try std.json.parseFromSliceLeaky(Record, h.alloc, row, .{});
            if (std.mem.indexOfScalar(u8, r.name, 0) != null) return error.InvalidName;
            if (lookup(records.items, r.name) != null) return error.DuplicateName;
            if (r.spec) |s| {
                if (!validBits(s.a) or (s.b != 0 and !validBits(s.b)) or
                    (s.result != 1 and !validBits(s.result))) return error.InvalidSignature;
                const mode: @TypeOf(r.mode) = if (s.domain() <= 65536) .exhaustive else .stratified;
                if (r.mode != mode or
                    r.examined > s.domain() or r.remaining != s.domain() - r.examined or
                    r.examined != r.little_endian_hex.len / (s.width() * 2) or
                    r.little_endian_hex.len % (s.width() * 2) != 0) return error.BadCoverage;
                for (r.little_endian_hex) |c| if (!std.ascii.isHex(c)) return error.BadOutput;
                tested += 1;
            }
            try records.append(h.alloc, r);
        }
        if (tested == 0 and frozen == null) return error.EmptyInventory;
        return records.items;
    }

    fn validBits(b: u8) bool {
        return b == 8 or b == 16 or b == 32;
    }

    fn forge(h: Host, repo: Str, rev: Str, path: Str, dest: Str, rules: []const Rule) !void {
        const commit = if (h.tree) |t| t.commit else legacy: {
            const revspec = try std.mem.concat(h.alloc, u8, &.{ rev, "^{commit}" });
            break :legacy std.mem.trimEnd(u8, try h.run(&.{ "git", "--no-replace-objects", "-C", repo, "rev-parse", "--verify", "--end-of-options", revspec }), "\r\n");
        };
        const object = try std.mem.concat(h.alloc, u8, &.{ commit, ":", path });
        const source = if (h.tree) |t| try t.inventory(h) else try h.run(&.{ "git", "--no-replace-objects", "-C", repo, "cat-file", "blob", object });
        if (rules.len > 1024) return error.TooManyRules;
        for (rules, 0..) |r, i| {
            for (rules[0..i]) |prior| {
                if (eq(prior.name, r.name) and std.mem.eql(u32, prior.args, r.args)) return error.DuplicateRule;
            }
        }
        const inputs = try h.inputsFor(rules);
        const records = try h.observe(source, inputs, null);
        for (rules) |rule| {
            const r = lookup(records, rule.name) orelse return error.UnknownRuleTarget;
            if (r.spec == null) return error.UnsupportedRuleTarget;
        }
        var count: usize = 0;
        for (records) |r| {
            const s = r.spec orelse continue;
            var keys = try plan.cases(std.heap.page_allocator, s, r.name, inputs);
            defer keys.deinit(std.heap.page_allocator);
            if (keys.count() != r.examined) return error.BadCoverage;
            count += keys.count();
            for (rules) |rule| {
                if (!eq(rule.name, r.name)) continue;
                const index = keys.getIndex(try s.pack(rule.args)) orelse return error.MissingRule;
                const got = try decode(at(r, index));
                if (rule.expected > (@as(u64, 1) << @intCast(s.result)) - 1) return error.ExpectedOutOfRange;
                if (got != rule.expected) {
                    std.debug.print("{s} {any}: expected {d}, reference returned {d}\n", .{ r.name, rule.args, rule.expected, got });
                    if (h.tree == null) return error.ReferenceViolatesRule;
                    std.debug.print("EXTERNAL_OVERRIDE index={d}\n", .{index});
                }
            }
        }
        const bundle = Bundle{
            .format = if (h.tree != null) "isyfuzz/2" else "isyfuzz/1",
            .tree_oid = if (h.tree) |t| t.oid else null,
            .rustc = if (h.tree != null) try h.run(&.{ "rustc", "-vV" }) else null,
            .policy_sha256 = if (h.tree != null) &hash(module.sandbox ++ @embedFile("module.zig")) else null,
            .zig = version,
            .platform = target,
            .adapter_sha256 = &hash(adapter ++ generator),
            .commit = commit,
            .path = path,
            .source_sha256 = &hash(source),
            .seed = plan.seed,
            .acceptance = rules,
            .characterization = records,
        };
        // Keep the original wire format byte-identical, including null skipped signatures.
        const bytes = if (h.tree != null) try std.json.Stringify.valueAlloc(h.alloc, bundle, .{}) else try std.json.Stringify.valueAlloc(h.alloc, .{
            .format = bundle.format,
            .zig = bundle.zig,
            .platform = bundle.platform,
            .adapter_sha256 = bundle.adapter_sha256,
            .commit = bundle.commit,
            .path = bundle.path,
            .source_sha256 = bundle.source_sha256,
            .seed = bundle.seed,
            .acceptance = bundle.acceptance,
            .characterization = bundle.characterization,
        }, .{});
        try h.create(dest, bytes);
        try std.Io.File.stdout().writeStreamingAll(h.io, try std.fmt.allocPrint(h.alloc, "{s}\n", .{hash(bytes)}));
        std.debug.print("FROZEN commit={s} cases={d} rules={d}\n", .{ commit, count, rules.len });
    }

    fn check(h: Host, bytes: Str, pin: Str, candidate: Str, report: Str) !bool {
        if (!eq(&hash(bytes), pin)) return error.PinMismatch;
        const bundle = try std.json.parseFromSliceLeaky(Bundle, h.alloc, bytes, .{});
        if (!eq(bundle.format, if (h.tree == null) "isyfuzz/1" else "isyfuzz/2") or !eq(bundle.zig, version) or !eq(bundle.platform, target) or
            !eq(bundle.adapter_sha256, &hash(adapter ++ generator)) or bundle.seed != plan.seed) return error.IncompatibleBundle;
        const source = if (h.tree) |t| isolated: {
            if (!eq(bundle.policy_sha256 orelse "", &hash(module.sandbox ++ @embedFile("module.zig")))) return error.WrongPolicy;
            if (t.lang == .rust and !eq(bundle.rustc orelse "", try h.run(&.{ "rustc", "-vV" }))) return error.WrongCompiler;
            break :isolated try t.inventory(h);
        } else try h.read(candidate);
        const inputs = try h.inputsFor(bundle.acceptance);
        const actual = try h.observe(source, inputs, bundle.characterization);
        return h.evaluate(bundle, pin, source, actual, report, null);
    }

    fn reported(hex: Str, signed: bool) !i64 {
        const value = try decode(hex);
        if (!signed) return value;
        if (hex.len != 4) return error.InvalidSignedWidth;
        return @as(i16, @bitCast(@as(u16, @intCast(value))));
    }

    // The Rattle lab freezes the contract declaration as well as the output vector.
    pub fn evaluate(h: Host, bundle: Bundle, pin: Str, source: Str, actual: []const Record, report: Str, contract_ok: ?bool) !bool {
        const inputs = try h.inputsFor(bundle.acceptance);
        const file = try std.Io.Dir.cwd().createFile(h.io, report, .{ .exclusive = true });
        defer file.close(h.io);
        var buf: [8192]u8 = undefined;
        var writer = file.writer(h.io, &buf);
        const out = &writer.interface;
        try line(out, .{ .bundle_sha256 = pin, .candidate_sha256 = &hash(source), .commit = bundle.commit });
        if (h.tree) |t| try line(out, .{ .language = t.lang, .candidate_commit = t.commit, .candidate_tree = t.oid, .reference_tree = bundle.tree_oid, .policy_sha256 = bundle.policy_sha256 });
        if (contract_ok) |ok| try line(out, .{ .language = "rattle", .contract_unchanged = ok });
        var examined: usize = 0;
        var differences: usize = 0;
        var incompatible: usize = 0;
        for (bundle.characterization) |r| {
            const s = r.spec orelse {
                try line(out, .{ .name = r.name, .mode = "skipped" });
                continue;
            };
            const found = lookup(actual, r.name);
            if (found == null or !std.meta.eql(found.?.spec, r.spec)) {
                try line(out, .{ .name = r.name, .failure = "missing_or_changed_signature" });
                incompatible += 1;
                continue;
            }
            const got = found.?;
            var keys = try plan.cases(std.heap.page_allocator, s, r.name, inputs);
            defer keys.deinit(std.heap.page_allocator);
            if (keys.count() != r.examined or got.examined != r.examined or
                r.little_endian_hex.len != got.little_endian_hex.len) return error.BadCoverage;
            var expectations = std.AutoHashMap(u64, u32).init(h.alloc);
            if (eq(bundle.format, "isyfuzz/2")) {
                for (bundle.acceptance) |rule| {
                    if (!eq(rule.name, r.name)) continue;
                    const key = try s.pack(rule.args);
                    const index = keys.getIndex(key) orelse return error.MissingRule;
                    try expectations.putNoClobber(key, rule.expected);
                    const original = try decode(at(r, index));
                    try line(out, .{ .authority = "external", .name = r.name, .args = rule.args, .required = rule.expected, .reference = original, .actual = try reported(at(got, index), contract_ok != null), .overrides = original != rule.expected });
                }
            }
            const start = differences;
            for (keys.keys(), 0..) |key, i| {
                var encoded: [8]u8 = undefined;
                const replacement = expectations.get(key);
                const a = if (replacement) |required| external: {
                    var value: [4]u8 = undefined;
                    std.mem.writeInt(u32, &value, required, .little);
                    encoded = std.fmt.bytesToHex(value, .lower);
                    break :external encoded[0 .. s.width() * 2];
                } else at(r, i);
                const b = at(got, i);
                if (eq(a, b)) continue;
                differences += 1;
                const args = s.unpack(key);
                const n: usize = if (s.b == 0) 1 else 2;
                try line(out, .{ .name = r.name, .args = args[0..n], .expected = try decode(a), .actual = try reported(b, contract_ok != null), .expected_le = a, .actual_le = b, .index = i, .authority = if (replacement != null) @as(Str, "external") else "characterization" });
            }
            examined += keys.count();
            try line(out, .{ .name = r.name, .mode = r.mode, .domain = s.domain(), .examined = r.examined, .remaining = r.remaining, .divergences = differences - start });
        }
        const matched = (contract_ok orelse true) and examined > 0 and differences == 0 and incompatible == 0;
        const status: Str = if (matched) "MATCH" else "REJECT";
        try line(out, .{ .status = status, .examined = examined, .divergences = differences, .incompatible = incompatible });
        try out.flush();
        std.debug.print("{s} cases={d} divergences={d} incompatible={d}\n", .{ status, examined, differences, incompatible });
        return matched;
    }
};

fn line(out: *std.Io.Writer, item: anytype) !void {
    try std.json.Stringify.value(item, .{}, out);
    try out.writeByte('\n');
}

fn at(r: Record, i: usize) Str {
    const len = 2 * r.spec.?.width();
    return r.little_endian_hex[i * len ..][0..len];
}

fn decode(hex: Str) !u32 {
    var bytes = [_]u8{0} ** 4;
    _ = try std.fmt.hexToBytes(&bytes, hex);
    return std.mem.readInt(u32, &bytes, .little);
}

fn cli(init: std.process.Init) !bool {
    const h = Host{ .io = init.io, .alloc = init.arena.allocator() };
    const a = try init.minimal.args.toSlice(h.alloc);
    if ((a.len == 6 or a.len == 7) and (eq(a[1], "forge") or eq(a[1], "forge-module"))) {
        const rules: []const Rule = if (a.len == 7) try std.json.parseFromSliceLeaky([]Rule, h.alloc, try h.read(a[6]), .{}) else &.{};
        var owner = h;
        if (eq(a[1], "forge-module")) owner.tree = try module.Tree.resolve(h, a[2], a[3], a[4], .zig);
        try owner.forge(a[2], a[3], a[4], a[5], rules);
        return true;
    }
    if (a.len == 6 and eq(a[1], "check")) return h.check(try h.read(a[2]), a[3], a[4], a[5]);
    std.debug.print("isyfuzz forge-module REPO REV DIR BUNDLE [RULES.json]\nisyfuzz forge REPO REV FILE BUNDLE [RULES.json]\nisyfuzz check BUNDLE SHA256 CANDIDATE.zig REPORT.jsonl\n", .{});
    return error.InvalidArguments;
}

fn exam(init: std.process.Init, bytes: Str) !bool {
    const h = Host{ .io = init.io, .alloc = init.arena.allocator() };
    const args = try init.minimal.args.toSlice(h.alloc);
    const root = @import("root");
    const approved: ?Str = if (@hasDecl(root, "approval")) root.approval else null;
    if (approved) |pin| {
        if (!eq(&hash(bytes), pin)) return error.PinMismatch;
    }
    const header = try std.json.parseFromSliceLeaky(struct { format: Str }, h.alloc, bytes, .{ .ignore_unknown_fields = true });
    if (eq(header.format, "isyfuzz/2")) {
        const pin = approved orelse return error.IndependentApprovalRequired;
        if (args.len != 6) {
            std.debug.print("exam zig|rust REPO REV MODULE_DIR REPORT.jsonl\n", .{});
            return error.InvalidArguments;
        }
        const lang = std.meta.stringToEnum(module.Lang, args[1]) orelse return error.InvalidLanguage;
        var owner = h;
        owner.tree = try module.Tree.resolve(h, args[2], args[3], args[4], lang);
        return owner.check(bytes, pin, "", args[5]);
    }
    if (approved != null) return error.WrongFormat;
    if (args.len != 3) {
        std.debug.print("exam CANDIDATE.zig REPORT.jsonl\n", .{});
        return error.InvalidArguments;
    }
    return h.check(bytes, &hash(bytes), args[1], args[2]);
}

pub fn run(init: std.process.Init, comptime bundle: ?Str) void {
    const ok = (if (bundle) |bytes| exam(init, bytes) else cli(init)) catch |err| {
        std.debug.print("ERROR {s}\n", .{@errorName(err)});
        std.process.exit(2);
    };
    if (!ok) std.process.exit(1);
}

pub fn main(init: std.process.Init) void {
    run(init, null);
}
