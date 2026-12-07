const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Target = enum {
    latest,
    newest,
    greatest,
    minor,
    patch,
    semver,

    pub fn fromString(s: []const u8) ?Target {
        if (std.mem.eql(u8, s, "latest")) return .latest;
        if (std.mem.eql(u8, s, "newest")) return .newest;
        if (std.mem.eql(u8, s, "greatest")) return .greatest;
        if (std.mem.eql(u8, s, "minor")) return .minor;
        if (std.mem.eql(u8, s, "patch")) return .patch;
        if (std.mem.eql(u8, s, "semver")) return .semver;
        return null;
    }
};

pub const UpgradeLevel = enum {
    none,
    patch,
    minor,
    major,
    major_zero,
};

pub const Version = struct {
    major: u64,
    minor: u64,
    patch: u64,
    pre: ?[]const u8 = null,
    build: ?[]const u8 = null,

    pub const ParseError = error{
        InvalidVersion,
        Overflow,
    };

    pub fn parse(text: []const u8) ParseError!Version {
        return parseInternal(text, false);
    }

    pub fn parseLenient(text: []const u8) ParseError!Version {
        return parseInternal(text, true);
    }

    fn parseInternal(raw: []const u8, lenient: bool) ParseError!Version {
        const text = std.mem.trim(u8, raw, " \t\r\n");
        if (text.len == 0) return error.InvalidVersion;

        const extra_index = std.mem.findAny(u8, text, "-+");
        const core = text[0..(extra_index orelse text.len)];

        var it = std.mem.splitScalar(u8, core, '.');
        const major_str = it.first();
        const major = try parseNum(major_str);

        const minor_opt = it.next();
        const minor: u64 = if (minor_opt) |ms|
            try parseNum(ms)
        else if (lenient)
            0
        else
            return error.InvalidVersion;

        const patch_opt = it.next();
        const patch: u64 = if (patch_opt) |ps|
            try parseNum(ps)
        else if (lenient)
            0
        else
            return error.InvalidVersion;

        if (it.next() != null) return error.InvalidVersion;

        var ver = Version{
            .major = major,
            .minor = minor,
            .patch = patch,
        };

        if (extra_index == null) return ver;

        const extra = text[extra_index.?..];
        if (extra[0] == '-') {
            const build_index = std.mem.findScalar(u8, extra, '+');
            ver.pre = extra[1..(build_index orelse extra.len)];
            if (build_index) |idx| ver.build = extra[(idx + 1)..];
        } else {
            ver.build = extra[1..];
        }

        if (ver.pre) |pre| {
            if (pre.len == 0) return error.InvalidVersion;
            var pre_it = std.mem.splitScalar(u8, pre, '.');
            while (pre_it.next()) |id| {
                if (id.len == 0) return error.InvalidVersion;
                for (id) |c| {
                    if (!std.ascii.isAlphanumeric(c) and c != '-') return error.InvalidVersion;
                }
                const is_num = for (id) |c| {
                    if (!std.ascii.isDigit(c)) break false;
                } else true;
                if (is_num) _ = try parseNum(id);
            }
        }

        if (ver.build) |build| {
            if (build.len == 0) return error.InvalidVersion;
            var build_it = std.mem.splitScalar(u8, build, '.');
            while (build_it.next()) |id| {
                if (id.len == 0) return error.InvalidVersion;
                for (id) |c| {
                    if (!std.ascii.isAlphanumeric(c) and c != '-') return error.InvalidVersion;
                }
            }
        }

        return ver;
    }

    fn parseNum(text: []const u8) ParseError!u64 {
        if (text.len == 0) return error.InvalidVersion;
        if (text.len > 1 and text[0] == '0') return error.InvalidVersion;
        return std.fmt.parseUnsigned(u64, text, 10) catch |err| switch (err) {
            error.InvalidCharacter => return error.InvalidVersion,
            error.Overflow => return error.Overflow,
        };
    }

    pub fn isPrerelease(self: Version) bool {
        return self.pre != null;
    }

    pub fn sameCore(self: Version, other: Version) bool {
        return self.major == other.major and self.minor == other.minor and self.patch == other.patch;
    }

    pub fn order(lhs: Version, rhs: Version) std.math.Order {
        if (lhs.major < rhs.major) return .lt;
        if (lhs.major > rhs.major) return .gt;
        if (lhs.minor < rhs.minor) return .lt;
        if (lhs.minor > rhs.minor) return .gt;
        if (lhs.patch < rhs.patch) return .lt;
        if (lhs.patch > rhs.patch) return .gt;

        if (lhs.pre != null and rhs.pre == null) return .lt;
        if (lhs.pre == null and rhs.pre == null) return .eq;
        if (lhs.pre == null and rhs.pre != null) return .gt;

        var lhs_pre_it = std.mem.splitScalar(u8, lhs.pre.?, '.');
        var rhs_pre_it = std.mem.splitScalar(u8, rhs.pre.?, '.');
        while (true) {
            const next_lid = lhs_pre_it.next();
            const next_rid = rhs_pre_it.next();

            if (next_lid == null and next_rid != null) return .lt;
            if (next_lid == null and next_rid == null) return .eq;
            if (next_lid != null and next_rid == null) return .gt;

            const lid = next_lid.?;
            const rid = next_rid.?;

            const lnum: ?u64 = std.fmt.parseUnsigned(u64, lid, 10) catch null;
            const rnum: ?u64 = std.fmt.parseUnsigned(u64, rid, 10) catch null;

            if (lnum != null and rnum == null) return .lt;
            if (lnum == null and rnum != null) return .gt;

            if (lnum != null and rnum != null) {
                if (lnum.? < rnum.?) return .lt;
                if (lnum.? > rnum.?) return .gt;
            } else {
                const ord = std.mem.order(u8, lid, rid);
                if (ord != .eq) return ord;
            }
        }
    }

    pub fn format(self: Version, w: *std.Io.Writer) std.Io.Writer.Error!void {
        try w.print("{d}.{d}.{d}", .{ self.major, self.minor, self.patch });
        if (self.pre) |pre| try w.print("-{s}", .{pre});
        if (self.build) |build| try w.print("+{s}", .{build});
    }

    pub fn formatAlloc(self: Version, allocator: Allocator) Allocator.Error![]u8 {
        return std.fmt.allocPrint(allocator, "{f}", .{self});
    }
};

