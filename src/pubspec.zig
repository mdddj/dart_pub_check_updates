const std = @import("std");
const Allocator = std.mem.Allocator;

pub const DepSection = enum {
    prod,
    dev,
    overrides,

    pub fn label(self: DepSection) []const u8 {
        return switch (self) {
            .prod => "dependencies",
            .dev => "dev_dependencies",
            .overrides => "dependency_overrides",
        };
    }

    pub fn shortLabel(self: DepSection) []const u8 {
        return switch (self) {
            .prod => "prod",
            .dev => "dev",
            .overrides => "overrides",
        };
    }

    pub fn fromCliName(s: []const u8) ?DepSection {
        if (std.mem.eql(u8, s, "prod") or std.mem.eql(u8, s, "dependencies")) return .prod;
        if (std.mem.eql(u8, s, "dev") or std.mem.eql(u8, s, "dev_dependencies")) return .dev;
        if (std.mem.eql(u8, s, "overrides") or std.mem.eql(u8, s, "dependency_overrides")) return .overrides;
        return null;
    }
};

pub const DepSource = enum {
    hosted,
    sdk,
    path,
    git,
};

pub const QuoteStyle = enum {
    none,
    single,
    double,
};

pub const Dependency = struct {
    name: []const u8,
    section: DepSection,
    source: DepSource,
    raw_constraint: []const u8,
    quote: QuoteStyle,
    /// Byte offsets in the original pubspec.yaml text covering the scalar token (including quotes if any).
    value_start: usize,
    value_end: usize,
    hosted_url: ?[]const u8 = null,
    line_number: usize,
};

pub const Pubspec = struct {
    name: ?[]const u8 = null,
    sdk_constraint: ?[]const u8 = null,
    is_flutter: bool = false,
    workspaces: [][]const u8,
    dependencies: []Dependency,

    pub fn deinit(self: Pubspec, allocator: Allocator) void {
        if (self.name) |n| allocator.free(n);
        if (self.sdk_constraint) |s| allocator.free(s);
        for (self.workspaces) |w| allocator.free(w);
        allocator.free(self.workspaces);
        for (self.dependencies) |d| {
            allocator.free(d.name);
            allocator.free(d.raw_constraint);
            if (d.hosted_url) |u| allocator.free(u);
        }
        allocator.free(self.dependencies);
    }
};

pub const UpgradeEdit = struct {
    value_start: usize,
    value_end: usize,
    quote: QuoteStyle,
    new_value: []const u8,
};

const SectionKind = enum {
    none,
    environment,
    workspace,
    dep_prod,
    dep_dev,
    dep_overrides,
};

const ScalarSlice = struct {
    value: []const u8,
    quote: QuoteStyle,
    start: usize,
    end: usize,
};

fn countIndent(line: []const u8) usize {
    var i: usize = 0;
    while (i < line.len and line[i] == ' ') : (i += 1) {}
    return i;
}

