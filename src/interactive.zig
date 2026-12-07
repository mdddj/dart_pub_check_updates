const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const semver = @import("semver.zig");
const options_mod = @import("options.zig");
const output = @import("output.zig");

pub fn isPreSelected(level: semver.UpgradeLevel, mode: options_mod.InteractiveSelect, group_enabled: bool) bool {
    return switch (mode) {
        .none => false,
        .all => true,
        .patch => level == .patch,
        .minor => level == .patch or level == .minor,
        .auto => if (group_enabled) (level == .patch or level == .minor) else true,
    };
}

/// Interactive terminal selector for `-i`. Returns `true` if user confirmed upgrade, `false` if cancelled.
pub fn runInteractiveSelector(
    allocator: Allocator,
    io: Io,
    rows: []output.UpgradeRow,
    opts: *const options_mod.Options,
    use_color: bool,
) !bool {
    if (rows.len == 0) return false;

    const stdin = Io.File.stdin();
    const stdout = Io.File.stdout();
    const is_tty = (stdin.isTty(io) catch false) and (stdout.isTty(io) catch false);
    if (!is_tty) {
        return error.NotATerminal;
    }

    for (rows) |*r| {
        r.selected = isPreSelected(r.level, opts.interactive_select, opts.format.group);
    }

    const orig_termios = try std.posix.tcgetattr(stdin.handle);
    var raw = orig_termios;
    raw.lflag.ICANON = false;
    raw.lflag.ECHO = false;
    raw.cc[@intFromEnum(std.posix.V.MIN)] = 1;
    raw.cc[@intFromEnum(std.posix.V.TIME)] = 0;
    try std.posix.tcsetattr(stdin.handle, .FLUSH, raw);
    defer {
        std.posix.tcsetattr(stdin.handle, .FLUSH, orig_termios) catch {};
        var wbuf: [64]u8 = undefined;
        var fw: Io.File.Writer = .init(stdout, io, &wbuf);
        fw.interface.writeAll("\x1b[?25h\n") catch {};
        fw.interface.flush() catch {};
    }

    var cursor: usize = 0;
    var rendered_lines: usize = 0;

    var wbuf: [4096]u8 = undefined;
    var fw: Io.File.Writer = .init(stdout, io, &wbuf);
    const w = &fw.interface;
    try w.writeAll("\x1b[?25l");

    var in_buf: [16]u8 = undefined;
    var in_reader = stdin.reader(io, &in_buf);

    while (true) {
        // Rewind previous render
        if (rendered_lines > 0) {
            try w.print("\x1b[{d}A\r", .{rendered_lines});
        }

        var lines: usize = 0;
        if (use_color) try w.writeAll(output.ANSI.bold);
        try w.writeAll("? Choose which packages to update\x1b[K\n");
        if (use_color) try w.writeAll(output.ANSI.reset);
        lines += 1;

        var max_name: usize = 0;
        var max_cur: usize = 0;
        for (rows) |r| {
            max_name = @max(max_name, r.name.len);
            max_cur = @max(max_cur, r.current_constraint.len);
        }

        for (rows, 0..) |r, idx| {
            const is_cur = idx == cursor;
            if (is_cur and use_color) try w.writeAll(output.ANSI.cyan);
            try w.writeAll(if (is_cur) " > " else "   ");
            if (is_cur and use_color) try w.writeAll(output.ANSI.fg_reset);

            if (r.selected) {
                if (use_color) try w.writeAll(output.ANSI.green);
                try w.writeAll("◉ ");
                if (use_color) try w.writeAll(output.ANSI.fg_reset);
            } else {
                if (use_color) try w.writeAll(output.ANSI.gray);
                try w.writeAll("◯ ");
                if (use_color) try w.writeAll(output.ANSI.fg_reset);
            }

            try w.writeAll(r.name);
            for (0..(max_name - r.name.len + 2)) |_| try w.writeByte(' ');
            for (0..(max_cur - r.current_constraint.len)) |_| try w.writeByte(' ');
            try w.writeAll(r.current_constraint);
            try w.writeAll("  →  ");
            try output.writeColorizedUpgrade(w, r.current_constraint, r.new_constraint, r.level, use_color);
            try w.writeAll("\x1b[K\n");
            lines += 1;
        }

        if (use_color) try w.writeAll(output.ANSI.gray);
        try w.writeAll("  (↑/↓ move, Space toggle, a toggle all, Enter confirm, q cancel)\x1b[K\n");
        if (use_color) try w.writeAll(output.ANSI.fg_reset);
        lines += 1;
        try w.flush();
        rendered_lines = lines;

        const b0 = in_reader.interface.takeByte() catch return false;
        if (b0 == '\r' or b0 == '\n') {
            return true;
        } else if (b0 == 3 or b0 == 'q' or b0 == 'Q') {
            return false;
        } else if (b0 == ' ') {
            rows[cursor].selected = !rows[cursor].selected;
        } else if (b0 == 'a' or b0 == 'A') {
            var all_selected = true;
            for (rows) |r| {
                if (!r.selected) {
                    all_selected = false;
                    break;
                }
            }
            for (rows) |*r| r.selected = !all_selected;
        } else if (b0 == 'j' or b0 == 'J') {
            if (cursor + 1 < rows.len) cursor += 1;
        } else if (b0 == 'k' or b0 == 'K') {
            if (cursor > 0) cursor -= 1;
        } else if (b0 == 0x1b) {
            const b1 = in_reader.interface.takeByte() catch return false;
            if (b1 == '[') {
                const b2 = in_reader.interface.takeByte() catch continue;
                if (b2 == 'A' and cursor > 0) {
                    cursor -= 1;
                } else if (b2 == 'B' and cursor + 1 < rows.len) {
                    cursor += 1;
                }
            } else {
                return false;
            }
        }
    }
    _ = allocator;
}

test "isPreSelected matches ncu semantics" {
    try std.testing.expect(isPreSelected(.patch, .auto, true));
    try std.testing.expect(isPreSelected(.minor, .auto, true));
    try std.testing.expect(!isPreSelected(.major, .auto, true));
    try std.testing.expect(!isPreSelected(.major_zero, .auto, true));

    try std.testing.expect(isPreSelected(.major, .auto, false));
    try std.testing.expect(!isPreSelected(.minor, .patch, true));
    try std.testing.expect(isPreSelected(.minor, .minor, true));
    try std.testing.expect(!isPreSelected(.patch, .none, true));
    try std.testing.expect(isPreSelected(.major_zero, .all, true));
}