pub fn classifyUpgrade(from: Version, to: Version) UpgradeLevel {
    if (to.order(from) != .gt) return .none;
    if (to.major > from.major) return .major;
    if (from.major == 0) return .major_zero;
    if (to.minor > from.minor) return .minor;
    return .patch;
}

pub fn targetAllowsUpgrade(from: Version, to: Version, target: Target) bool {
    if (to.order(from) != .gt) return false;
    return switch (target) {
        .latest, .newest, .greatest, .semver => true,
        .minor => to.major == from.major,
        .patch => to.major == from.major and to.minor == from.minor,
    };
}

pub const Op = enum {
    eq,
    lt,
    lte,
    gt,
    gte,

    pub fn symbol(self: Op) []const u8 {
        return switch (self) {
            .eq => "",
            .lt => "<",
            .lte => "<=",
            .gt => ">",
            .gte => ">=",
        };
    }
};

pub const Comparator = struct {
    op: Op,
    ver: Version,

    pub fn matches(self: Comparator, v: Version) bool {
        const ord = v.order(self.ver);
        return switch (self.op) {
            .eq => ord == .eq,
            .lt => ord == .lt,
            .lte => ord == .lt or ord == .eq,
            .gt => ord == .gt,
            .gte => ord == .gt or ord == .eq,
        };
    }
};

pub const ConstraintKind = enum {
    any,
    exact,
    caret,
    range,
};