/// Strips inline comments outside single/double quotes and returns trimmed slice + byte span.
fn parseScalarSpan(line_start: usize, raw_after_colon: []const u8, colon_offset_in_line: usize) ScalarSlice {
    var i: usize = 0;
    while (i < raw_after_colon.len and (raw_after_colon[i] == ' ' or raw_after_colon[i] == '\t')) : (i += 1) {}

    if (i >= raw_after_colon.len or raw_after_colon[i] == '#') {
        const pos = line_start + colon_offset_in_line + 1;
        return .{ .value = "", .quote = .none, .start = pos, .end = pos };
    }

    const first = raw_after_colon[i];
    if (first == '\'' or first == '"') {
        const q: QuoteStyle = if (first == '\'') .single else .double;
        const start_abs = line_start + colon_offset_in_line + 1 + i;
        var j: usize = i + 1;
        while (j < raw_after_colon.len) : (j += 1) {
            if (first == '"' and raw_after_colon[j] == '\\' and j + 1 < raw_after_colon.len) {
                j += 1;
                continue;
            }
            if (raw_after_colon[j] == first) {
                if (first == '\'' and j + 1 < raw_after_colon.len and raw_after_colon[j + 1] == '\'') {
                    j += 1;
                    continue;
                }
                const end_abs = line_start + colon_offset_in_line + 1 + j + 1;
                return .{
                    .value = raw_after_colon[i + 1 .. j],
                    .quote = q,
                    .start = start_abs,
                    .end = end_abs,
                };
            }
        }
        // Unclosed quote fallback
        const end_abs = line_start + colon_offset_in_line + 1 + raw_after_colon.len;
        return .{
            .value = raw_after_colon[i + 1 ..],
            .quote = q,
            .start = start_abs,
            .end = end_abs,
        };
    }

    // Unquoted scalar: read until unescaped '#' preceded by whitespace or end of line.
    var end_rel: usize = i;
    while (end_rel < raw_after_colon.len) : (end_rel += 1) {
        if (raw_after_colon[end_rel] == '#' and (end_rel == 0 or raw_after_colon[end_rel - 1] == ' ' or raw_after_colon[end_rel - 1] == '\t')) {
            break;
        }
    }
    var trimmed_end = end_rel;
    while (trimmed_end > i and (raw_after_colon[trimmed_end - 1] == ' ' or raw_after_colon[trimmed_end - 1] == '\t')) {
        trimmed_end -= 1;
    }

    return .{
        .value = raw_after_colon[i..trimmed_end],
        .quote = .none,
        .start = line_start + colon_offset_in_line + 1 + i,
        .end = line_start + colon_offset_in_line + 1 + trimmed_end,
    };
}

fn unquoteSimple(raw: []const u8) []const u8 {
    var s = std.mem.trim(u8, raw, " \t\r\n");
    if (s.len >= 2 and ((s[0] == '\'' and s[s.len - 1] == '\'') or (s[0] == '"' and s[s.len - 1] == '"'))) {
        return s[1 .. s.len - 1];
    }
    // Strip trailing inline comment if unquoted
    if (std.mem.find(u8, s, " #")) |idx| {
        s = std.mem.trim(u8, s[0..idx], " \t");
    }
    return s;
}

fn splitKeyValue(line_trimmed: []const u8) ?struct { key: []const u8, colon_idx_in_trimmed: usize, after_colon: []const u8 } {
    if (line_trimmed.len == 0 or line_trimmed[0] == '#' or line_trimmed[0] == '-') return null;
    const colon = std.mem.findScalar(u8, line_trimmed, ':') orelse return null;
    if (colon + 1 < line_trimmed.len and line_trimmed[colon + 1] != ' ' and line_trimmed[colon + 1] != '\t' and line_trimmed[colon + 1] != '#') {
        // Not a YAML mapping key:value (e.g. URL without space after colon)
        return null;
    }
    const key = std.mem.trim(u8, line_trimmed[0..colon], " \t'\"");
    if (key.len == 0) return null;
    const after = if (colon + 1 < line_trimmed.len) line_trimmed[colon + 1 ..] else "";
    return .{
        .key = key,
        .colon_idx_in_trimmed = colon,
        .after_colon = after,
    };
}

