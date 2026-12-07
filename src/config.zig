const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const options_mod = @import("options.zig");
const semver = @import("semver.zig");
const time_util = @import("time_util.zig");

pub fn applyJsonConfig(allocator: Allocator, json_bytes: []const u8, opts: *options_mod.Options) !void {
    var parsed = try std.json.parseFromSlice(std.json.Value, allocator, json_bytes, .{});
    defer parsed.deinit();

    if (parsed.value != .object) return;
    const obj = parsed.value.object;

    if (obj.get("upgrade")) |v| if (v == .bool) {
        opts.upgrade = v.bool;
    };
    if (obj.get("interactive")) |v| if (v == .bool) {
        opts.interactive = v.bool;
    };
    if (obj.get("interactiveSelect")) |v| if (v == .string) {
        if (options_mod.InteractiveSelect.fromString(v.string)) |m| opts.interactive_select = m;
    };
    if (obj.get("target")) |v| if (v == .string) {
        if (semver.Target.fromString(v.string)) |t| opts.target = t;
    };
    if (obj.get("minimal")) |v| if (v == .bool) {
        opts.minimal = v.bool;
    };
    if (obj.get("removeRange")) |v| if (v == .bool) {
        opts.remove_range = v.bool;
    };
    if (obj.get("sdk")) |v| if (v == .bool) {
        opts.sdk_check = v.bool;
    };
    if (obj.get("deprecated")) |v| if (v == .bool) {
        opts.deprecated = v.bool;
    };
    if (obj.get("pre")) |v| {
        if (v == .bool) {
            opts.pre = if (v.bool) .yes else .no;
        } else if (v == .integer) {
            opts.pre = if (v.integer != 0) .yes else .no;
        }
    }
    if (obj.get("cooldown")) |v| {
        if (v == .string) {
            if (time_util.parseCooldownSeconds(v.string)) |secs| {
                opts.cooldown_secs = secs;
                opts.cooldown_raw = try opts.dupeOwned(allocator, v.string);
            } else |_| {}
        } else if (v == .integer) {
            opts.cooldown_secs = v.integer * 86400;
            const raw = try std.fmt.allocPrint(allocator, "{d}d", .{v.integer});
            defer allocator.free(raw);
            opts.cooldown_raw = try opts.dupeOwned(allocator, raw);
        }
    }
    if (obj.get("registry")) |v| if (v == .string) {
        opts.registry = try opts.dupeOwned(allocator, v.string);
    };
    if (obj.get("concurrency")) |v| if (v == .integer and v.integer > 0) {
        opts.concurrency = @intCast(v.integer);
    };
    if (obj.get("retry")) |v| if (v == .integer and v.integer >= 0) {
        opts.retry = @intCast(v.integer);
    };
    if (obj.get("errorLevel")) |v| if (v == .integer and (v.integer == 1 or v.integer == 2)) {
        opts.error_level = @intCast(v.integer);
    };
    if (obj.get("loglevel")) |v| if (v == .string) {
        if (options_mod.LogLevel.fromString(v.string)) |l| opts.loglevel = l;
    };
    if (obj.get("color")) |v| if (v == .bool) {
        opts.color = v.bool;
    };
    if (obj.get("deep")) |v| if (v == .bool) {
        opts.deep = v.bool;
    };
    if (obj.get("workspaces")) |v| if (v == .bool) {
        opts.workspaces = v.bool;
    };
    if (obj.get("root")) |v| if (v == .bool) {
        opts.root = v.bool;
    };
    if (obj.get("cache")) |v| if (v == .bool) {
        opts.cache = v.bool;
    };
    if (obj.get("cacheFile")) |v| if (v == .string) {
        opts.cache_file = try opts.dupeOwned(allocator, v.string);
    };
    if (obj.get("cacheExpiration")) |v| if (v == .integer and v.integer > 0) {
        opts.cache_expiration_mins = v.integer;
    };
    if (obj.get("install")) |v| if (v == .string) {
        if (options_mod.InstallMode.fromString(v.string)) |im| opts.install = im;
    };
    if (obj.get("doctorInstall")) |v| if (v == .string) {
        opts.doctor_install = try opts.dupeOwned(allocator, v.string);
    };
    if (obj.get("doctorTest")) |v| if (v == .string) {
        opts.doctor_test = try opts.dupeOwned(allocator, v.string);
    };
    if (obj.get("dep")) |v| {
        if (v == .string) {
            opts.applyDepString(v.string) catch {};
        } else if (v == .array) {
            var buf: std.ArrayList(u8) = .empty;
            defer buf.deinit(allocator);
            for (v.array.items, 0..) |item, idx| {
                if (item != .string) continue;
                if (idx > 0) try buf.append(allocator, ',');
                try buf.appendSlice(allocator, item.string);
            }
            if (buf.items.len > 0) opts.applyDepString(buf.items) catch {};
        }
    }
    if (obj.get("format")) |v| {
        if (v == .string) {
            opts.format.applyList(v.string) catch {};
        } else if (v == .array) {
            var buf: std.ArrayList(u8) = .empty;
            defer buf.deinit(allocator);
            for (v.array.items, 0..) |item, idx| {
                if (item != .string) continue;
                if (idx > 0) try buf.append(allocator, ',');
                try buf.appendSlice(allocator, item.string);
            }
            if (buf.items.len > 0) opts.format.applyList(buf.items) catch {};
        }
    }
    try applyPatternField(allocator, obj, "filter", &opts.filter_patterns, opts);
    try applyPatternField(allocator, obj, "reject", &opts.reject_patterns, opts);
    try applyPatternField(allocator, obj, "filterVersion", &opts.filter_version_patterns, opts);
    try applyPatternField(allocator, obj, "rejectVersion", &opts.reject_version_patterns, opts);
}

