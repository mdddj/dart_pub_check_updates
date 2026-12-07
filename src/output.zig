const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const semver = @import("semver.zig");
const pubspec = @import("pubspec.zig");
const options_mod = @import("options.zig");
const time_util = @import("time_util.zig");

pub const UpgradeRow = struct {
    dep_index: usize,
    name: []const u8,
    section: pubspec.DepSection,
    current_constraint: []const u8,
    quote: pubspec.QuoteStyle,
    value_start: usize,
    value_end: usize,
    installed_version: ?[]const u8 = null,
    new_version: []const u8,
    new_constraint: []const u8,
    level: semver.UpgradeLevel,
    published_epoch: ?i64 = null,
    is_discontinued: bool = false,
    replaced_by: ?[]const u8 = null,
    homepage: ?[]const u8 = null,
    repository: ?[]const u8 = null,
    selected: bool = true,
};

pub const CooldownRow = struct {
    name: []const u8,
    current_constraint: []const u8,
    skipped_version: []const u8,
    published_epoch: ?i64 = null,
};

pub const ANSI = struct {
    pub const reset = "\x1b[0m";
    pub const fg_reset = "\x1b[39m";
    pub const bold = "\x1b[1m";
    pub const dim = "\x1b[2m";
    pub const red = "\x1b[31m";
    pub const green = "\x1b[32m";
    pub const yellow = "\x1b[33m";
    pub const cyan = "\x1b[36m";
    pub const gray = "\x1b[90m";
};

pub fn levelColor(level: semver.UpgradeLevel) []const u8 {
    return switch (level) {
        .major, .major_zero => ANSI.red,
        .minor => ANSI.cyan,
        .patch => ANSI.green,
        .none => ANSI.gray,
    };
}

/// Highlights only the changed suffix of `to_str` compared to `from_str` in the upgrade level's color.
pub fn writeColorizedUpgrade(writer: *Io.Writer, from_str: []const u8, to_str: []const u8, level: semver.UpgradeLevel, use_color: bool) !void {
    if (!use_color) {
        try writer.writeAll(to_str);
        return;
    }

    const min_len = @min(from_str.len, to_str.len);
    var diff_idx: usize = 0;
    while (diff_idx < min_len and from_str[diff_idx] == to_str[diff_idx]) : (diff_idx += 1) {}

    // Walk back to start of the numeric component so `12.0.0` vs `13.0.0` highlights `13.0.0` rather than `3.0.0`
    while (diff_idx > 0 and std.ascii.isDigit(to_str[diff_idx - 1])) {
        diff_idx -= 1;
    }

    try writer.writeAll(to_str[0..diff_idx]);
    try writer.writeAll(levelColor(level));
    try writer.writeAll(to_str[diff_idx..]);
    try writer.writeAll(ANSI.fg_reset);
}

fn writeSpaces(writer: *Io.Writer, count: usize) !void {
    var i: usize = 0;
    while (i < count) : (i += 1) {
        try writer.writeByte(' ');
    }
}

fn renderRowList(
    allocator: Allocator,
    writer: *Io.Writer,
    rows: []const UpgradeRow,
    opts: *const options_mod.Options,
    use_color: bool,
    now_epoch: i64,
    indent: usize,
) !void {
    var max_name: usize = 0;
    var max_cur: usize = 0;
    var max_new: usize = 0;
    var max_dep: usize = 0;
    var max_inst: usize = 0;

    for (rows) |r| {
        max_name = @max(max_name, r.name.len);
        max_cur = @max(max_cur, r.current_constraint.len);
        max_new = @max(max_new, r.new_constraint.len);
        if (opts.format.dep) {
            max_dep = @max(max_dep, r.section.shortLabel().len + 2);
        }
        if (opts.format.installed_version) {
            const ilen = if (r.installed_version) |iv| iv.len + 2 else 1;
            max_inst = @max(max_inst, ilen);
        }
    }

    for (rows) |r| {
        try writeSpaces(writer, indent);
        try writer.writeAll(r.name);
        try writeSpaces(writer, max_name - r.name.len + 2);

        if (opts.format.dep) {
            const lbl = r.section.shortLabel();
            if (use_color) try writer.writeAll(ANSI.gray);
            try writer.print("({s})", .{lbl});
            if (use_color) try writer.writeAll(ANSI.fg_reset);
            try writeSpaces(writer, max_dep - (lbl.len + 2) + 2);
        }

        if (opts.format.installed_version) {
            if (r.installed_version) |iv| {
                if (use_color) try writer.writeAll(ANSI.gray);
                try writer.print("[{s}]", .{iv});
                if (use_color) try writer.writeAll(ANSI.fg_reset);
                try writeSpaces(writer, max_inst - (iv.len + 2) + 2);
            } else {
                try writer.writeByte('-');
                try writeSpaces(writer, max_inst - 1 + 2);
            }
        }

        try writeSpaces(writer, max_cur - r.current_constraint.len);
        try writer.writeAll(r.current_constraint);
        try writer.writeAll("  →  ");
        try writeSpaces(writer, max_new - r.new_constraint.len);
        try writeColorizedUpgrade(writer, r.current_constraint, r.new_constraint, r.level, use_color);

        if (opts.format.time) {
            if (r.published_epoch) |ep| {
                const ago = try time_util.formatTimeAgo(allocator, ep, now_epoch);
                defer allocator.free(ago);
                if (use_color) try writer.writeAll(ANSI.gray);
                try writer.print("  {s}", .{ago});
                if (use_color) try writer.writeAll(ANSI.fg_reset);
            }
        }

        if (opts.format.repo) {
            if (r.repository) |repo| {
                if (use_color) try writer.writeAll(ANSI.gray);
                try writer.print("  {s}", .{repo});
                if (use_color) try writer.writeAll(ANSI.fg_reset);
            }
        }

        if (opts.format.homepage) {
            if (r.homepage) |hp| {
                if (use_color) try writer.writeAll(ANSI.gray);
                try writer.print("  {s}", .{hp});
                if (use_color) try writer.writeAll(ANSI.fg_reset);
            }
        }

        if (r.is_discontinued) {
            if (use_color) try writer.writeAll(ANSI.yellow);
            if (r.replaced_by) |rep| {
                try writer.print("  [discontinued -> {s}]", .{rep});
            } else {
                try writer.writeAll("  [discontinued]");
            }
            if (use_color) try writer.writeAll(ANSI.fg_reset);
        }

        try writer.writeByte('\n');
    }
}

