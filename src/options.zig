const std = @import("std");
const Allocator = std.mem.Allocator;
const semver = @import("semver.zig");
const filter = @import("filter.zig");
const registry = @import("registry.zig");
const time_util = @import("time_util.zig");

pub const VERSION = "0.1.0";

pub const LogLevel = enum {
    silent,
    @"error",
    minimal,
    warn,
    info,
    verbose,

    pub fn fromString(s: []const u8) ?LogLevel {
        if (std.mem.eql(u8, s, "silent")) return .silent;
        if (std.mem.eql(u8, s, "error")) return .@"error";
        if (std.mem.eql(u8, s, "minimal")) return .minimal;
        if (std.mem.eql(u8, s, "warn")) return .warn;
        if (std.mem.eql(u8, s, "info")) return .info;
        if (std.mem.eql(u8, s, "verbose")) return .verbose;
        return null;
    }
};

pub const InstallMode = enum {
    prompt,
    always,
    never,

    pub fn fromString(s: []const u8) ?InstallMode {
        if (std.mem.eql(u8, s, "prompt")) return .prompt;
        if (std.mem.eql(u8, s, "always")) return .always;
        if (std.mem.eql(u8, s, "never")) return .never;
        return null;
    }
};

pub const InteractiveSelect = enum {
    auto,
    none,
    patch,
    minor,
    all,

    pub fn fromString(s: []const u8) ?InteractiveSelect {
        if (std.mem.eql(u8, s, "auto")) return .auto;
        if (std.mem.eql(u8, s, "none")) return .none;
        if (std.mem.eql(u8, s, "patch")) return .patch;
        if (std.mem.eql(u8, s, "minor")) return .minor;
        if (std.mem.eql(u8, s, "all")) return .all;
        return null;
    }
};

pub const FormatFlags = struct {
    group: bool = true,
    dep: bool = false,
    time: bool = false,
    repo: bool = false,
    homepage: bool = false,
    installed_version: bool = false,
    lines: bool = false,
    cooldown: bool = false,

    pub fn applyList(self: *FormatFlags, raw: []const u8) !void {
        var it = std.mem.tokenizeAny(u8, raw, ", \t");
        var replaced = false;
        while (it.next()) |tok| {
            if (std.mem.eql(u8, tok, "no-group")) {
                self.group = false;
                continue;
            }
            if (!replaced) {
                // Keep group default unless explicitly disabled or replaced?
                // Wait: in ncu `--format time` replaces the default `group`, while `--format no-group` disables it.
                // However, keeping `group` true when not explicitly set vs replacing:
                // In ncu README: "`group` is the only value included by default. Prefix it with 'no-' to remove it instead of replacing the entire list".
                // Actually let's match ncu: if user passes non-"no-" tokens without "group", reset group=false unless "group" is in the list.
                self.group = false;
                self.dep = false;
                self.time = false;
                self.repo = false;
                self.homepage = false;
                self.installed_version = false;
                self.lines = false;
                self.cooldown = false;
                replaced = true;
            }
            if (std.mem.eql(u8, tok, "group")) {
                self.group = true;
            } else if (std.mem.eql(u8, tok, "dep")) {
                self.dep = true;
            } else if (std.mem.eql(u8, tok, "time")) {
                self.time = true;
            } else if (std.mem.eql(u8, tok, "repo")) {
                self.repo = true;
            } else if (std.mem.eql(u8, tok, "homepage")) {
                self.homepage = true;
            } else if (std.mem.eql(u8, tok, "installedVersion")) {
                self.installed_version = true;
            } else if (std.mem.eql(u8, tok, "lines")) {
                self.lines = true;
            } else if (std.mem.eql(u8, tok, "cooldown")) {
                self.cooldown = true;
            } else {
                return error.InvalidOptionValue;
            }
        }
    }
};

