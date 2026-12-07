const std = @import("std");
const Allocator = std.mem.Allocator;

/// Howard Hinnant's civil-from-days / days-from-civil algorithm.
/// Converts (year, month 1..12, day 1..31) to days since 1970-01-01.
fn daysFromCivil(year_in: i64, month: u32, day: u32) i64 {
    const m: i64 = @intCast(month);
    const d: i64 = @intCast(day);
    const y: i64 = year_in - @as(i64, if (m <= 2) 1 else 0);
    const era: i64 = @divFloor(y, 400);
    const yoe: i64 = y - era * 400; // [0, 399]
    const doy: i64 = @divTrunc(153 * (m + @as(i64, if (m > 2) -3 else 9)) + 2, 5) + d - 1; // [0, 365]
    const doe: i64 = yoe * 365 + @divTrunc(yoe, 4) - @divTrunc(yoe, 100) + doy; // [0, 146096]
    return era * 146097 + doe - 719468;
}

pub const ParseTimeError = error{
    InvalidTimestamp,
};

/// Parses an ISO-8601 timestamp like `2025-03-14T08:30:45.123456Z` or `2025-03-14T08:30:45+08:00`
/// into Unix epoch seconds (UTC).
pub fn parseIso8601ToEpochSeconds(s: []const u8) ParseTimeError!i64 {
    const trimmed = std.mem.trim(u8, s, " \t\r\n");
    // Minimum: YYYY-MM-DDTHH:MM:SSZ (20 chars) or without Z (19 chars)
    if (trimmed.len < 19) return error.InvalidTimestamp;
    if (trimmed[4] != '-' or trimmed[7] != '-' or (trimmed[10] != 'T' and trimmed[10] != 't' and trimmed[10] != ' ')) {
        return error.InvalidTimestamp;
    }
    if (trimmed[13] != ':' or trimmed[16] != ':') return error.InvalidTimestamp;

    const year = std.fmt.parseInt(i64, trimmed[0..4], 10) catch return error.InvalidTimestamp;
    const month = std.fmt.parseInt(u32, trimmed[5..7], 10) catch return error.InvalidTimestamp;
    const day = std.fmt.parseInt(u32, trimmed[8..10], 10) catch return error.InvalidTimestamp;
    const hour = std.fmt.parseInt(i64, trimmed[11..13], 10) catch return error.InvalidTimestamp;
    const minute = std.fmt.parseInt(i64, trimmed[14..16], 10) catch return error.InvalidTimestamp;
    const second = std.fmt.parseInt(i64, trimmed[17..19], 10) catch return error.InvalidTimestamp;

    if (month < 1 or month > 12 or day < 1 or day > 31) return error.InvalidTimestamp;
    if (hour < 0 or hour > 23 or minute < 0 or minute > 59 or second < 0 or second > 60) {
        return error.InvalidTimestamp;
    }

    var idx: usize = 19;
    // Skip fractional seconds if present
    if (idx < trimmed.len and trimmed[idx] == '.') {
        idx += 1;
        if (idx >= trimmed.len or !std.ascii.isDigit(trimmed[idx])) return error.InvalidTimestamp;
        while (idx < trimmed.len and std.ascii.isDigit(trimmed[idx])) : (idx += 1) {}
    }

    var tz_offset_secs: i64 = 0;
    if (idx < trimmed.len) {
        if (trimmed[idx] == 'Z' or trimmed[idx] == 'z') {
            if (idx + 1 != trimmed.len) return error.InvalidTimestamp;
        } else if (trimmed[idx] == '+' or trimmed[idx] == '-') {
            const sign: i64 = if (trimmed[idx] == '+') 1 else -1;
            const tz = trimmed[idx + 1 ..];
            if (tz.len == 5 and tz[2] == ':') {
                const th = std.fmt.parseInt(i64, tz[0..2], 10) catch return error.InvalidTimestamp;
                const tm = std.fmt.parseInt(i64, tz[3..5], 10) catch return error.InvalidTimestamp;
                tz_offset_secs = sign * (th * 3600 + tm * 60);
            } else if (tz.len == 4) {
                const th = std.fmt.parseInt(i64, tz[0..2], 10) catch return error.InvalidTimestamp;
                const tm = std.fmt.parseInt(i64, tz[2..4], 10) catch return error.InvalidTimestamp;
                tz_offset_secs = sign * (th * 3600 + tm * 60);
            } else {
                return error.InvalidTimestamp;
            }
        } else {
            return error.InvalidTimestamp;
        }
    }

    const days = daysFromCivil(year, month, day);
    return days * 86400 + hour * 3600 + minute * 60 + second - tz_offset_secs;
}