pub const Constraint = struct {
    kind: ConstraintKind,
    comparators: []Comparator,
    base_ver: ?Version,
    upper_cmp: ?Comparator,
    lower_op: ?Op,

    pub const ParseError = error{
        InvalidConstraint,
        InvalidVersion,
        Overflow,
        OutOfMemory,
    };

    pub fn deinit(self: Constraint, allocator: Allocator) void {
        if (self.comparators.len > 0) {
            allocator.free(self.comparators);
        }
    }

    pub fn parse(allocator: Allocator, raw: []const u8) ParseError!Constraint {
        const trimmed = std.mem.trim(u8, raw, " \t\r\n");
        if (trimmed.len == 0 or std.mem.eql(u8, trimmed, "any")) {
            return .{
                .kind = .any,
                .comparators = &.{},
                .base_ver = null,
                .upper_cmp = null,
                .lower_op = null,
            };
        }

        if (trimmed[0] == '^') {
            const ver_str = std.mem.trim(u8, trimmed[1..], " \t");
            const ver = try Version.parseLenient(ver_str);
            const upper: Version = if (ver.major > 0)
                .{ .major = ver.major + 1, .minor = 0, .patch = 0 }
            else if (ver.minor > 0)
                .{ .major = 0, .minor = ver.minor + 1, .patch = 0 }
            else
                .{ .major = 0, .minor = 0, .patch = ver.patch + 1 };

            const cmps = try allocator.alloc(Comparator, 2);
            cmps[0] = .{ .op = .gte, .ver = ver };
            cmps[1] = .{ .op = .lt, .ver = upper };
            return .{
                .kind = .caret,
                .comparators = cmps,
                .base_ver = ver,
                .upper_cmp = cmps[1],
                .lower_op = .gte,
            };
        }

        // Parse space-separated comparators, also tolerating space between operator and version.
        var list: std.ArrayList(Comparator) = .empty;
        errdefer list.deinit(allocator);

        var i: usize = 0;
        while (i < trimmed.len) {
            while (i < trimmed.len and (trimmed[i] == ' ' or trimmed[i] == '\t')) : (i += 1) {}
            if (i >= trimmed.len) break;

            var op: Op = .eq;
            if (i + 1 < trimmed.len and trimmed[i] == '>' and trimmed[i + 1] == '=') {
                op = .gte;
                i += 2;
            } else if (i + 1 < trimmed.len and trimmed[i] == '<' and trimmed[i + 1] == '=') {
                op = .lte;
                i += 2;
            } else if (trimmed[i] == '>') {
                op = .gt;
                i += 1;
            } else if (trimmed[i] == '<') {
                op = .lt;
                i += 1;
            } else if (trimmed[i] == '=') {
                op = .eq;
                i += 1;
            }

            while (i < trimmed.len and (trimmed[i] == ' ' or trimmed[i] == '\t')) : (i += 1) {}
            if (i >= trimmed.len) return error.InvalidConstraint;

            const start = i;
            while (i < trimmed.len and trimmed[i] != ' ' and trimmed[i] != '\t') : (i += 1) {}
            const token = trimmed[start..i];
            const ver = try Version.parseLenient(token);
            try list.append(allocator, .{ .op = op, .ver = ver });
        }

        if (list.items.len == 0) return error.InvalidConstraint;

        if (list.items.len == 1 and list.items[0].op == .eq) {
            const v = list.items[0].ver;
            return .{
                .kind = .exact,
                .comparators = try list.toOwnedSlice(allocator),
                .base_ver = v,
                .upper_cmp = null,
                .lower_op = .eq,
            };
        }

        var base_ver: ?Version = null;
        var lower_op: ?Op = null;
        var upper_cmp: ?Comparator = null;
        for (list.items) |cmp| {
            switch (cmp.op) {
                .gte, .gt, .eq => {
                    if (base_ver == null) {
                        base_ver = cmp.ver;
                        lower_op = cmp.op;
                    }
                },
                .lt, .lte => {
                    upper_cmp = cmp;
                },
            }
        }

        return .{
            .kind = .range,
            .comparators = try list.toOwnedSlice(allocator),
            .base_ver = base_ver,
            .upper_cmp = upper_cmp,
            .lower_op = lower_op,
        };
    }

    pub fn baseVersion(self: Constraint) ?Version {
        return self.base_ver;
    }

    pub fn isPrerelease(self: Constraint) bool {
        if (self.base_ver) |bv| {
            if (bv.isPrerelease()) return true;
        }
        for (self.comparators) |c| {
            if (c.ver.isPrerelease()) return true;
        }
        return false;
    }

    pub fn satisfies(self: Constraint, v: Version) bool {
        return self.satisfiesWithPre(v, false);
    }

    pub fn satisfiesWithPre(self: Constraint, v: Version, allow_unmatched_pre: bool) bool {
        if (self.kind == .any) {
            return allow_unmatched_pre or !v.isPrerelease();
        }
        for (self.comparators) |cmp| {
            if (!cmp.matches(v)) return false;
        }
        if (v.isPrerelease() and !allow_unmatched_pre) {
            var matched_tuple = false;
            for (self.comparators) |cmp| {
                if (cmp.ver.isPrerelease() and cmp.ver.sameCore(v)) {
                    matched_tuple = true;
                    break;
                }
            }
            if (!matched_tuple) return false;
        }
        return true;
    }

    /// Checks whether there exists any version that could satisfy both constraints.
    /// Used for SDK compatibility checks between project `environment.sdk` and package `environment.sdk`.
    pub fn intersects(self: Constraint, other: Constraint) bool {
        if (self.kind == .any or other.kind == .any) return true;

        var test_points: [16]Version = undefined;
        var count: usize = 0;

        for (self.comparators) |c| {
            if (count < test_points.len) {
                test_points[count] = c.ver;
                count += 1;
            }
            if (c.op == .gt and count < test_points.len) {
                test_points[count] = .{ .major = c.ver.major, .minor = c.ver.minor, .patch = c.ver.patch + 1 };
                count += 1;
            }
        }
        for (other.comparators) |c| {
            if (count < test_points.len) {
                test_points[count] = c.ver;
                count += 1;
            }
            if (c.op == .gt and count < test_points.len) {
                test_points[count] = .{ .major = c.ver.major, .minor = c.ver.minor, .patch = c.ver.patch + 1 };
                count += 1;
            }
        }

        for (test_points[0..count]) |pt| {
            if (self.satisfiesWithPre(pt, true) and other.satisfiesWithPre(pt, true)) {
                return true;
            }
        }
        return false;
    }
};