pub const Options = struct {
    upgrade: bool = false,
    interactive: bool = false,
    interactive_select: InteractiveSelect = .auto,
    target: semver.Target = .latest,
    minimal: bool = false,
    pre: registry.PreMode = .auto,
    remove_range: bool = false,
    cooldown_secs: i64 = 0,
    cooldown_raw: ?[]const u8 = null,
    sdk_check: bool = false,
    deprecated: bool = true,
    registry: ?[]const u8 = null,
    concurrency: usize = 8,
    retry: usize = 3,
    format: FormatFlags = .{},
    color: ?bool = null,
    json_all: bool = false,
    json_deps: bool = false,
    json_upgraded: bool = false,
    error_level: u8 = 1,
    loglevel: LogLevel = .warn,
    package_file: ?[]const u8 = null,
    deep: bool = false,
    workspaces: bool = false,
    workspace_filters: std.ArrayList([]const u8) = .empty,
    root: bool = true,
    stdin: bool = false,
    cwd: ?[]const u8 = null,
    install: InstallMode = .prompt,
    doctor: bool = false,
    doctor_install: ?[]const u8 = null,
    doctor_test: ?[]const u8 = null,
    cache: bool = false,
    cache_file: ?[]const u8 = null,
    cache_expiration_mins: i64 = 10,
    cache_clear: bool = false,
    config_file_path: ?[]const u8 = null,
    config_file_name: ?[]const u8 = null,
    merge_config: bool = false,
    show_help: bool = false,
    show_version: bool = false,

    dep_sections: filter.DepSectionFlags = .{},
    filter_patterns: std.ArrayList([]const u8) = .empty,
    reject_patterns: std.ArrayList([]const u8) = .empty,
    filter_version_patterns: std.ArrayList([]const u8) = .empty,
    reject_version_patterns: std.ArrayList([]const u8) = .empty,

    // Keep track of heap-duped strings so deinit frees cleanly
    owned_strings: std.ArrayList([]const u8) = .empty,

    pub fn dupeOwned(self: *Options, allocator: Allocator, s: []const u8) Allocator.Error![]const u8 {
        const copy = try allocator.dupe(u8, s);
        errdefer allocator.free(copy);
        try self.owned_strings.append(allocator, copy);
        return copy;
    }

    pub fn deinit(self: *Options, allocator: Allocator) void {
        self.workspace_filters.deinit(allocator);
        self.filter_patterns.deinit(allocator);
        self.reject_patterns.deinit(allocator);
        self.filter_version_patterns.deinit(allocator);
        self.reject_version_patterns.deinit(allocator);
        for (self.owned_strings.items) |s| allocator.free(s);
        self.owned_strings.deinit(allocator);
    }

    pub fn isJsonOutput(self: *const Options) bool {
        return self.json_all or self.json_deps or self.json_upgraded;
    }

    pub fn applyDepString(self: *Options, raw: []const u8) !void {
        var flags: filter.DepSectionFlags = .{ .prod = false, .dev = false, .overrides = false };
        var any = false;
        var it = std.mem.tokenizeAny(u8, raw, ", \t");
        while (it.next()) |tok| {
            const sec = @import("pubspec.zig").DepSection.fromCliName(tok) orelse return error.InvalidOptionValue;
            any = true;
            switch (sec) {
                .prod => flags.prod = true,
                .dev => flags.dev = true,
                .overrides => flags.overrides = true,
            }
        }
        if (any) self.dep_sections = flags;
    }
};

pub const ParseResult = struct {
    err_msg: ?[]u8 = null,

    pub fn deinit(self: ParseResult, allocator: Allocator) void {
        if (self.err_msg) |m| allocator.free(m);
    }
};

fn takeValue(args: []const []const u8, idx: *usize, inline_val: ?[]const u8) ?[]const u8 {
    if (inline_val) |v| return v;
    if (idx.* + 1 < args.len) {
        idx.* += 1;
        return args[idx.*];
    }
    return null;
}