pub fn parse(allocator: Allocator, text: []const u8) Allocator.Error!Pubspec {
    var pubspec: Pubspec = .{
        .workspaces = &.{},
        .dependencies = &.{},
    };
    errdefer {
        if (pubspec.name) |n| allocator.free(n);
        if (pubspec.sdk_constraint) |s| allocator.free(s);
    }

    var workspaces_list: std.ArrayList([]const u8) = .empty;
    errdefer {
        for (workspaces_list.items) |w| allocator.free(w);
        workspaces_list.deinit(allocator);
    }

    var deps_list: std.ArrayList(Dependency) = .empty;
    errdefer {
        for (deps_list.items) |d| {
            allocator.free(d.name);
            allocator.free(d.raw_constraint);
            if (d.hosted_url) |u| allocator.free(u);
        }
        deps_list.deinit(allocator);
    }

    var section: SectionKind = .none;
    var dep_block_indent: ?usize = null;
    var active_dep_idx: ?usize = null;
    var active_dep_indent: usize = 0;
    var in_hosted_map = false;
    var hosted_map_indent: usize = 0;

    var pos: usize = 0;
    var line_num: usize = 0;
    while (pos < text.len) {
        line_num += 1;
        const line_start = pos;
        const nl_rel = std.mem.findScalar(u8, text[pos..], '\n');
        const line_end_raw = if (nl_rel) |rel| pos + rel else text.len;
        pos = if (nl_rel) |rel| pos + rel + 1 else text.len;

        const line_no_cr = if (line_end_raw > line_start and text[line_end_raw - 1] == '\r')
            text[line_start .. line_end_raw - 1]
        else
            text[line_start..line_end_raw];

        const indent = countIndent(line_no_cr);
        const trimmed = std.mem.trim(u8, line_no_cr, " \t");
        if (trimmed.len == 0 or trimmed[0] == '#') continue;

        // Check if indentation returned to top-level (0)
        if (indent == 0) {
            section = .none;
            dep_block_indent = null;
            active_dep_idx = null;
            in_hosted_map = false;

            if (splitKeyValue(trimmed)) |kv| {
                const scalar = parseScalarSpan(line_start, kv.after_colon, indent + kv.colon_idx_in_trimmed);
                if (std.mem.eql(u8, kv.key, "name") and scalar.value.len > 0) {
                    if (pubspec.name) |old| allocator.free(old);
                    pubspec.name = try allocator.dupe(u8, scalar.value);
                } else if (std.mem.eql(u8, kv.key, "environment")) {
                    section = .environment;
                } else if (std.mem.eql(u8, kv.key, "workspace")) {
                    section = .workspace;
                } else if (std.mem.eql(u8, kv.key, "dependencies")) {
                    section = .dep_prod;
                } else if (std.mem.eql(u8, kv.key, "dev_dependencies")) {
                    section = .dep_dev;
                } else if (std.mem.eql(u8, kv.key, "dependency_overrides")) {
                    section = .dep_overrides;
                }
            }
            continue;
        }

        switch (section) {
            .none => {},
            .environment => {
                if (splitKeyValue(trimmed)) |kv| {
                    const scalar = parseScalarSpan(line_start, kv.after_colon, indent + kv.colon_idx_in_trimmed);
                    if (std.mem.eql(u8, kv.key, "sdk") and scalar.value.len > 0) {
                        if (pubspec.sdk_constraint) |old| allocator.free(old);
                        pubspec.sdk_constraint = try allocator.dupe(u8, scalar.value);
                    } else if (std.mem.eql(u8, kv.key, "flutter")) {
                        pubspec.is_flutter = true;
                    }
                }
            },
            .workspace => {
                if (trimmed[0] == '-') {
                    const item_raw = std.mem.trim(u8, trimmed[1..], " \t");
                    const item = unquoteSimple(item_raw);
                    if (item.len > 0) {
                        try workspaces_list.append(allocator, try allocator.dupe(u8, item));
                    }
                }
            },
            .dep_prod, .dep_dev, .dep_overrides => {
                const dep_section: DepSection = switch (section) {
                    .dep_prod => .prod,
                    .dep_dev => .dev,
                    .dep_overrides => .overrides,
                    else => unreachable,
                };

                if (dep_block_indent == null) {
                    dep_block_indent = indent;
                }

                // Inside a nested map of an active dependency
                if (active_dep_idx != null and indent > active_dep_indent) {
                    const dep = &deps_list.items[active_dep_idx.?];
                    if (in_hosted_map and indent <= hosted_map_indent) {
                        in_hosted_map = false;
                    }
                    if (splitKeyValue(trimmed)) |kv| {
                        const scalar = parseScalarSpan(line_start, kv.after_colon, indent + kv.colon_idx_in_trimmed);
                        if (in_hosted_map and std.mem.eql(u8, kv.key, "url") and scalar.value.len > 0) {
                            if (dep.hosted_url) |old| allocator.free(old);
                            dep.hosted_url = try allocator.dupe(u8, scalar.value);
                        } else if (std.mem.eql(u8, kv.key, "sdk")) {
                            dep.source = .sdk;
                            if (std.mem.eql(u8, scalar.value, "flutter")) pubspec.is_flutter = true;
                        } else if (std.mem.eql(u8, kv.key, "path")) {
                            dep.source = .path;
                        } else if (std.mem.eql(u8, kv.key, "git")) {
                            dep.source = .git;
                        } else if (std.mem.eql(u8, kv.key, "hosted")) {
                            dep.source = .hosted;
                            if (scalar.value.len > 0) {
                                if (dep.hosted_url) |old| allocator.free(old);
                                dep.hosted_url = try allocator.dupe(u8, scalar.value);
                            } else {
                                in_hosted_map = true;
                                hosted_map_indent = indent;
                            }
                        } else if (std.mem.eql(u8, kv.key, "version")) {
                            allocator.free(dep.raw_constraint);
                            dep.raw_constraint = try allocator.dupe(u8, scalar.value);
                            dep.quote = scalar.quote;
                            dep.value_start = scalar.start;
                            dep.value_end = scalar.end;
                        }
                    }
                    continue;
                }

                // New dependency entry at dep_block_indent
                active_dep_idx = null;
                in_hosted_map = false;
                if (indent == dep_block_indent.?) {
                    if (splitKeyValue(trimmed)) |kv| {
                        const scalar = parseScalarSpan(line_start, kv.after_colon, indent + kv.colon_idx_in_trimmed);
                        var source: DepSource = .hosted;
                        var raw_constraint: []const u8 = scalar.value;

                        // Handle inline YAML flow map like `{ sdk: flutter }` or `{ path: ../pkg }`
                        if (scalar.quote == .none and scalar.value.len > 0 and scalar.value[0] == '{') {
                            if (std.mem.find(u8, scalar.value, "sdk:") != null) {
                                source = .sdk;
                                if (std.mem.find(u8, scalar.value, "flutter") != null) pubspec.is_flutter = true;
                            } else if (std.mem.find(u8, scalar.value, "path:") != null) {
                                source = .path;
                            } else if (std.mem.find(u8, scalar.value, "git:") != null) {
                                source = .git;
                            }
                            raw_constraint = "";
                        }

                        if (std.mem.eql(u8, kv.key, "flutter") or std.mem.eql(u8, kv.key, "flutter_test") or std.mem.eql(u8, kv.key, "flutter_localizations")) {
                            // Likely an SDK dep, wait for nested `sdk: flutter` if map
                        }

                        try deps_list.append(allocator, .{
                            .name = try allocator.dupe(u8, kv.key),
                            .section = dep_section,
                            .source = source,
                            .raw_constraint = try allocator.dupe(u8, raw_constraint),
                            .quote = scalar.quote,
                            .value_start = scalar.start,
                            .value_end = scalar.end,
                            .hosted_url = null,
                            .line_number = line_num,
                        });

                        // If value after colon is empty (not a string), subsequent deeper lines belong to this dep map.
                        if (scalar.value.len == 0 and scalar.quote == .none) {
                            active_dep_idx = deps_list.items.len - 1;
                            active_dep_indent = indent;
                        }
                    }
                }
            },
        }
    }

    pubspec.workspaces = try workspaces_list.toOwnedSlice(allocator);
    pubspec.dependencies = try deps_list.toOwnedSlice(allocator);
    return pubspec;
}