pub fn renderUpgrades(
    allocator: Allocator,
    writer: *Io.Writer,
    rows: []const UpgradeRow,
    cooldown_rows: []const CooldownRow,
    opts: *const options_mod.Options,
    use_color: bool,
    now_epoch: i64,
) !void {
    if (opts.format.lines) {
        for (rows) |r| {
            try writer.print("{s}:{s}\n", .{ r.name, r.new_constraint });
        }
        return;
    }

    if (rows.len > 0) {
        if (opts.format.group) {
            const groups = [_]struct {
                level: semver.UpgradeLevel,
                title: []const u8,
                subtitle: []const u8,
                color: []const u8,
            }{
                .{ .level = .patch, .title = "Patch", .subtitle = "Backwards-compatible bug fixes", .color = ANSI.green },
                .{ .level = .minor, .title = "Minor", .subtitle = "Backwards-compatible features", .color = ANSI.cyan },
                .{ .level = .major, .title = "Major", .subtitle = "Potentially breaking API changes", .color = ANSI.red },
                .{ .level = .major_zero, .title = "Major version zero", .subtitle = "Anything may change", .color = ANSI.red },
            };

            var bucket: std.ArrayList(UpgradeRow) = .empty;
            defer bucket.deinit(allocator);

            for (groups) |g| {
                bucket.clearRetainingCapacity();
                for (rows) |r| {
                    if (r.level == g.level) try bucket.append(allocator, r);
                }
                if (bucket.items.len == 0) continue;

                try writer.writeByte('\n');
                if (use_color) try writer.writeAll(g.color);
                try writer.writeAll(g.title);
                if (use_color) try writer.writeAll(ANSI.fg_reset);
                if (use_color) try writer.writeAll(ANSI.gray);
                try writer.print("   {s}\n", .{g.subtitle});
                if (use_color) try writer.writeAll(ANSI.fg_reset);

                try renderRowList(allocator, writer, bucket.items, opts, use_color, now_epoch, 1);
            }
        } else {
            try renderRowList(allocator, writer, rows, opts, use_color, now_epoch, 1);
        }
    }

    if (opts.format.cooldown and cooldown_rows.len > 0) {
        try writer.writeByte('\n');
        if (use_color) try writer.writeAll(ANSI.yellow);
        if (opts.cooldown_raw) |cr| {
            try writer.print("Skipped due to {s} cooldown\n", .{cr});
        } else {
            try writer.writeAll("Skipped due to cooldown\n");
        }
        if (use_color) try writer.writeAll(ANSI.fg_reset);

        var max_name: usize = 0;
        var max_cur: usize = 0;
        var max_ver: usize = 0;
        for (cooldown_rows) |c| {
            max_name = @max(max_name, c.name.len);
            max_cur = @max(max_cur, c.current_constraint.len);
            max_ver = @max(max_ver, c.skipped_version.len);
        }

        for (cooldown_rows) |c| {
            try writer.writeByte(' ');
            try writer.writeAll(c.name);
            try writeSpaces(writer, max_name - c.name.len + 2);
            try writeSpaces(writer, max_cur - c.current_constraint.len);
            try writer.writeAll(c.current_constraint);
            try writer.writeAll("  →  ");
            try writeSpaces(writer, max_ver - c.skipped_version.len);
            if (use_color) try writer.writeAll(ANSI.gray);
            try writer.writeAll(c.skipped_version);
            if (c.published_epoch) |ep| {
                const ago = try time_util.formatTimeAgo(allocator, ep, now_epoch);
                defer allocator.free(ago);
                try writer.print("  ({s})", .{ago});
            }
            if (use_color) try writer.writeAll(ANSI.fg_reset);
            try writer.writeByte('\n');
        }
    }
}

