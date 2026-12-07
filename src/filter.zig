const std = @import("std");
const pubspec = @import("pubspec.zig");

/// Matches `text` against a glob pattern supporting `*` (0+ chars) and `?` (1 char).
pub fn globMatch(pattern: []const u8, text: []const u8) bool {
    var pi: usize = 0;
    var ti: usize = 0;
    var star_pi: ?usize = null;
    var star_ti: usize = 0;

    while (ti < text.len) {
        if (pi < pattern.len and (pattern[pi] == '?' or pattern[pi] == text[ti])) {
            pi += 1;
            ti += 1;
        } else if (pi < pattern.len and pattern[pi] == '*') {
            star_pi = pi;
            star_ti = ti;
            pi += 1;
        } else if (star_pi) |sp| {
            pi = sp + 1;
            star_ti += 1;
            ti = star_ti;
        } else {
            return false;
        }
    }

    while (pi < pattern.len and pattern[pi] == '*') : (pi += 1) {}
    return pi == pattern.len;
}

/// Supports glob patterns (`*`, `?`) and simple `/regex/` expressions (`^`, `$`, `.*`).
pub fn matchSinglePattern(pattern_raw: []const u8, text: []const u8) bool {
    const pattern = std.mem.trim(u8, pattern_raw, " \t");
    if (pattern.len == 0) return false;

    if (pattern.len >= 2 and pattern[0] == '/' and pattern[pattern.len - 1] == '/') {
        var inner = pattern[1 .. pattern.len - 1];
        const anchored_start = inner.len > 0 and inner[0] == '^';
        if (anchored_start) inner = inner[1..];
        const anchored_end = inner.len > 0 and inner[inner.len - 1] == '$';
        if (anchored_end) inner = inner[0 .. inner.len - 1];

        if (anchored_start and anchored_end) {
            return regexSimpleMatch(inner, text);
        } else if (anchored_start) {
            // Prefix match using glob-style `inner*`
            return regexPrefixMatch(inner, text);
        } else if (anchored_end) {
            return regexSuffixMatch(inner, text);
        } else {
            return regexContainsMatch(inner, text);
        }
    }

    return globMatch(pattern, text);
}

fn regexSimpleMatch(regex_core: []const u8, text: []const u8) bool {
    // Convert `.*` -> `*` and `.` -> `?` in a small stack buffer for simple regexes
    var buf: [512]u8 = undefined;
    var len: usize = 0;
    var i: usize = 0;
    while (i < regex_core.len and len < buf.len) : (i += 1) {
        if (regex_core[i] == '\\' and i + 1 < regex_core.len) {
            i += 1;
            buf[len] = regex_core[i];
            len += 1;
        } else if (regex_core[i] == '.' and i + 1 < regex_core.len and regex_core[i + 1] == '*') {
            buf[len] = '*';
            len += 1;
            i += 1;
        } else if (regex_core[i] == '.') {
            buf[len] = '?';
            len += 1;
        } else {
            buf[len] = regex_core[i];
            len += 1;
        }
    }
    return globMatch(buf[0..len], text);
}

fn regexPrefixMatch(regex_core: []const u8, text: []const u8) bool {
    var buf: [512]u8 = undefined;
    var len: usize = 0;
    var i: usize = 0;
    while (i < regex_core.len and len + 1 < buf.len) : (i += 1) {
        if (regex_core[i] == '\\' and i + 1 < regex_core.len) {
            i += 1;
            buf[len] = regex_core[i];
            len += 1;
        } else if (regex_core[i] == '.' and i + 1 < regex_core.len and regex_core[i + 1] == '*') {
            buf[len] = '*';
            len += 1;
            i += 1;
        } else if (regex_core[i] == '.') {
            buf[len] = '?';
            len += 1;
        } else {
            buf[len] = regex_core[i];
            len += 1;
        }
    }
    buf[len] = '*';
    len += 1;
    return globMatch(buf[0..len], text);
}

fn regexSuffixMatch(regex_core: []const u8, text: []const u8) bool {
    var buf: [512]u8 = undefined;
    buf[0] = '*';
    var len: usize = 1;
    var i: usize = 0;
    while (i < regex_core.len and len < buf.len) : (i += 1) {
        if (regex_core[i] == '\\' and i + 1 < regex_core.len) {
            i += 1;
            buf[len] = regex_core[i];
            len += 1;
        } else if (regex_core[i] == '.' and i + 1 < regex_core.len and regex_core[i + 1] == '*') {
            buf[len] = '*';
            len += 1;
            i += 1;
        } else if (regex_core[i] == '.') {
            buf[len] = '?';
            len += 1;
        } else {
            buf[len] = regex_core[i];
            len += 1;
        }
    }
    return globMatch(buf[0..len], text);
}