pub fn applyCliArgs(allocator: Allocator, args: []const []const u8, opts: *Options) !ParseResult {
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        const arg = args[i];
        if (arg.len == 0) continue;

        if (!std.mem.startsWith(u8, arg, "-") or std.mem.eql(u8, arg, "-")) {
            try opts.filter_patterns.append(allocator, try opts.dupeOwned(allocator, arg));
            continue;
        }

        if (std.mem.eql(u8, arg, "--")) {
            i += 1;
            while (i < args.len) : (i += 1) {
                try opts.filter_patterns.append(allocator, try opts.dupeOwned(allocator, args[i]));
            }
            break;
        }

        if (std.mem.startsWith(u8, arg, "--")) {
            const body = arg[2..];
            const eq_idx = std.mem.findScalar(u8, body, '=');
            const name = if (eq_idx) |e| body[0..e] else body;
            const inline_val = if (eq_idx) |e| body[e + 1 ..] else null;

            if (std.mem.eql(u8, name, "help")) {
                opts.show_help = true;
            } else if (std.mem.eql(u8, name, "version")) {
                opts.show_version = true;
            } else if (std.mem.eql(u8, name, "upgrade")) {
                opts.upgrade = true;
            } else if (std.mem.eql(u8, name, "no-upgrade")) {
                opts.upgrade = false;
            } else if (std.mem.eql(u8, name, "interactive")) {
                opts.interactive = true;
            } else if (std.mem.eql(u8, name, "no-interactive")) {
                opts.interactive = false;
            } else if (std.mem.eql(u8, name, "interactiveSelect")) {
                const v = takeValue(args, &i, inline_val) orelse return .{ .err_msg = try std.fmt.allocPrint(allocator, "Missing value for --{s}", .{name}) };
                opts.interactive_select = InteractiveSelect.fromString(v) orelse return .{ .err_msg = try std.fmt.allocPrint(allocator, "Invalid --interactiveSelect: {s}", .{v}) };
            } else if (std.mem.eql(u8, name, "target")) {
                const v = takeValue(args, &i, inline_val) orelse return .{ .err_msg = try std.fmt.allocPrint(allocator, "Missing value for --{s}", .{name}) };
                opts.target = semver.Target.fromString(v) orelse return .{ .err_msg = try std.fmt.allocPrint(allocator, "Invalid --target: {s}", .{v}) };
            } else if (std.mem.eql(u8, name, "filter")) {
                const v = takeValue(args, &i, inline_val) orelse return .{ .err_msg = try std.fmt.allocPrint(allocator, "Missing value for --{s}", .{name}) };
                try opts.filter_patterns.append(allocator, try opts.dupeOwned(allocator, v));
            } else if (std.mem.eql(u8, name, "reject")) {
                const v = takeValue(args, &i, inline_val) orelse return .{ .err_msg = try std.fmt.allocPrint(allocator, "Missing value for --{s}", .{name}) };
                try opts.reject_patterns.append(allocator, try opts.dupeOwned(allocator, v));
            } else if (std.mem.eql(u8, name, "filterVersion")) {
                const v = takeValue(args, &i, inline_val) orelse return .{ .err_msg = try std.fmt.allocPrint(allocator, "Missing value for --{s}", .{name}) };
                try opts.filter_version_patterns.append(allocator, try opts.dupeOwned(allocator, v));
            } else if (std.mem.eql(u8, name, "rejectVersion")) {
                const v = takeValue(args, &i, inline_val) orelse return .{ .err_msg = try std.fmt.allocPrint(allocator, "Missing value for --{s}", .{name}) };
                try opts.reject_version_patterns.append(allocator, try opts.dupeOwned(allocator, v));
            } else if (std.mem.eql(u8, name, "dep")) {
                const v = takeValue(args, &i, inline_val) orelse return .{ .err_msg = try std.fmt.allocPrint(allocator, "Missing value for --{s}", .{name}) };
                opts.applyDepString(v) catch return .{ .err_msg = try std.fmt.allocPrint(allocator, "Invalid --dep section: {s}", .{v}) };
            } else if (std.mem.eql(u8, name, "minimal")) {
                opts.minimal = true;
            } else if (std.mem.eql(u8, name, "no-minimal")) {
                opts.minimal = false;
            } else if (std.mem.eql(u8, name, "pre")) {
                if (inline_val) |v| {
                    if (std.mem.eql(u8, v, "0") or std.mem.eql(u8, v, "false")) {
                        opts.pre = .no;
                    } else if (std.mem.eql(u8, v, "1") or std.mem.eql(u8, v, "true")) {
                        opts.pre = .yes;
                    } else {
                        return .{ .err_msg = try std.fmt.allocPrint(allocator, "Invalid --pre value: {s}", .{v}) };
                    }
                } else if (i + 1 < args.len and (std.mem.eql(u8, args[i + 1], "0") or std.mem.eql(u8, args[i + 1], "1"))) {
                    i += 1;
                    opts.pre = if (std.mem.eql(u8, args[i], "1")) .yes else .no;
                } else {
                    opts.pre = .yes;
                }
            } else if (std.mem.eql(u8, name, "no-pre")) {
                opts.pre = .no;
            } else if (std.mem.eql(u8, name, "removeRange")) {
                opts.remove_range = true;
            } else if (std.mem.eql(u8, name, "no-removeRange")) {
                opts.remove_range = false;
            } else if (std.mem.eql(u8, name, "cooldown")) {
                const v = takeValue(args, &i, inline_val) orelse return .{ .err_msg = try std.fmt.allocPrint(allocator, "Missing value for --{s}", .{name}) };
                opts.cooldown_secs = time_util.parseCooldownSeconds(v) catch return .{ .err_msg = try std.fmt.allocPrint(allocator, "Invalid --cooldown: {s}", .{v}) };
                opts.cooldown_raw = try opts.dupeOwned(allocator, v);
            } else if (std.mem.eql(u8, name, "sdk") or std.mem.eql(u8, name, "enginesNode")) {
                opts.sdk_check = true;
            } else if (std.mem.eql(u8, name, "no-sdk") or std.mem.eql(u8, name, "no-enginesNode")) {
                opts.sdk_check = false;
            } else if (std.mem.eql(u8, name, "deprecated")) {
                opts.deprecated = true;
            } else if (std.mem.eql(u8, name, "no-deprecated")) {
                opts.deprecated = false;
            } else if (std.mem.eql(u8, name, "registry")) {
                const v = takeValue(args, &i, inline_val) orelse return .{ .err_msg = try std.fmt.allocPrint(allocator, "Missing value for --{s}", .{name}) };
                opts.registry = try opts.dupeOwned(allocator, v);
            } else if (std.mem.eql(u8, name, "concurrency")) {
                const v = takeValue(args, &i, inline_val) orelse return .{ .err_msg = try std.fmt.allocPrint(allocator, "Missing value for --{s}", .{name}) };
                opts.concurrency = std.fmt.parseInt(usize, v, 10) catch return .{ .err_msg = try std.fmt.allocPrint(allocator, "Invalid --concurrency: {s}", .{v}) };
            } else if (std.mem.eql(u8, name, "retry")) {
                const v = takeValue(args, &i, inline_val) orelse return .{ .err_msg = try std.fmt.allocPrint(allocator, "Missing value for --{s}", .{name}) };
                opts.retry = std.fmt.parseInt(usize, v, 10) catch return .{ .err_msg = try std.fmt.allocPrint(allocator, "Invalid --retry: {s}", .{v}) };
            } else if (std.mem.eql(u8, name, "format")) {
                const v = takeValue(args, &i, inline_val) orelse return .{ .err_msg = try std.fmt.allocPrint(allocator, "Missing value for --{s}", .{name}) };
                opts.format.applyList(v) catch return .{ .err_msg = try std.fmt.allocPrint(allocator, "Invalid --format option: {s}", .{v}) };
            } else if (std.mem.eql(u8, name, "color")) {
                opts.color = true;
            } else if (std.mem.eql(u8, name, "no-color")) {
                opts.color = false;
            } else if (std.mem.eql(u8, name, "jsonAll")) {
                opts.json_all = true;
            } else if (std.mem.eql(u8, name, "jsonDeps")) {
                opts.json_deps = true;
            } else if (std.mem.eql(u8, name, "jsonUpgraded")) {
                opts.json_upgraded = true;
            } else if (std.mem.eql(u8, name, "errorLevel")) {
                const v = takeValue(args, &i, inline_val) orelse return .{ .err_msg = try std.fmt.allocPrint(allocator, "Missing value for --{s}", .{name}) };
                const lvl = std.fmt.parseInt(u8, v, 10) catch return .{ .err_msg = try std.fmt.allocPrint(allocator, "Invalid --errorLevel: {s}", .{v}) };
                if (lvl != 1 and lvl != 2) return .{ .err_msg = try std.fmt.allocPrint(allocator, "--errorLevel must be 1 or 2, got {s}", .{v}) };
                opts.error_level = lvl;
            } else if (std.mem.eql(u8, name, "loglevel")) {
                const v = takeValue(args, &i, inline_val) orelse return .{ .err_msg = try std.fmt.allocPrint(allocator, "Missing value for --{s}", .{name}) };
                opts.loglevel = LogLevel.fromString(v) orelse return .{ .err_msg = try std.fmt.allocPrint(allocator, "Invalid --loglevel: {s}", .{v}) };
            } else if (std.mem.eql(u8, name, "silent")) {
                opts.loglevel = .silent;
            } else if (std.mem.eql(u8, name, "verbose")) {
                opts.loglevel = .verbose;
            } else if (std.mem.eql(u8, name, "packageFile")) {
                const v = takeValue(args, &i, inline_val) orelse return .{ .err_msg = try std.fmt.allocPrint(allocator, "Missing value for --{s}", .{name}) };
                opts.package_file = try opts.dupeOwned(allocator, v);
            } else if (std.mem.eql(u8, name, "deep")) {
                opts.deep = true;
            } else if (std.mem.eql(u8, name, "no-deep")) {
                opts.deep = false;
            } else if (std.mem.eql(u8, name, "workspaces")) {
                opts.workspaces = true;
            } else if (std.mem.eql(u8, name, "no-workspaces")) {
                opts.workspaces = false;
            } else if (std.mem.eql(u8, name, "workspace")) {
                const v = takeValue(args, &i, inline_val) orelse return .{ .err_msg = try std.fmt.allocPrint(allocator, "Missing value for --{s}", .{name}) };
                try opts.workspace_filters.append(allocator, try opts.dupeOwned(allocator, v));
            } else if (std.mem.eql(u8, name, "root")) {
                opts.root = true;
            } else if (std.mem.eql(u8, name, "no-root")) {
                opts.root = false;
            } else if (std.mem.eql(u8, name, "stdin")) {
                opts.stdin = true;
            } else if (std.mem.eql(u8, name, "cwd")) {
                const v = takeValue(args, &i, inline_val) orelse return .{ .err_msg = try std.fmt.allocPrint(allocator, "Missing value for --{s}", .{name}) };
                opts.cwd = try opts.dupeOwned(allocator, v);
            } else if (std.mem.eql(u8, name, "install")) {
                const v = takeValue(args, &i, inline_val) orelse return .{ .err_msg = try std.fmt.allocPrint(allocator, "Missing value for --{s}", .{name}) };
                opts.install = InstallMode.fromString(v) orelse return .{ .err_msg = try std.fmt.allocPrint(allocator, "Invalid --install: {s}", .{v}) };
            } else if (std.mem.eql(u8, name, "doctor")) {
                opts.doctor = true;
            } else if (std.mem.eql(u8, name, "no-doctor")) {
                opts.doctor = false;
            } else if (std.mem.eql(u8, name, "doctorInstall")) {
                const v = takeValue(args, &i, inline_val) orelse return .{ .err_msg = try std.fmt.allocPrint(allocator, "Missing value for --{s}", .{name}) };
                opts.doctor_install = try opts.dupeOwned(allocator, v);
            } else if (std.mem.eql(u8, name, "doctorTest")) {
                const v = takeValue(args, &i, inline_val) orelse return .{ .err_msg = try std.fmt.allocPrint(allocator, "Missing value for --{s}", .{name}) };
                opts.doctor_test = try opts.dupeOwned(allocator, v);
            } else if (std.mem.eql(u8, name, "cache")) {
                opts.cache = true;
            } else if (std.mem.eql(u8, name, "no-cache")) {
                opts.cache = false;
            } else if (std.mem.eql(u8, name, "cacheFile")) {
                const v = takeValue(args, &i, inline_val) orelse return .{ .err_msg = try std.fmt.allocPrint(allocator, "Missing value for --{s}", .{name}) };
                opts.cache_file = try opts.dupeOwned(allocator, v);
            } else if (std.mem.eql(u8, name, "cacheExpiration")) {
                const v = takeValue(args, &i, inline_val) orelse return .{ .err_msg = try std.fmt.allocPrint(allocator, "Missing value for --{s}", .{name}) };
                opts.cache_expiration_mins = std.fmt.parseInt(i64, v, 10) catch return .{ .err_msg = try std.fmt.allocPrint(allocator, "Invalid --cacheExpiration: {s}", .{v}) };
            } else if (std.mem.eql(u8, name, "cacheClear")) {
                opts.cache_clear = true;
            } else if (std.mem.eql(u8, name, "configFilePath")) {
                const v = takeValue(args, &i, inline_val) orelse return .{ .err_msg = try std.fmt.allocPrint(allocator, "Missing value for --{s}", .{name}) };
                opts.config_file_path = try opts.dupeOwned(allocator, v);
            } else if (std.mem.eql(u8, name, "configFileName")) {
                const v = takeValue(args, &i, inline_val) orelse return .{ .err_msg = try std.fmt.allocPrint(allocator, "Missing value for --{s}", .{name}) };
                opts.config_file_name = try opts.dupeOwned(allocator, v);
            } else if (std.mem.eql(u8, name, "mergeConfig")) {
                opts.merge_config = true;
            } else {
                return .{ .err_msg = try std.fmt.allocPrint(allocator, "Unknown option: --{s}", .{name}) };
            }
        } else {
            // Short flag(s): e.g. `-u`, `-du`, `-t minor`, `-tminor`
            const flags = arg[1..];
            var j: usize = 0;
            while (j < flags.len) : (j += 1) {
                const ch = flags[j];
                const rest: ?[]const u8 = if (j + 1 < flags.len and (ch == 't' or ch == 'f' or ch == 'x' or ch == 'c' or ch == 'r' or ch == 'e' or ch == 'l'))
                    flags[j + 1 ..]
                else
                    null;

                switch (ch) {
                    'h' => opts.show_help = true,
                    'v' => opts.show_version = true,
                    'u' => opts.upgrade = true,
                    'i' => opts.interactive = true,
                    'm' => opts.minimal = true,
                    's' => opts.loglevel = .silent,
                    'j' => opts.json_all = true,
                    'w' => opts.workspaces = true,
                    'd' => opts.doctor = true,
                    't' => {
                        const v = takeValue(args, &i, rest) orelse return .{ .err_msg = try allocator.dupe(u8, "Missing value for -t") };
                        opts.target = semver.Target.fromString(v) orelse return .{ .err_msg = try std.fmt.allocPrint(allocator, "Invalid -t target: {s}", .{v}) };
                        break;
                    },
                    'f' => {
                        const v = takeValue(args, &i, rest) orelse return .{ .err_msg = try allocator.dupe(u8, "Missing value for -f") };
                        try opts.filter_patterns.append(allocator, try opts.dupeOwned(allocator, v));
                        break;
                    },
                    'x' => {
                        const v = takeValue(args, &i, rest) orelse return .{ .err_msg = try allocator.dupe(u8, "Missing value for -x") };
                        try opts.reject_patterns.append(allocator, try opts.dupeOwned(allocator, v));
                        break;
                    },
                    'c' => {
                        const v = takeValue(args, &i, rest) orelse return .{ .err_msg = try allocator.dupe(u8, "Missing value for -c") };
                        opts.cooldown_secs = time_util.parseCooldownSeconds(v) catch return .{ .err_msg = try std.fmt.allocPrint(allocator, "Invalid -c cooldown: {s}", .{v}) };
                        opts.cooldown_raw = try opts.dupeOwned(allocator, v);
                        break;
                    },
                    'r' => {
                        const v = takeValue(args, &i, rest) orelse return .{ .err_msg = try allocator.dupe(u8, "Missing value for -r") };
                        opts.registry = try opts.dupeOwned(allocator, v);
                        break;
                    },
                    'e' => {
                        const v = takeValue(args, &i, rest) orelse return .{ .err_msg = try allocator.dupe(u8, "Missing value for -e") };
                        const lvl = std.fmt.parseInt(u8, v, 10) catch return .{ .err_msg = try std.fmt.allocPrint(allocator, "Invalid -e errorLevel: {s}", .{v}) };
                        if (lvl != 1 and lvl != 2) return .{ .err_msg = try std.fmt.allocPrint(allocator, "-e errorLevel must be 1 or 2, got {s}", .{v}) };
                        opts.error_level = lvl;
                        break;
                    },
                    'l' => {
                        const v = takeValue(args, &i, rest) orelse return .{ .err_msg = try allocator.dupe(u8, "Missing value for -l") };
                        opts.loglevel = LogLevel.fromString(v) orelse return .{ .err_msg = try std.fmt.allocPrint(allocator, "Invalid -l loglevel: {s}", .{v}) };
                        break;
                    },
                    else => return .{ .err_msg = try std.fmt.allocPrint(allocator, "Unknown option: -{c}", .{ch}) },
                }
            }
        }
    }

    // --interactive implies --upgrade unless json options are set (matching ncu).
    if (opts.interactive and !opts.isJsonOutput()) {
        opts.upgrade = true;
    }

    return .{};
}