pub fn renderJsonUpgraded(allocator: Allocator, writer: *Io.Writer, rows: []const UpgradeRow) !void {
    var out: Io.Writer.Allocating = .init(allocator);
    defer out.deinit();

    var jw: std.json.Stringify = .{
        .writer = &out.writer,
        .options = .{ .whitespace = .indent_2 },
    };

    try jw.beginObject();
    for (rows) |r| {
        try jw.objectField(r.name);
        try jw.write(r.new_constraint);
    }
    try jw.endObject();

    try writer.writeAll(out.written());
    try writer.writeByte('\n');
}

pub fn renderJsonPubspec(
    allocator: Allocator,
    writer: *Io.Writer,
    ps: pubspec.Pubspec,
    rows: []const UpgradeRow,
    include_meta: bool,
) !void {
    var out: Io.Writer.Allocating = .init(allocator);
    defer out.deinit();

    var jw: std.json.Stringify = .{
        .writer = &out.writer,
        .options = .{ .whitespace = .indent_2 },
    };

    try jw.beginObject();
    if (include_meta) {
        if (ps.name) |n| {
            try jw.objectField("name");
            try jw.write(n);
        }
        if (ps.sdk_constraint) |sdk| {
            try jw.objectField("environment");
            try jw.beginObject();
            try jw.objectField("sdk");
            try jw.write(sdk);
            try jw.endObject();
        }
    }

    const sections = [_]pubspec.DepSection{ .prod, .dev, .overrides };
    for (sections) |sec| {
        var count: usize = 0;
        for (ps.dependencies) |d| {
            if (d.section == sec and d.source == .hosted) count += 1;
        }
        if (count == 0) continue;

        try jw.objectField(sec.label());
        try jw.beginObject();
        for (ps.dependencies, 0..) |d, idx| {
            if (d.section != sec or d.source != .hosted) continue;
            var constraint_val = d.raw_constraint;
            for (rows) |r| {
                if (r.dep_index == idx) {
                    constraint_val = r.new_constraint;
                    break;
                }
            }
            try jw.objectField(d.name);
            try jw.write(if (constraint_val.len > 0) constraint_val else "any");
        }
        try jw.endObject();
    }

    try jw.endObject();
    try writer.writeAll(out.written());
    try writer.writeByte('\n');
}

pub const ProgressBar = struct {
    io: Io,
    enabled: bool,
    mutex: Io.Mutex = .init,
    last_len: usize = 0,

    pub fn update(self: *ProgressBar, done: usize, total: usize) void {
        if (!self.enabled or total == 0) return;
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);

        const width: usize = 20;
        const filled = @min(width, (done * width) / total);
        const pct = (done * 100) / total;

        var buf: [128]u8 = undefined;
        var pos: usize = 0;
        buf[pos] = '\r';
        pos += 1;
        buf[pos] = '[';
        pos += 1;
        for (0..width) |i| {
            buf[pos] = if (i < filled) '=' else ' ';
            pos += 1;
        }
        const tail = std.fmt.bufPrint(buf[pos..], "] {d}/{d} {d}%", .{ done, total, pct }) catch return;
        pos += tail.len;

        const stderr = Io.File.stderr();
        var wbuf: [256]u8 = undefined;
        var fw: Io.File.Writer = .init(stderr, self.io, &wbuf);
        fw.interface.writeAll(buf[0..pos]) catch return;
        fw.interface.flush() catch return;
        self.last_len = pos;
    }

    pub fn clear(self: *ProgressBar) void {
        if (!self.enabled or self.last_len == 0) return;
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);

        const stderr = Io.File.stderr();
        var wbuf: [256]u8 = undefined;
        var fw: Io.File.Writer = .init(stderr, self.io, &wbuf);
        fw.interface.writeByte('\r') catch return;
        for (0..self.last_len) |_| {
            fw.interface.writeByte(' ') catch return;
        }
        fw.interface.writeByte('\r') catch return;
        fw.interface.flush() catch return;
        self.last_len = 0;
    }
};

test "writeColorizedUpgrade highlights changed suffix" {
    const alloc = std.testing.allocator;
    var out: Io.Writer.Allocating = .init(alloc);
    defer out.deinit();

    try writeColorizedUpgrade(&out.writer, "^1.2.0", "^1.5.0", .minor, true);
    try std.testing.expectEqualStrings("^1.\x1b[36m5.0\x1b[39m", out.written());
}

test "renderJsonUpgraded produces clean JSON" {
    const alloc = std.testing.allocator;
    var out: Io.Writer.Allocating = .init(alloc);
    defer out.deinit();

    const rows = [_]UpgradeRow{
        .{
            .dep_index = 0,
            .name = "http",
            .section = .prod,
            .current_constraint = "^1.1.0",
            .quote = .none,
            .value_start = 0,
            .value_end = 0,
            .new_version = "1.3.0",
            .new_constraint = "^1.3.0",
            .level = .minor,
        },
    };
    try renderJsonUpgraded(alloc, &out.writer, &rows);
    try std.testing.expect(std.mem.find(u8, out.written(), "\"http\": \"^1.3.0\"") != null);
}