fn regexContainsMatch(regex_core: []const u8, text: []const u8) bool {
    var buf: [512]u8 = undefined;
    buf[0] = '*';
    var len: usize = 1;
    var i: usize = 0;
    while (i < regex_core.len and len + 1 < buf.len) : (i += 1) {
        if (regex_core[i] == '\\' and i + 1 < regex_core.len) {
            i += 1;
            buf[len] = regex_core[i];
            len += 1;
        } else if (regex_core[i] == '.' and i + 1 < regex_core.len and regex_core[i + 1] == '*') {
            buf[len] = '*';
            len += 1;
            i += 1;
        } else if (regex_core[i] == '.') {
            buf[len] = '?';
            len += 1;
        } else {
            buf[len] = regex_core[i];
            len += 1;
        }
    }
    buf[len] = '*';
    len += 1;
    return globMatch(buf[0..len], text);
}

/// Evaluates a list of comma/space-separated pattern strings (supporting `!` negation).
/// Returns:
/// - `matched`: true if `text` matches positive patterns (or there are no positive patterns) AND no negated pattern.
pub fn matchesFilterList(pattern_groups: []const []const u8, text: []const u8, default_if_empty: bool) bool {
    var has_positive = false;
    var matched_positive = false;
    var matched_negative = false;

    for (pattern_groups) |group| {
        var it = std.mem.tokenizeAny(u8, group, ", \t");
        while (it.next()) |raw_tok| {
            const tok = std.mem.trim(u8, raw_tok, " \t");
            if (tok.len == 0) continue;
            if (tok[0] == '!') {
                if (tok.len > 1 and matchSinglePattern(tok[1..], text)) {
                    matched_negative = true;
                }
            } else {
                has_positive = true;
                if (matchSinglePattern(tok, text)) {
                    matched_positive = true;
                }
            }
        }
    }

    if (matched_negative) return false;
    if (!has_positive) return default_if_empty;
    return matched_positive;
}

pub fn matchesRejectList(pattern_groups: []const []const u8, text: []const u8) bool {
    for (pattern_groups) |group| {
        var it = std.mem.tokenizeAny(u8, group, ", \t");
        while (it.next()) |raw_tok| {
            const tok = std.mem.trim(u8, raw_tok, " \t");
            if (tok.len == 0) continue;
            if (matchSinglePattern(tok, text)) return true;
        }
    }
    return false;
}

pub const DepSectionFlags = struct {
    prod: bool = true,
    dev: bool = true,
    overrides: bool = false,

    pub fn allows(self: DepSectionFlags, section: pubspec.DepSection) bool {
        return switch (section) {
            .prod => self.prod,
            .dev => self.dev,
            .overrides => self.overrides,
        };
    }
};

pub fn shouldCheckDependency(
    dep: pubspec.Dependency,
    dep_sections: DepSectionFlags,
    filter_patterns: []const []const u8,
    reject_patterns: []const []const u8,
    filter_version_patterns: []const []const u8,
    reject_version_patterns: []const []const u8,
) bool {
    if (dep.source != .hosted) return false;
    if (!dep_sections.allows(dep.section)) return false;

    if (filter_patterns.len > 0) {
        if (!matchesFilterList(filter_patterns, dep.name, true)) return false;
    }
    if (reject_patterns.len > 0) {
        if (matchesRejectList(reject_patterns, dep.name)) return false;
    }

    if (filter_version_patterns.len > 0) {
        if (!matchesFilterList(filter_version_patterns, dep.raw_constraint, true)) return false;
    }
    if (reject_version_patterns.len > 0) {
        if (matchesRejectList(reject_version_patterns, dep.raw_constraint)) return false;
    }

    return true;
}

test "globMatch and filter lists" {
    try std.testing.expect(globMatch("flutter_*", "flutter_bloc"));
    try std.testing.expect(!globMatch("flutter_*", "bloc"));
    try std.testing.expect(globMatch("?ttp", "http"));

    const f1 = [_][]const u8{"flutter_* !flutter_test"};
    try std.testing.expect(matchesFilterList(&f1, "flutter_bloc", true));
    try std.testing.expect(!matchesFilterList(&f1, "flutter_test", true));
    try std.testing.expect(!matchesFilterList(&f1, "http", true));

    const f2 = [_][]const u8{"!dio"};
    try std.testing.expect(matchesFilterList(&f2, "http", true));
    try std.testing.expect(!matchesFilterList(&f2, "dio", true));

    const f3 = [_][]const u8{"/^riverpod/"};
    try std.testing.expect(matchesFilterList(&f3, "riverpod_annotation", true));
    try std.testing.expect(!matchesFilterList(&f3, "hooks_riverpod", true));
}