fn needsYamlQuotes(val: []const u8) bool {
    if (val.len == 0) return false;
    for (val) |c| {
        switch (c) {
            ' ', '\t', '<', '>', '=', '*', '&', '!', '|', '{', '}', '[', ']', ',', '#', ':', '@', '`' => return true,
            else => {},
        }
    }
    return false;
}

pub fn applyUpgrades(allocator: Allocator, original_text: []const u8, edits_in: []const UpgradeEdit) Allocator.Error![]u8 {
    if (edits_in.len == 0) return allocator.dupe(u8, original_text);

    const edits = try allocator.dupe(UpgradeEdit, edits_in);
    defer allocator.free(edits);

    std.mem.sort(UpgradeEdit, edits, {}, struct {
        fn lessThan(_: void, a: UpgradeEdit, b: UpgradeEdit) bool {
            return a.value_start < b.value_start;
        }
    }.lessThan);

    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);

    var cursor: usize = 0;
    for (edits) |edit| {
        if (edit.value_start < cursor or edit.value_end > original_text.len) continue;
        try out.appendSlice(allocator, original_text[cursor..edit.value_start]);

        // If the original was empty (e.g. `foo:`), ensure a space after `:`
        if (edit.value_start == edit.value_end and edit.value_start > 0 and original_text[edit.value_start - 1] == ':') {
            try out.append(allocator, ' ');
        }

        switch (edit.quote) {
            .single => {
                try out.append(allocator, '\'');
                try out.appendSlice(allocator, edit.new_value);
                try out.append(allocator, '\'');
            },
            .double => {
                try out.append(allocator, '"');
                try out.appendSlice(allocator, edit.new_value);
                try out.append(allocator, '"');
            },
            .none => {
                if (needsYamlQuotes(edit.new_value)) {
                    try out.append(allocator, '"');
                    try out.appendSlice(allocator, edit.new_value);
                    try out.append(allocator, '"');
                } else {
                    try out.appendSlice(allocator, edit.new_value);
                }
            },
        }
        cursor = edit.value_end;
    }

    try out.appendSlice(allocator, original_text[cursor..]);
    return out.toOwnedSlice(allocator);
}