pub fn rewriteConstraint(
    allocator: Allocator,
    original_raw: []const u8,
    constraint: Constraint,
    new_version: Version,
    target: Target,
    remove_range: bool,
) Allocator.Error![]u8 {
    if (constraint.kind == .any) {
        const trimmed = std.mem.trim(u8, original_raw, " \t\r\n");
        if (trimmed.len == 0) return allocator.dupe(u8, "");
        return allocator.dupe(u8, "any");
    }

    if (remove_range) {
        return new_version.formatAlloc(allocator);
    }

    switch (constraint.kind) {
        .any => unreachable,
        .exact => return new_version.formatAlloc(allocator),
        .caret => return std.fmt.allocPrint(allocator, "^{f}", .{new_version}),
        .range => {
            if (target == .semver) {
                if (constraint.upper_cmp) |uc| {
                    if (uc.matches(new_version)) {
                        if (constraint.lower_op) |lop| {
                            return std.fmt.allocPrint(
                                allocator,
                                "{s}{f} {s}{f}",
                                .{ lop.symbol(), new_version, uc.op.symbol(), uc.ver },
                            );
                        }
                        return std.fmt.allocPrint(allocator, "{s}{f}", .{ uc.op.symbol(), uc.ver });
                    }
                }
            }

            if (constraint.upper_cmp == null) {
                if (constraint.lower_op) |lop| {
                    return std.fmt.allocPrint(allocator, "{s}{f}", .{ lop.symbol(), new_version });
                }
            }

            return std.fmt.allocPrint(allocator, "^{f}", .{new_version});
        },
    }
}