fn applyPatternField(
    allocator: Allocator,
    obj: std.json.ObjectMap,
    key: []const u8,
    list: *std.ArrayList([]const u8),
    opts: *options_mod.Options,
) !void {
    const val = obj.get(key) orelse return;
    if (val == .string) {
        try list.append(allocator, try opts.dupeOwned(allocator, val.string));
    } else if (val == .array) {
        for (val.array.items) |item| {
            if (item == .string) {
                try list.append(allocator, try opts.dupeOwned(allocator, item.string));
            }
        }
    }
}

pub fn loadConfigFiles(
    allocator: Allocator,
    io: Io,
    home_dir: ?[]const u8,
    project_dir: ?[]const u8,
    opts: *options_mod.Options,
) !void {
    const filename = opts.config_file_name orelse ".pcurc.json";

    if (opts.config_file_path) |explicit_dir| {
        const path = try std.fs.path.join(allocator, &.{ explicit_dir, filename });
        defer allocator.free(path);
        if (Io.Dir.cwd().readFileAlloc(io, path, allocator, .limited(1024 * 1024))) |raw| {
            defer allocator.free(raw);
            applyJsonConfig(allocator, raw, opts) catch {};
        } else |_| {}
        return;
    }

    // Precedence (lowest to highest): $HOME -> project_dir -> CWD
    var loaded_paths: [3]?[]const u8 = .{ null, null, null };

    if (home_dir) |home| {
        const p = try std.fs.path.join(allocator, &.{ home, filename });
        defer allocator.free(p);
        if (Io.Dir.cwd().readFileAlloc(io, p, allocator, .limited(1024 * 1024))) |raw| {
            defer allocator.free(raw);
            applyJsonConfig(allocator, raw, opts) catch {};
            loaded_paths[0] = try allocator.dupe(u8, p);
        } else |_| {}
    }
    defer if (loaded_paths[0]) |p| allocator.free(p);

    if (project_dir) |pdir| {
        if (!std.mem.eql(u8, pdir, ".")) {
            const p = try std.fs.path.join(allocator, &.{ pdir, filename });
            defer allocator.free(p);
            if (Io.Dir.cwd().readFileAlloc(io, p, allocator, .limited(1024 * 1024))) |raw| {
                defer allocator.free(raw);
                applyJsonConfig(allocator, raw, opts) catch {};
                loaded_paths[1] = try allocator.dupe(u8, p);
            } else |_| {}
        }
    }
    defer if (loaded_paths[1]) |p| allocator.free(p);

    const cwd_path = filename;
    if (Io.Dir.cwd().readFileAlloc(io, cwd_path, allocator, .limited(1024 * 1024))) |raw| {
        defer allocator.free(raw);
        applyJsonConfig(allocator, raw, opts) catch {};
    } else |_| {}
}

test "applyJsonConfig loads .pcurc.json fields" {
    const alloc = std.testing.allocator;
    var opts: options_mod.Options = .{};
    defer opts.deinit(alloc);

    const json_cfg =
        \\{
        \\  "target": "minor",
        \\  "cooldown": "7d",
        \\  "sdk": true,
        \\  "deprecated": false,
        \\  "format": ["group", "dep", "time"],
        \\  "reject": ["flutter_*"]
        \\}
    ;

    try applyJsonConfig(alloc, json_cfg, &opts);
    try std.testing.expectEqual(semver.Target.minor, opts.target);
    try std.testing.expectEqual(@as(i64, 7 * 86400), opts.cooldown_secs);
    try std.testing.expect(opts.sdk_check);
    try std.testing.expect(!opts.deprecated);
    try std.testing.expect(opts.format.group);
    try std.testing.expect(opts.format.dep);
    try std.testing.expect(opts.format.time);
    try std.testing.expectEqual(@as(usize, 1), opts.reject_patterns.items.len);
}