test "pubspec parse and surgical applyUpgrades" {
    const alloc = std.testing.allocator;
    const sample =
        \\name: my_flutter_app
        \\# Top-level comment
        \\environment:
        \\  sdk: ^3.5.0
        \\  flutter: ">=3.22.0"
        \\
        \\dependencies:
        \\  flutter:
        \\    sdk: flutter
        \\  http: ^1.1.0 # networking
        \\  dio: '>=5.0.0 <6.0.0'
        \\  local_pkg:
        \\    path: ../local_pkg
        \\  corp_pkg:
        \\    hosted: https://pub.corp.example
        \\    version: ^1.0.0
        \\
        \\dev_dependencies:
        \\  test: ^1.24.0
        \\
        \\dependency_overrides:
        \\  meta: 1.11.0
        \\
        \\workspace:
        \\  - packages/core
        \\  - packages/app
        \\
    ;

    const ps = try parse(alloc, sample);
    defer ps.deinit(alloc);

    try std.testing.expectEqualStrings("my_flutter_app", ps.name.?);
    try std.testing.expectEqualStrings("^3.5.0", ps.sdk_constraint.?);
    try std.testing.expect(ps.is_flutter);
    try std.testing.expectEqual(@as(usize, 2), ps.workspaces.len);
    try std.testing.expectEqualStrings("packages/core", ps.workspaces[0]);
    try std.testing.expectEqual(@as(usize, 7), ps.dependencies.len);

    // flutter -> sdk
    try std.testing.expectEqualStrings("flutter", ps.dependencies[0].name);
    try std.testing.expectEqual(DepSource.sdk, ps.dependencies[0].source);

    // http -> hosted
    try std.testing.expectEqualStrings("http", ps.dependencies[1].name);
    try std.testing.expectEqualStrings("^1.1.0", ps.dependencies[1].raw_constraint);

    // corp_pkg -> custom hosted URL + version span
    try std.testing.expectEqualStrings("corp_pkg", ps.dependencies[4].name);
    try std.testing.expectEqualStrings("https://pub.corp.example", ps.dependencies[4].hosted_url.?);
    try std.testing.expectEqualStrings("^1.0.0", ps.dependencies[4].raw_constraint);

    const edits = [_]UpgradeEdit{
        .{
            .value_start = ps.dependencies[1].value_start,
            .value_end = ps.dependencies[1].value_end,
            .quote = ps.dependencies[1].quote,
            .new_value = "^1.3.0",
        },
        .{
            .value_start = ps.dependencies[2].value_start,
            .value_end = ps.dependencies[2].value_end,
            .quote = ps.dependencies[2].quote,
            .new_value = "^5.7.0",
        },
        .{
            .value_start = ps.dependencies[4].value_start,
            .value_end = ps.dependencies[4].value_end,
            .quote = ps.dependencies[4].quote,
            .new_value = "^2.0.0",
        },
    };

    const updated = try applyUpgrades(alloc, sample, &edits);
    defer alloc.free(updated);

    try std.testing.expect(std.mem.find(u8, updated, "http: ^1.3.0 # networking") != null);
    try std.testing.expect(std.mem.find(u8, updated, "dio: '^5.7.0'") != null);
    try std.testing.expect(std.mem.find(u8, updated, "version: ^2.0.0") != null);
    try std.testing.expect(std.mem.find(u8, updated, "# Top-level comment") != null);
}
