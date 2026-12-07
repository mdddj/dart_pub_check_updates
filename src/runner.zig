const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const semver = @import("semver.zig");
const pubspec = @import("pubspec.zig");
const pubspec_lock = @import("pubspec_lock.zig");
const filter = @import("filter.zig");
const cache_mod = @import("cache.zig");
const registry = @import("registry.zig");
const options_mod = @import("options.zig");
const config_mod = @import("config.zig");
const output = @import("output.zig");
const interactive = @import("interactive.zig");

const SKIP_DIRS = [_][]const u8{
    ".git",
    ".dart_tool",
    "build",
    ".symlinks",
    ".fvm",
    "node_modules",
};

fn shouldSkipDir(name: []const u8) bool {
    for (SKIP_DIRS) |s| {
        if (std.mem.eql(u8, name, s)) return true;
    }
    return false;
}

fn findPubspecsDeep(allocator: Allocator, io: Io, root_path: []const u8) ![][]u8 {
    var dir = try Io.Dir.cwd().openDir(io, root_path, .{ .iterate = true });
    defer dir.close(io);

    var walker = try dir.walkSelectively(allocator);
    defer walker.deinit();

    var results: std.ArrayList([]u8) = .empty;
    errdefer {
        for (results.items) |p| allocator.free(p);
        results.deinit(allocator);
    }

    while (try walker.next(io)) |entry| {
        if (entry.kind == .directory) {
            if (!shouldSkipDir(entry.basename)) {
                try walker.enter(io, entry);
            }
            continue;
        }
        if (entry.kind == .file and std.mem.eql(u8, entry.basename, "pubspec.yaml")) {
            const full = if (std.mem.eql(u8, root_path, "."))
                try allocator.dupe(u8, entry.path)
            else
                try std.fs.path.join(allocator, &.{ root_path, entry.path });
            try results.append(allocator, full);
        }
    }

    std.mem.sort([]u8, results.items, {}, struct {
        fn lessThan(_: void, a: []u8, b: []u8) bool {
            return std.mem.order(u8, a, b) == .lt;
        }
    }.lessThan);

    return results.toOwnedSlice(allocator);
}

fn readStdinAll(allocator: Allocator, io: Io) ![]u8 {
    const stdin = Io.File.stdin();
    var buf: [4096]u8 = undefined;
    var r = stdin.reader(io, &buf);
    var out: Io.Writer.Allocating = .init(allocator);
    errdefer out.deinit();
    _ = r.interface.streamRemaining(&out.writer) catch |err| switch (err) {
        error.ReadFailed => return r.err orelse error.ReadFailed,
        else => |e| return e,
    };
    var al = out.toArrayList();
    return al.toOwnedSlice(allocator);
}

fn progressCallback(ctx_raw: ?*anyopaque, done: usize, total: usize) void {
    const pb: *output.ProgressBar = @ptrCast(@alignCast(ctx_raw orelse return));
    pb.update(done, total);
}

fn runShellOrTool(
    allocator: Allocator,
    io: Io,
    cmd_str: []const u8,
    cwd_path: ?[]const u8,
) !std.process.RunResult {
    // Split simple command string on spaces; fallback to /bin/sh -c if shell operators are present.
    const has_shell_meta = std.mem.findAny(u8, cmd_str, "|&;<>()$`\\\"'") != null;
    if (has_shell_meta) {
        return std.process.run(allocator, io, .{
            .argv = &.{ "/bin/sh", "-c", cmd_str },
            .cwd = if (cwd_path) |p| .{ .path = p } else .inherit,
        });
    }

    var argv_list: std.ArrayList([]const u8) = .empty;
    defer argv_list.deinit(allocator);
    var it = std.mem.tokenizeAny(u8, cmd_str, " \t");
    while (it.next()) |tok| {
        try argv_list.append(allocator, tok);
    }
    if (argv_list.items.len == 0) return error.EmptyCommand;

    return std.process.run(allocator, io, .{
        .argv = argv_list.items,
        .cwd = if (cwd_path) |p| .{ .path = p } else .inherit,
    });
}