pub const ParseCooldownError = error{
    InvalidCooldown,
};

/// Parses cooldown string like "7", "7d", "12h", "30m" into seconds.
pub fn parseCooldownSeconds(raw: []const u8) ParseCooldownError!i64 {
    const s = std.mem.trim(u8, raw, " \t\r\n");
    if (s.len == 0) return error.InvalidCooldown;

    const last = s[s.len - 1];
    if (std.ascii.isDigit(last)) {
        const days = std.fmt.parseInt(i64, s, 10) catch return error.InvalidCooldown;
        if (days < 0) return error.InvalidCooldown;
        return days * 86400;
    }

    const num_str = s[0 .. s.len - 1];
    if (num_str.len == 0) return error.InvalidCooldown;
    const val = std.fmt.parseInt(i64, num_str, 10) catch return error.InvalidCooldown;
    if (val < 0) return error.InvalidCooldown;

    return switch (std.ascii.toLower(last)) {
        'd' => val * 86400,
        'h' => val * 3600,
        'm' => val * 60,
        's' => val,
        else => error.InvalidCooldown,
    };
}

pub fn formatTimeAgo(allocator: Allocator, published_epoch: i64, now_epoch: i64) Allocator.Error![]u8 {
    const diff = if (now_epoch > published_epoch) now_epoch - published_epoch else 0;
    if (diff < 60) {
        return std.fmt.allocPrint(allocator, "{d}s ago", .{diff});
    } else if (diff < 3600) {
        const mins = @divTrunc(diff, 60);
        return std.fmt.allocPrint(allocator, "{d} {s} ago", .{ mins, if (mins == 1) "minute" else "minutes" });
    } else if (diff < 86400) {
        const hrs = @divTrunc(diff, 3600);
        return std.fmt.allocPrint(allocator, "{d} {s} ago", .{ hrs, if (hrs == 1) "hour" else "hours" });
    } else if (diff < 30 * 86400) {
        const days = @divTrunc(diff, 86400);
        return std.fmt.allocPrint(allocator, "{d} {s} ago", .{ days, if (days == 1) "day" else "days" });
    } else if (diff < 365 * 86400) {
        const months = @divTrunc(diff, 30 * 86400);
        return std.fmt.allocPrint(allocator, "{d} {s} ago", .{ months, if (months == 1) "month" else "months" });
    } else {
        const years = @divTrunc(diff, 365 * 86400);
        return std.fmt.allocPrint(allocator, "{d} {s} ago", .{ years, if (years == 1) "year" else "years" });
    }
}

test "parseIso8601ToEpochSeconds" {
    try std.testing.expectEqual(@as(i64, 0), try parseIso8601ToEpochSeconds("1970-01-01T00:00:00Z"));
    try std.testing.expectEqual(@as(i64, 1700000000), try parseIso8601ToEpochSeconds("2023-11-14T22:13:20.123456Z"));
    try std.testing.expectEqual(@as(i64, 1700000000), try parseIso8601ToEpochSeconds("2023-11-15T06:13:20+08:00"));
    try std.testing.expectError(error.InvalidTimestamp, parseIso8601ToEpochSeconds("not-a-date"));
}

test "parseCooldownSeconds" {
    try std.testing.expectEqual(@as(i64, 7 * 86400), try parseCooldownSeconds("7"));
    try std.testing.expectEqual(@as(i64, 7 * 86400), try parseCooldownSeconds("7d"));
    try std.testing.expectEqual(@as(i64, 12 * 3600), try parseCooldownSeconds("12h"));
    try std.testing.expectEqual(@as(i64, 30 * 60), try parseCooldownSeconds("30m"));
    try std.testing.expectError(error.InvalidCooldown, parseCooldownSeconds("abc"));
}

test "formatTimeAgo" {
    const alloc = std.testing.allocator;
    const s1 = try formatTimeAgo(alloc, 1000, 1000 + 5 * 86400);
    defer alloc.free(s1);
    try std.testing.expectEqualStrings("5 days ago", s1);

    const s2 = try formatTimeAgo(alloc, 1000, 1000 + 3600);
    defer alloc.free(s2);
    try std.testing.expectEqualStrings("1 hour ago", s2);
}