test "Version.parse and order" {
    const v1 = try Version.parse("1.2.3");
    const v2 = try Version.parse("1.2.4");
    const v3 = try Version.parse("1.2.4-beta.1");
    const v4 = try Version.parse("1.2.4-beta.2+build.9");
    const v5 = try Version.parse("1.2.4-rc.1");

    try std.testing.expectEqual(std.math.Order.lt, v1.order(v2));
    try std.testing.expectEqual(std.math.Order.lt, v3.order(v4));
    try std.testing.expectEqual(std.math.Order.lt, v4.order(v5));
    try std.testing.expectEqual(std.math.Order.lt, v5.order(v2));
    try std.testing.expectFmt("1.2.4-beta.2+build.9", "{f}", .{v4});
}

test "Constraint caret and prerelease semantics" {
    const alloc = std.testing.allocator;

    const c1 = try Constraint.parse(alloc, "^1.2.3");
    defer c1.deinit(alloc);
    try std.testing.expect(c1.satisfies(try Version.parse("1.2.3")));
    try std.testing.expect(c1.satisfies(try Version.parse("1.9.0")));
    try std.testing.expect(!c1.satisfies(try Version.parse("2.0.0")));
    try std.testing.expect(!c1.satisfies(try Version.parse("2.0.0-alpha.1")));
    try std.testing.expect(!c1.satisfies(try Version.parse("1.2.2")));

    const c0 = try Constraint.parse(alloc, "^0.2.3");
    defer c0.deinit(alloc);
    try std.testing.expect(c0.satisfies(try Version.parse("0.2.9")));
    try std.testing.expect(!c0.satisfies(try Version.parse("0.3.0")));

    const c00 = try Constraint.parse(alloc, "^0.0.3");
    defer c00.deinit(alloc);
    try std.testing.expect(c00.satisfies(try Version.parse("0.0.3")));
    try std.testing.expect(!c00.satisfies(try Version.parse("0.0.4")));
}

test "Constraint intersection for SDK" {
    const alloc = std.testing.allocator;

    const proj_sdk = try Constraint.parse(alloc, "^3.4.0");
    defer proj_sdk.deinit(alloc);

    const compat_sdk = try Constraint.parse(alloc, ">=2.17.0 <4.0.0");
    defer compat_sdk.deinit(alloc);

    const incompat_sdk = try Constraint.parse(alloc, ">=2.12.0 <3.0.0");
    defer incompat_sdk.deinit(alloc);

    try std.testing.expect(proj_sdk.intersects(compat_sdk));
    try std.testing.expect(!proj_sdk.intersects(incompat_sdk));
}

test "rewriteConstraint preserves style and semver upper bound" {
    const alloc = std.testing.allocator;

    const c_caret = try Constraint.parse(alloc, "^1.2.0");
    defer c_caret.deinit(alloc);
    const out1 = try rewriteConstraint(alloc, "^1.2.0", c_caret, try Version.parse("2.1.0"), .latest, false);
    defer alloc.free(out1);
    try std.testing.expectEqualStrings("^2.1.0", out1);

    const c_range = try Constraint.parse(alloc, ">=1.2.0 <2.0.0");
    defer c_range.deinit(alloc);
    const out2 = try rewriteConstraint(alloc, ">=1.2.0 <2.0.0", c_range, try Version.parse("1.9.5"), .semver, false);
    defer alloc.free(out2);
    try std.testing.expectEqualStrings(">=1.9.5 <2.0.0", out2);

    const out3 = try rewriteConstraint(alloc, ">=1.2.0 <2.0.0", c_range, try Version.parse("2.3.0"), .latest, false);
    defer alloc.free(out3);
    try std.testing.expectEqualStrings("^2.3.0", out3);

    const out4 = try rewriteConstraint(alloc, "^1.2.0", c_caret, try Version.parse("2.1.0"), .latest, true);
    defer alloc.free(out4);
    try std.testing.expectEqualStrings("2.1.0", out4);
}