fn defaultInstallCmd(opts: *const options_mod.Options, is_flutter: bool) []const u8 {
    if (opts.doctor_install) |c| return c;
    return if (is_flutter) "flutter pub get" else "dart pub get";
}

fn defaultTestCmd(opts: *const options_mod.Options, is_flutter: bool) []const u8 {
    if (opts.doctor_test) |c| return c;
    return if (is_flutter) "flutter test" else "dart test";
}

fn runDoctorMode(
    allocator: Allocator,
    io: Io,
    writer: *Io.Writer,
    file_path: []const u8,
    original_text: []const u8,
    ps: pubspec.Pubspec,
    rows: []const output.UpgradeRow,
    opts: *const options_mod.Options,
    use_color: bool,
) !bool {
    const project_dir = opts.cwd orelse std.fs.path.dirname(file_path);
    const install_cmd = defaultInstallCmd(opts, ps.is_flutter);
    const test_cmd = defaultTestCmd(opts, ps.is_flutter);

    const lock_path: []u8 = if (std.fs.path.dirname(file_path)) |d|
        try std.fs.path.join(allocator, &.{ d, "pubspec.lock" })
    else
        try allocator.dupe(u8, "pubspec.lock");
    defer allocator.free(lock_path);

    const orig_lock: ?[]u8 = Io.Dir.cwd().readFileAlloc(io, lock_path, allocator, .limited(10 * 1024 * 1024)) catch null;
    defer if (orig_lock) |l| allocator.free(l);

    try writer.print("Running baseline install & tests ({s} && {s})...\n", .{ install_cmd, test_cmd });
    try writer.flush();

    {
        const res_i = try runShellOrTool(allocator, io, install_cmd, project_dir);
        defer {
            allocator.free(res_i.stdout);
            allocator.free(res_i.stderr);
        }
        if (!res_i.term.success()) {
            try writer.print("Baseline install failed:\n{s}\n{s}\n", .{ res_i.stdout, res_i.stderr });
            try writer.flush();
            return false;
        }
        const res_t = try runShellOrTool(allocator, io, test_cmd, project_dir);
        defer {
            allocator.free(res_t.stdout);
            allocator.free(res_t.stderr);
        }
        if (!res_t.term.success()) {
            try writer.print("Baseline tests failed before upgrading; aborting doctor mode.\n{s}\n{s}\n", .{ res_t.stdout, res_t.stderr });
            try writer.flush();
            return false;
        }
    }

    // Try all upgrades together
    var all_edits: std.ArrayList(pubspec.UpgradeEdit) = .empty;
    defer all_edits.deinit(allocator);
    for (rows) |r| {
        try all_edits.append(allocator, .{
            .value_start = r.value_start,
            .value_end = r.value_end,
            .quote = r.quote,
            .new_value = r.new_constraint,
        });
    }

    try writer.print("Upgrading all {d} dependencies and re-running tests...\n", .{rows.len});
    try writer.flush();
    {
        const upgraded_all = try pubspec.applyUpgrades(allocator, original_text, all_edits.items);
        defer allocator.free(upgraded_all);
        try Io.Dir.cwd().writeFile(io, .{ .sub_path = file_path, .data = upgraded_all });

        const res_i = try runShellOrTool(allocator, io, install_cmd, project_dir);
        defer {
            allocator.free(res_i.stdout);
            allocator.free(res_i.stderr);
        }
        var ok = res_i.term.success();
        if (ok) {
            const res_t = try runShellOrTool(allocator, io, test_cmd, project_dir);
            defer {
                allocator.free(res_t.stdout);
                allocator.free(res_t.stderr);
            }
            ok = res_t.term.success();
        }
        if (ok) {
            if (use_color) try writer.writeAll(output.ANSI.green);
            try writer.writeAll("All upgrades passed tests!\n");
            if (use_color) try writer.writeAll(output.ANSI.fg_reset);
            try writer.flush();
            return true;
        }
    }

    try writer.writeAll("Tests failed with all upgrades. Identifying breaking dependencies...\n");
    try writer.flush();

    var working_edits: std.ArrayList(pubspec.UpgradeEdit) = .empty;
    defer working_edits.deinit(allocator);

    for (rows) |r| {
        // Restore baseline before each individual test
        try Io.Dir.cwd().writeFile(io, .{ .sub_path = file_path, .data = original_text });
        if (orig_lock) |l| {
            Io.Dir.cwd().writeFile(io, .{ .sub_path = lock_path, .data = l }) catch {};
        }

        const single_edit = [_]pubspec.UpgradeEdit{.{
            .value_start = r.value_start,
            .value_end = r.value_end,
            .quote = r.quote,
            .new_value = r.new_constraint,
        }};
        const patched = try pubspec.applyUpgrades(allocator, original_text, &single_edit);
        defer allocator.free(patched);
        try Io.Dir.cwd().writeFile(io, .{ .sub_path = file_path, .data = patched });

        const res_i = try runShellOrTool(allocator, io, install_cmd, project_dir);
        defer {
            allocator.free(res_i.stdout);
            allocator.free(res_i.stderr);
        }

        var passed = res_i.term.success();
        var err_excerpt: []const u8 = "";
        var owned_err: ?[]u8 = null;
        defer if (owned_err) |e| allocator.free(e);

        if (passed) {
            const res_t = try runShellOrTool(allocator, io, test_cmd, project_dir);
            passed = res_t.term.success();
            if (!passed) {
                owned_err = try std.fmt.allocPrint(allocator, "{s}\n{s}", .{ res_t.stdout, res_t.stderr });
                err_excerpt = owned_err.?;
            }
            allocator.free(res_t.stdout);
            allocator.free(res_t.stderr);
        } else {
            owned_err = try std.fmt.allocPrint(allocator, "{s}\n{s}", .{ res_i.stdout, res_i.stderr });
            err_excerpt = owned_err.?;
        }

        if (passed) {
            if (use_color) try writer.writeAll(output.ANSI.green);
            try writer.print("  ✓ {s} {s} → {s}\n", .{ r.name, r.current_constraint, r.new_constraint });
            if (use_color) try writer.writeAll(output.ANSI.fg_reset);
            try working_edits.append(allocator, single_edit[0]);
        } else {
            if (use_color) try writer.writeAll(output.ANSI.red);
            try writer.print("  ✗ {s} {s} → {s}\n", .{ r.name, r.current_constraint, r.new_constraint });
            if (use_color) try writer.writeAll(output.ANSI.fg_reset);
            const trimmed_err = std.mem.trim(u8, err_excerpt, " \t\r\n");
            if (trimmed_err.len > 0) {
                const cap = @min(trimmed_err.len, 400);
                try writer.print("{s}\n", .{trimmed_err[0..cap]});
            }
        }
        try writer.flush();
    }

    // Write final working upgrades (or restore baseline if none passed)
    if (working_edits.items.len > 0) {
        const final_text = try pubspec.applyUpgrades(allocator, original_text, working_edits.items);
        defer allocator.free(final_text);
        try Io.Dir.cwd().writeFile(io, .{ .sub_path = file_path, .data = final_text });
        try writer.print("Saved {d}/{d} working upgrades to {s}\n", .{ working_edits.items.len, rows.len, file_path });
    } else {
        try Io.Dir.cwd().writeFile(io, .{ .sub_path = file_path, .data = original_text });
        if (orig_lock) |l| {
            Io.Dir.cwd().writeFile(io, .{ .sub_path = lock_path, .data = l }) catch {};
        }
        try writer.writeAll("No upgrades passed tests; restored original pubspec.yaml\n");
    }
    try writer.flush();
    return working_edits.items.len > 0;
}