pub const HELP_TEXT =
    \\pcu - Check pubspec.yaml for the latest Dart/Flutter package versions on pub.dev
    \\
    \\Usage:
    \\  pcu [options] [filter...]
    \\
    \\Options:
    \\  -u, --upgrade                   Overwrite pubspec.yaml with upgraded versions
    \\  -i, --interactive               Interactive mode to select upgrades (implies -u)
    \\      --interactiveSelect <mode>  Pre-selection in -i: auto, none, patch, minor, all (default: auto)
    \\  -t, --target <value>            Upgrade target: latest, newest, greatest, minor, patch, semver (default: latest)
    \\  -f, --filter <pattern>          Include packages matching glob/list (/regex/, *, !)
    \\  -x, --reject <pattern>          Exclude packages matching glob/list
    \\      --filterVersion <pattern>   Include packages whose current constraint matches pattern
    \\      --rejectVersion <pattern>   Exclude packages whose current constraint matches pattern
    \\      --dep <sections>            Dependency sections: prod, dev, overrides (default: prod,dev)
    \\  -m, --minimal                   Do not upgrade if latest already satisfies current constraint
    \\      --pre [0|1]                 Include prerelease versions (auto-enabled for newest/greatest/prerelease)
    \\      --removeRange               Remove version range operators (e.g. ^1.2.3 -> 1.2.3)
    \\  -c, --cooldown <period>         Minimum package age (e.g. 7, 7d, 12h, 30m)
    \\      --sdk                       Only suggest versions compatible with environment.sdk
    \\      --no-deprecated             Exclude discontinued pub.dev packages
    \\  -r, --registry <url>            Custom pub hosted registry URL (default: $PUB_HOSTED_URL or https://pub.dev)
    \\      --concurrency <n>           Max concurrent HTTP requests (default: 8)
    \\      --retry <n>                 Retry count for failed HTTP requests (default: 3)
    \\      --format <values>           Output format: group, no-group, dep, time, repo, homepage,
    \\                                  installedVersion, lines, cooldown (default: group)
    \\      --color / --no-color        Force or disable ANSI color output
    \\  -j, --jsonAll                   Output complete pubspec dependency structure as JSON
    \\      --jsonDeps                  Output dependency sections as JSON
    \\      --jsonUpgraded              Output only upgraded dependencies as JSON
    \\  -e, --errorLevel <1|2>          1: exit 0 unless error; 2: exit 1 if upgrades exist (default: 1)
    \\  -l, --loglevel <level>          silent, error, minimal, warn, info, verbose (default: warn)
    \\  -s, --silent                    Alias for --loglevel silent
    \\      --verbose                   Alias for --loglevel verbose
    \\      --packageFile <path>        Path to pubspec.yaml (default: ./pubspec.yaml)
    \\      --deep                      Recursively check all pubspec.yaml files in cwd
    \\  -w, --workspaces                Check Dart workspace members defined in root pubspec.yaml
    \\      --workspace <path>          Check specific workspace member(s)
    \\      --no-root                   Exclude root pubspec.yaml when using -w / --workspace
    \\      --stdin                     Read pubspec.yaml from stdin
    \\      --cwd <path>                Working directory for dart/flutter commands
    \\      --install <mode>            Auto-install after -u: prompt, always, never (default: prompt)
    \\  -d, --doctor                    Iteratively install & test upgrades to isolate breaking updates (requires -u)
    \\      --doctorInstall <cmd>       Custom install command for --doctor
    \\      --doctorTest <cmd>          Custom test command for --doctor
    \\      --cache                     Enable local disk cache (~/.pcu-cache.json)
    \\      --cacheFile <path>          Custom cache file path
    \\      --cacheExpiration <min>     Cache TTL in minutes (default: 10)
    \\      --cacheClear                Clear cache file before running
    \\      --configFilePath <dir>      Directory of .pcurc.json config file
    \\      --configFileName <name>     Custom config file name (default: .pcurc.json)
    \\  -h, --help                      Show this help message
    \\  -v, --version                   Show version
    \\
;

test "applyCliArgs parses short, combined, long, and positional args" {
    const alloc = std.testing.allocator;
    var opts: Options = .{};
    defer opts.deinit(alloc);

    const args = [_][]const u8{
        "-du",
        "-t",
        "minor",
        "--format=dep,time",
        "--pre",
        "1",
        "--no-deprecated",
        "--dep",
        "prod,dev,overrides",
        "http",
        "!dio",
    };
    const res = try applyCliArgs(alloc, &args, &opts);
    defer res.deinit(alloc);

    try std.testing.expect(res.err_msg == null);
    try std.testing.expect(opts.doctor);
    try std.testing.expect(opts.upgrade);
    try std.testing.expectEqual(semver.Target.minor, opts.target);
    try std.testing.expect(opts.format.dep);
    try std.testing.expect(opts.format.time);
    try std.testing.expect(!opts.format.group);
    try std.testing.expectEqual(registry.PreMode.yes, opts.pre);
    try std.testing.expect(!opts.deprecated);
    try std.testing.expect(opts.dep_sections.overrides);
    try std.testing.expectEqual(@as(usize, 2), opts.filter_patterns.items.len);
}