const FileCheckOutcome = struct {
    upgrades_found: usize,
    upgraded: bool,
};

fn processSinglePubspec(
    allocator: Allocator,
    io: Io,
    writer: *Io.Writer,
    file_path: ?[]const u8,
    raw_text: []const u8,
    opts: *const options_mod.Options,
    pub_hosted_url_env: ?[]const u8,
    cache_ptr: ?*cache_mod.Cache,
    now_epoch: i64,
    use_color: bool,
) !FileCheckOutcome {
    const display_name = file_path orelse "stdin";
    const ps = try pubspec.parse(allocator, raw_text);
    defer ps.deinit(allocator);

    var lock_map: ?pubspec_lock.LockMap = null;
    defer if (lock_map) |*lm| lm.deinit(allocator);
    if (opts.format.installed_version and file_path != null) {
        const lock_path = if (std.fs.path.dirname(file_path.?)) |d|
            try std.fs.path.join(allocator, &.{ d, "pubspec.lock" })
        else
            try allocator.dupe(u8, "pubspec.lock");
        defer allocator.free(lock_path);
        if (Io.Dir.cwd().readFileAlloc(io, lock_path, allocator, .limited(10 * 1024 * 1024))) |lock_raw| {
            defer allocator.free(lock_raw);
            lock_map = try pubspec_lock.parse(allocator, lock_raw);
        } else |_| {}
    }

    var project_sdk: ?semver.Constraint = null;
    defer if (project_sdk) |s| s.deinit(allocator);
    if (opts.sdk_check) {
        if (ps.sdk_constraint) |sdk_raw| {
            project_sdk = semver.Constraint.parse(allocator, sdk_raw) catch null;
        }
    }

    var check_indices: std.ArrayList(usize) = .empty;
    defer check_indices.deinit(allocator);
    for (ps.dependencies, 0..) |dep, idx| {
        if (filter.shouldCheckDependency(
            dep,
            opts.dep_sections,
            opts.filter_patterns.items,
            opts.reject_patterns.items,
            opts.filter_version_patterns.items,
            opts.reject_version_patterns.items,
        )) {
            try check_indices.append(allocator, idx);
        }
    }

    const show_progress = !opts.isJsonOutput() and
        @intFromEnum(opts.loglevel) >= @intFromEnum(options_mod.LogLevel.warn) and
        (Io.File.stderr().isTty(io) catch false);

    if (!opts.isJsonOutput() and @intFromEnum(opts.loglevel) >= @intFromEnum(options_mod.LogLevel.warn)) {
        const verb = if (opts.upgrade) "Upgrading" else "Checking";
        try writer.print("{s} {s}\n", .{ verb, display_name });
        try writer.flush();
    }

    var pb: output.ProgressBar = .{
        .io = io,
        .enabled = show_progress and check_indices.items.len > 0,
    };

    const query_opts: registry.QueryOptions = .{
        .target = opts.target,
        .pre = opts.pre,
        .minimal = opts.minimal,
        .remove_range = opts.remove_range,
        .cooldown_secs = opts.cooldown_secs,
        .sdk_check = opts.sdk_check,
        .deprecated = opts.deprecated,
        .concurrency = opts.concurrency,
        .retry = opts.retry,
        .registry_override = opts.registry,
        .pub_hosted_url_env = pub_hosted_url_env,
    };

    const tasks = try registry.checkDependencies(
        allocator,
        io,
        ps.dependencies,
        check_indices.items,
        project_sdk,
        query_opts,
        cache_ptr,
        opts.cache_expiration_mins * 60,
        now_epoch,
        if (pb.enabled) progressCallback else null,
        if (pb.enabled) &pb else null,
    );
    defer registry.freeFetchTasks(allocator, tasks);
    pb.clear();

    // Persist newly fetched raw payloads into cache
    if (cache_ptr) |c| {
        for (tasks) |t| {
            if (t.fetched_json) |fj| {
                c.put(allocator, t.cache_key, now_epoch, fj) catch {};
            }
        }
    }

    var rows: std.ArrayList(output.UpgradeRow) = .empty;
    defer rows.deinit(allocator);
    var cooldown_rows: std.ArrayList(output.CooldownRow) = .empty;
    defer cooldown_rows.deinit(allocator);

    for (tasks) |t| {
        const dep = ps.dependencies[t.dep_index];
        const dec = t.decision orelse continue;

        if (dec.status == .fetch_error and @intFromEnum(opts.loglevel) >= @intFromEnum(options_mod.LogLevel.@"error") and !opts.isJsonOutput()) {
            const stderr = Io.File.stderr();
            var ebuf: [512]u8 = undefined;
            var ew: Io.File.Writer = .init(stderr, io, &ebuf);
            ew.interface.print("Error fetching {s}: {s}\n", .{ dep.name, dec.error_message orelse "unknown error" }) catch {};
            ew.interface.flush() catch {};
        }

        if (dec.cooldown_skipped_version) |csv| {
            try cooldown_rows.append(allocator, .{
                .name = dep.name,
                .current_constraint = dep.raw_constraint,
                .skipped_version = csv,
                .published_epoch = dec.cooldown_skipped_epoch,
            });
        }

        if (dec.status == .upgrade) {
            const installed_ver = if (lock_map) |*lm| lm.get(dep.name) else null;
            try rows.append(allocator, .{
                .dep_index = t.dep_index,
                .name = dep.name,
                .section = dep.section,
                .current_constraint = dep.raw_constraint,
                .quote = dep.quote,
                .value_start = dep.value_start,
                .value_end = dep.value_end,
                .installed_version = installed_ver,
                .new_version = dec.new_version_str.?,
                .new_constraint = dec.new_constraint.?,
                .level = dec.level,
                .published_epoch = dec.published_epoch,
                .is_discontinued = dec.is_discontinued,
                .replaced_by = dec.replaced_by,
                .homepage = dec.homepage,
                .repository = dec.repository,
            });
        }
    }

    if (opts.json_upgraded) {
        try output.renderJsonUpgraded(allocator, writer, rows.items);
        try writer.flush();
        return .{ .upgrades_found = rows.items.len, .upgraded = false };
    }
    if (opts.json_deps) {
        try output.renderJsonPubspec(allocator, writer, ps, rows.items, false);
        try writer.flush();
        return .{ .upgrades_found = rows.items.len, .upgraded = false };
    }
    if (opts.json_all) {
        try output.renderJsonPubspec(allocator, writer, ps, rows.items, true);
        try writer.flush();
        return .{ .upgrades_found = rows.items.len, .upgraded = false };
    }

    if (rows.items.len == 0) {
        if (opts.format.cooldown and cooldown_rows.items.len > 0 and opts.loglevel != .silent) {
            try output.renderUpgrades(allocator, writer, &.{}, cooldown_rows.items, opts, use_color, now_epoch);
        }
        if (@intFromEnum(opts.loglevel) >= @intFromEnum(options_mod.LogLevel.warn)) {
            if (use_color) try writer.writeAll(output.ANSI.green);
            try writer.writeAll("All dependencies match the latest package versions :)\n");
            if (use_color) try writer.writeAll(output.ANSI.fg_reset);
        }
        try writer.flush();
        return .{ .upgrades_found = 0, .upgraded = false };
    }

    if (opts.interactive) {
        const confirmed = interactive.runInteractiveSelector(allocator, io, rows.items, opts, use_color) catch |err| {
            if (err == error.NotATerminal) {
                const stderr = Io.File.stderr();
                var ebuf: [256]u8 = undefined;
                var ew: Io.File.Writer = .init(stderr, io, &ebuf);
                ew.interface.writeAll("Error: --interactive requires a TTY terminal.\n") catch {};
                ew.interface.flush() catch {};
                return .{ .upgrades_found = rows.items.len, .upgraded = false };
            }
            return err;
        };
        if (!confirmed) {
            try writer.writeAll("Cancelled.\n");
            try writer.flush();
            return .{ .upgrades_found = rows.items.len, .upgraded = false };
        }
        var selected_rows: std.ArrayList(output.UpgradeRow) = .empty;
        defer selected_rows.deinit(allocator);
        for (rows.items) |r| {
            if (r.selected) try selected_rows.append(allocator, r);
        }
        if (selected_rows.items.len == 0) {
            try writer.writeAll("No packages selected.\n");
            try writer.flush();
            return .{ .upgrades_found = rows.items.len, .upgraded = false };
        }
        if (file_path) |fp| {
            var edits: std.ArrayList(pubspec.UpgradeEdit) = .empty;
            defer edits.deinit(allocator);
            for (selected_rows.items) |r| {
                try edits.append(allocator, .{
                    .value_start = r.value_start,
                    .value_end = r.value_end,
                    .quote = r.quote,
                    .new_value = r.new_constraint,
                });
            }
            const updated = try pubspec.applyUpgrades(allocator, raw_text, edits.items);
            defer allocator.free(updated);
            try Io.Dir.cwd().writeFile(io, .{ .sub_path = fp, .data = updated });
            try output.renderUpgrades(allocator, writer, selected_rows.items, cooldown_rows.items, opts, use_color, now_epoch);
            try handlePostUpgradeInstall(allocator, io, writer, fp, ps.is_flutter, opts);
            try writer.flush();
            return .{ .upgrades_found = rows.items.len, .upgraded = true };
        }
    }

    if (opts.doctor and opts.upgrade) {
        if (file_path) |fp| {
            const did_upgrade = try runDoctorMode(allocator, io, writer, fp, raw_text, ps, rows.items, opts, use_color);
            return .{ .upgrades_found = rows.items.len, .upgraded = did_upgrade };
        }
    }

    if (opts.loglevel != .silent) {
        try output.renderUpgrades(allocator, writer, rows.items, cooldown_rows.items, opts, use_color, now_epoch);
    }

    if (opts.upgrade) {
        var edits: std.ArrayList(pubspec.UpgradeEdit) = .empty;
        defer edits.deinit(allocator);
        for (rows.items) |r| {
            try edits.append(allocator, .{
                .value_start = r.value_start,
                .value_end = r.value_end,
                .quote = r.quote,
                .new_value = r.new_constraint,
            });
        }
        const updated = try pubspec.applyUpgrades(allocator, raw_text, edits.items);
        defer allocator.free(updated);

        if (file_path) |fp| {
            try Io.Dir.cwd().writeFile(io, .{ .sub_path = fp, .data = updated });
            try handlePostUpgradeInstall(allocator, io, writer, fp, ps.is_flutter, opts);
        } else {
            try writer.writeAll(updated);
        }
        try writer.flush();
        return .{ .upgrades_found = rows.items.len, .upgraded = true };
    } else if (@intFromEnum(opts.loglevel) >= @intFromEnum(options_mod.LogLevel.warn)) {
        try writer.print("\nRun pcu -u to upgrade {s}\n", .{display_name});
    }

    try writer.flush();
    return .{ .upgrades_found = rows.items.len, .upgraded = false };
}

fn handlePostUpgradeInstall(
    allocator: Allocator,
    io: Io,
    writer: *Io.Writer,
    file_path: []const u8,
    is_flutter: bool,
    opts: *const options_mod.Options,
) !void {
    const cmd = if (is_flutter) "flutter pub get" else "dart pub get";
    switch (opts.install) {
        .never => {},
        .prompt => {
            if (@intFromEnum(opts.loglevel) >= @intFromEnum(options_mod.LogLevel.warn)) {
                try writer.print("\nRun {s} to install new versions.\n", .{cmd});
            }
        },
        .always => {
            const project_dir = opts.cwd orelse std.fs.path.dirname(file_path);
            if (@intFromEnum(opts.loglevel) >= @intFromEnum(options_mod.LogLevel.warn)) {
                try writer.print("\nRunning {s}...\n", .{cmd});
                try writer.flush();
            }
            const res = try runShellOrTool(allocator, io, cmd, project_dir);
            defer {
                allocator.free(res.stdout);
                allocator.free(res.stderr);
            }
            if (res.stdout.len > 0) try writer.writeAll(res.stdout);
            if (!res.term.success() and res.stderr.len > 0) try writer.writeAll(res.stderr);
        },
    }
}

pub fn run(init: std.process.Init) !u8 {
    const gpa = init.gpa;
    const arena = init.arena.allocator();
    const io = init.io;

    const raw_args = try init.minimal.args.toSlice(arena);
    const cli_args = if (raw_args.len > 1) raw_args[1..] else &[_][]const u8{};

    var stdout_buf: [4096]u8 = undefined;
    var stdout_fw: Io.File.Writer = .init(.stdout(), io, &stdout_buf);
    const stdout_w = &stdout_fw.interface;

    var stderr_buf: [2048]u8 = undefined;
    var stderr_fw: Io.File.Writer = .init(.stderr(), io, &stderr_buf);
    const stderr_w = &stderr_fw.interface;

    // First pass on CLI args to discover config paths, --help, --version
    var pre_opts: options_mod.Options = .{};
    defer pre_opts.deinit(gpa);
    {
        const pre_res = try options_mod.applyCliArgs(gpa, cli_args, &pre_opts);
        defer pre_res.deinit(gpa);
        if (pre_res.err_msg) |msg| {
            try stderr_w.print("Error: {s}\n", .{msg});
            try stderr_w.flush();
            return 1;
        }
    }

    if (pre_opts.show_help) {
        try stdout_w.writeAll(options_mod.HELP_TEXT);
        try stdout_w.flush();
        return 0;
    }

    if (pre_opts.show_version) {
        try stdout_w.print("{s}\n", .{options_mod.VERSION});
        try stdout_w.flush();
        return 0;
    }

    const home_dir = init.environ_map.get("HOME");
    const pub_hosted_url_env = init.environ_map.get("PUB_HOSTED_URL");
    const pkg_file_hint = pre_opts.package_file orelse "pubspec.yaml";
    const project_dir_hint = std.fs.path.dirname(pkg_file_hint);

    // Build final merged options: defaults -> config files -> CLI args
    var opts: options_mod.Options = .{};
    defer opts.deinit(gpa);
    if (pre_opts.config_file_path) |p| opts.config_file_path = try opts.dupeOwned(gpa, p);
    if (pre_opts.config_file_name) |n| opts.config_file_name = try opts.dupeOwned(gpa, n);

    try config_mod.loadConfigFiles(gpa, io, home_dir, project_dir_hint, &opts);
    const final_res = try options_mod.applyCliArgs(gpa, cli_args, &opts);
    defer final_res.deinit(gpa);
    if (final_res.err_msg) |msg| {
        try stderr_w.print("Error: {s}\n", .{msg});
        try stderr_w.flush();
        return 1;
    }

    const resolved_cache_path: []u8 = if (opts.cache_file) |cf|
        try gpa.dupe(u8, cf)
    else
        try cache_mod.defaultCachePath(gpa, home_dir);
    defer gpa.free(resolved_cache_path);

    if (opts.cache_clear) {
        cache_mod.clearCacheFile(io, resolved_cache_path);
        if (opts.loglevel != .silent) {
            try stdout_w.print("Cache cleared: {s}\n", .{resolved_cache_path});
            try stdout_w.flush();
        }
        return 0;
    }

    var cache_val: ?cache_mod.Cache = if (opts.cache)
        cache_mod.Cache.load(gpa, io, resolved_cache_path)
    else
        null;
    defer if (cache_val) |*c| c.deinit(gpa);
    const cache_ptr: ?*cache_mod.Cache = if (cache_val != null) &cache_val.? else null;

    const now_ts = Io.Timestamp.now(io, .real);
    const now_epoch: i64 = @intCast(@divTrunc(now_ts.nanoseconds, std.time.ns_per_s));
    const use_color = opts.color orelse (Io.File.stdout().isTty(io) catch false);

    if (opts.stdin) {
        const stdin_text = try readStdinAll(gpa, io);
        defer gpa.free(stdin_text);
        const out = try processSinglePubspec(
            gpa,
            io,
            stdout_w,
            null,
            stdin_text,
            &opts,
            pub_hosted_url_env,
            cache_ptr,
            now_epoch,
            use_color,
        );
        if (cache_val) |*c| c.save(gpa, io, resolved_cache_path) catch {};
        if (opts.error_level == 2 and out.upgrades_found > 0) return 1;
        return 0;
    }

    var target_files: std.ArrayList([]u8) = .empty;
    defer {
        for (target_files.items) |f| gpa.free(f);
        target_files.deinit(gpa);
    }

    if (opts.deep) {
        const root_dir = opts.cwd orelse ".";
        const found = try findPubspecsDeep(gpa, io, root_dir);
        defer gpa.free(found);
        for (found) |f| try target_files.append(gpa, f);
    } else if (opts.workspaces or opts.workspace_filters.items.len > 0) {
        const root_pubspec = opts.package_file orelse "pubspec.yaml";
        const root_text = Io.Dir.cwd().readFileAlloc(io, root_pubspec, gpa, .limited(10 * 1024 * 1024)) catch |err| {
            try stderr_w.print("Error reading {s}: {s}\n", .{ root_pubspec, @errorName(err) });
            try stderr_w.flush();
            return 1;
        };
        defer gpa.free(root_text);

        if (opts.root) {
            try target_files.append(gpa, try gpa.dupe(u8, root_pubspec));
        }

        const root_ps = try pubspec.parse(gpa, root_text);
        defer root_ps.deinit(gpa);
        const base_dir = std.fs.path.dirname(root_pubspec) orelse ".";

        for (root_ps.workspaces) |ws| {
            if (opts.workspace_filters.items.len > 0) {
                if (!filter.matchesFilterList(opts.workspace_filters.items, ws, false)) continue;
            }
            const ws_pubspec = if (std.mem.eql(u8, base_dir, "."))
                try std.fs.path.join(gpa, &.{ ws, "pubspec.yaml" })
            else
                try std.fs.path.join(gpa, &.{ base_dir, ws, "pubspec.yaml" });
            try target_files.append(gpa, ws_pubspec);
        }

        // Also allow explicit --workspace paths not listed in root pubspec
        for (opts.workspace_filters.items) |wf| {
            if (std.mem.findAny(u8, wf, "*?!") != null) continue;
            const candidate = if (std.mem.endsWith(u8, wf, "pubspec.yaml"))
                try gpa.dupe(u8, wf)
            else
                try std.fs.path.join(gpa, &.{ wf, "pubspec.yaml" });
            var already = false;
            for (target_files.items) |existing| {
                if (std.mem.eql(u8, existing, candidate)) {
                    already = true;
                    break;
                }
            }
            if (already) {
                gpa.free(candidate);
            } else {
                // Only add if readable
                if (Io.Dir.cwd().openFile(io, candidate, .{})) |f| {
                    f.close(io);
                    try target_files.append(gpa, candidate);
                } else |_| {
                    gpa.free(candidate);
                }
            }
        }
    } else {
        const path = opts.package_file orelse "pubspec.yaml";
        try target_files.append(gpa, try gpa.dupe(u8, path));
    }

    if (target_files.items.len == 0) {
        try stderr_w.writeAll("No pubspec.yaml files found.\n");
        try stderr_w.flush();
        return 1;
    }

    var total_upgrades: usize = 0;
    for (target_files.items, 0..) |fp, idx| {
        if (idx > 0 and !opts.isJsonOutput() and opts.loglevel != .silent) {
            try stdout_w.writeByte('\n');
        }
        const text = Io.Dir.cwd().readFileAlloc(io, fp, gpa, .limited(10 * 1024 * 1024)) catch |err| {
            try stderr_w.print("Error reading {s}: {s}\n", .{ fp, @errorName(err) });
            try stderr_w.flush();
            return 1;
        };
        defer gpa.free(text);

        const outcome = try processSinglePubspec(
            gpa,
            io,
            stdout_w,
            fp,
            text,
            &opts,
            pub_hosted_url_env,
            cache_ptr,
            now_epoch,
            use_color,
        );
        total_upgrades += outcome.upgrades_found;
    }

    if (cache_val) |*c| {
        c.save(gpa, io, resolved_cache_path) catch {};
    }

    if (opts.error_level == 2 and total_upgrades > 0) {
        return 1;
    }
    return 0;
}
