const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const semver = @import("semver.zig");
const time_util = @import("time_util.zig");
const pubspec = @import("pubspec.zig");
const cache_mod = @import("cache.zig");

pub const PreMode = enum {
    auto,
    yes,
    no,
};

pub const PackageVersion = struct {
    version_str: []const u8,
    version: semver.Version,
    retracted: bool,
    published_epoch: ?i64,
    sdk_constraint: ?[]const u8,
};

pub const PackageInfo = struct {
    name: []const u8,
    latest_version_str: ?[]const u8,
    is_discontinued: bool,
    replaced_by: ?[]const u8,
    homepage: ?[]const u8,
    repository: ?[]const u8,
    versions: []PackageVersion,

    pub fn deinit(self: PackageInfo, allocator: Allocator) void {
        allocator.free(self.name);
        if (self.latest_version_str) |s| allocator.free(s);
        if (self.replaced_by) |s| allocator.free(s);
        if (self.homepage) |s| allocator.free(s);
        if (self.repository) |s| allocator.free(s);
        for (self.versions) |v| {
            allocator.free(v.version_str);
            if (v.sdk_constraint) |sdk| allocator.free(sdk);
        }
        allocator.free(self.versions);
    }
};

pub const QueryOptions = struct {
    target: semver.Target = .latest,
    pre: PreMode = .auto,
    minimal: bool = false,
    remove_range: bool = false,
    cooldown_secs: i64 = 0,
    sdk_check: bool = false,
    deprecated: bool = true,
    concurrency: usize = 8,
    retry: usize = 3,
    registry_override: ?[]const u8 = null,
    pub_hosted_url_env: ?[]const u8 = null,
};

pub const DecisionStatus = enum {
    up_to_date,
    upgrade,
    skipped_discontinued,
    skipped_cooldown,
    skipped_unparseable,
    fetch_error,
};

pub const UpgradeDecision = struct {
    status: DecisionStatus,
    new_version_str: ?[]const u8 = null,
    new_constraint: ?[]const u8 = null,
    level: semver.UpgradeLevel = .none,
    published_epoch: ?i64 = null,
    cooldown_skipped_version: ?[]const u8 = null,
    cooldown_skipped_epoch: ?i64 = null,
    is_discontinued: bool = false,
    replaced_by: ?[]const u8 = null,
    homepage: ?[]const u8 = null,
    repository: ?[]const u8 = null,
    error_message: ?[]const u8 = null,

    pub fn deinit(self: UpgradeDecision, allocator: Allocator) void {
        if (self.new_version_str) |s| allocator.free(s);
        if (self.new_constraint) |s| allocator.free(s);
        if (self.cooldown_skipped_version) |s| allocator.free(s);
        if (self.replaced_by) |s| allocator.free(s);
        if (self.homepage) |s| allocator.free(s);
        if (self.repository) |s| allocator.free(s);
        if (self.error_message) |s| allocator.free(s);
    }
};

fn getOptString(obj: std.json.ObjectMap, key: []const u8) ?[]const u8 {
    const val = obj.get(key) orelse return null;
    if (val == .string and val.string.len > 0) return val.string;
    return null;
}

fn getOptBool(obj: std.json.ObjectMap, key: []const u8, default_val: bool) bool {
    const val = obj.get(key) orelse return default_val;
    if (val == .bool) return val.bool;
    return default_val;
}

pub fn parsePackageJson(allocator: Allocator, pkg_name: []const u8, json_bytes: []const u8) !PackageInfo {
    var parsed = try std.json.parseFromSlice(std.json.Value, allocator, json_bytes, .{});
    defer parsed.deinit();

    if (parsed.value != .object) return error.InvalidPackageJson;
    const root = parsed.value.object;

    var info: PackageInfo = .{
        .name = try allocator.dupe(u8, pkg_name),
        .latest_version_str = null,
        .is_discontinued = getOptBool(root, "isDiscontinued", false),
        .replaced_by = if (getOptString(root, "replacedBy")) |s| try allocator.dupe(u8, s) else null,
        .homepage = null,
        .repository = null,
        .versions = &.{},
    };
    errdefer {
        allocator.free(info.name);
        if (info.latest_version_str) |s| allocator.free(s);
        if (info.replaced_by) |s| allocator.free(s);
        if (info.homepage) |s| allocator.free(s);
        if (info.repository) |s| allocator.free(s);
    }

    if (root.get("latest")) |latest_val| {
        if (latest_val == .object) {
            if (getOptString(latest_val.object, "version")) |lv| {
                info.latest_version_str = try allocator.dupe(u8, lv);
            }
            if (latest_val.object.get("pubspec")) |ps_val| {
                if (ps_val == .object) {
                    if (getOptString(ps_val.object, "homepage")) |hp| {
                        info.homepage = try allocator.dupe(u8, hp);
                    }
                    if (getOptString(ps_val.object, "repository")) |rp| {
                        info.repository = try allocator.dupe(u8, rp);
                    } else if (getOptString(ps_val.object, "issue_tracker")) |it| {
                        info.repository = try allocator.dupe(u8, it);
                    }
                }
            }
        }
    }

    var versions_list: std.ArrayList(PackageVersion) = .empty;
    errdefer {
        for (versions_list.items) |v| {
            allocator.free(v.version_str);
            if (v.sdk_constraint) |sdk| allocator.free(sdk);
        }
        versions_list.deinit(allocator);
    }

    if (root.get("versions")) |vers_val| {
        if (vers_val == .array) {
            for (vers_val.array.items) |item| {
                if (item != .object) continue;
                const ver_str = getOptString(item.object, "version") orelse continue;
                const duped_ver = try allocator.dupe(u8, ver_str);
                const ver = semver.Version.parse(duped_ver) catch {
                    allocator.free(duped_ver);
                    continue;
                };
                errdefer allocator.free(duped_ver);

                const retracted = getOptBool(item.object, "retracted", false);
                const published_epoch: ?i64 = if (getOptString(item.object, "published")) |pub_str|
                    time_util.parseIso8601ToEpochSeconds(pub_str) catch null
                else
                    null;

                var sdk_str: ?[]const u8 = null;
                errdefer if (sdk_str) |s| allocator.free(s);
                if (item.object.get("pubspec")) |ps_val| {
                    if (ps_val == .object) {
                        if (ps_val.object.get("environment")) |env_val| {
                            if (env_val == .object) {
                                if (getOptString(env_val.object, "sdk")) |s| {
                                    sdk_str = try allocator.dupe(u8, s);
                                }
                            }
                        }
                    }
                }

                try versions_list.append(allocator, .{
                    .version_str = duped_ver,
                    .version = ver,
                    .retracted = retracted,
                    .published_epoch = published_epoch,
                    .sdk_constraint = sdk_str,
                });
            }
        }
    }

    info.versions = try versions_list.toOwnedSlice(allocator);
    return info;
}

pub fn selectUpgrade(
    allocator: Allocator,
    dep: pubspec.Dependency,
    info: PackageInfo,
    project_sdk: ?semver.Constraint,
    opts: QueryOptions,
    now_epoch: i64,
) !UpgradeDecision {
    if (info.is_discontinued and !opts.deprecated) {
        return .{
            .status = .skipped_discontinued,
            .is_discontinued = true,
            .replaced_by = if (info.replaced_by) |s| try allocator.dupe(u8, s) else null,
            .homepage = if (info.homepage) |s| try allocator.dupe(u8, s) else null,
            .repository = if (info.repository) |s| try allocator.dupe(u8, s) else null,
        };
    }

    const current_constraint = semver.Constraint.parse(allocator, dep.raw_constraint) catch {
        return .{
            .status = .skipped_unparseable,
            .is_discontinued = info.is_discontinued,
            .replaced_by = if (info.replaced_by) |s| try allocator.dupe(u8, s) else null,
        };
    };
    defer current_constraint.deinit(allocator);

    if (current_constraint.kind == .any) {
        return .{
            .status = .up_to_date,
            .is_discontinued = info.is_discontinued,
            .replaced_by = if (info.replaced_by) |s| try allocator.dupe(u8, s) else null,
        };
    }

    const base_opt = current_constraint.baseVersion();
    const allow_pre: bool = switch (opts.pre) {
        .yes => true,
        .no => false,
        .auto => opts.target == .newest or opts.target == .greatest or current_constraint.isPrerelease(),
    };

    var eligible: std.ArrayList(PackageVersion) = .empty;
    defer eligible.deinit(allocator);

    var cooldown_skipped_best: ?PackageVersion = null;

    for (info.versions) |pv| {
        if (pv.retracted) continue;
        if (pv.version.isPrerelease() and !allow_pre) continue;

        if (opts.sdk_check) {
            if (project_sdk) |psdk| {
                if (pv.sdk_constraint) |pkg_sdk_raw| {
                    if (semver.Constraint.parse(allocator, pkg_sdk_raw)) |pkg_sdk| {
                        defer pkg_sdk.deinit(allocator);
                        if (!psdk.intersects(pkg_sdk)) continue;
                    } else |_| {}
                }
            }
        }

        if (opts.cooldown_secs > 0) {
            if (pv.published_epoch) |pub_ep| {
                if (now_epoch - pub_ep < opts.cooldown_secs) {
                    if (base_opt == null or pv.version.order(base_opt.?) == .gt) {
                        if (cooldown_skipped_best == null or pv.version.order(cooldown_skipped_best.?.version) == .gt) {
                            cooldown_skipped_best = pv;
                        }
                    }
                    continue;
                }
            }
        }

        try eligible.append(allocator, pv);
    }

    if (eligible.items.len == 0) {
        if (cooldown_skipped_best) |skipped| {
            return .{
                .status = .skipped_cooldown,
                .cooldown_skipped_version = try allocator.dupe(u8, skipped.version_str),
                .cooldown_skipped_epoch = skipped.published_epoch,
                .is_discontinued = info.is_discontinued,
                .replaced_by = if (info.replaced_by) |s| try allocator.dupe(u8, s) else null,
            };
        }
        return .{ .status = .up_to_date };
    }

    var selected: ?PackageVersion = null;
    switch (opts.target) {
        .latest => {
            if (info.latest_version_str) |lv_str| {
                for (eligible.items) |pv| {
                    if (std.mem.eql(u8, pv.version_str, lv_str)) {
                        selected = pv;
                        break;
                    }
                }
            }
            if (selected == null) {
                for (eligible.items) |pv| {
                    if (selected == null or pv.version.order(selected.?.version) == .gt) {
                        selected = pv;
                    }
                }
            }
        },
        .greatest => {
            for (eligible.items) |pv| {
                if (selected == null or pv.version.order(selected.?.version) == .gt) {
                    selected = pv;
                }
            }
        },
        .newest => {
            for (eligible.items) |pv| {
                if (selected == null) {
                    selected = pv;
                    continue;
                }
                const cur_ep = selected.?.published_epoch orelse std.math.minInt(i64);
                const new_ep = pv.published_epoch orelse std.math.minInt(i64);
                if (new_ep > cur_ep or (new_ep == cur_ep and pv.version.order(selected.?.version) == .gt)) {
                    selected = pv;
                }
            }
        },
        .minor, .patch => {
            if (base_opt) |base| {
                for (eligible.items) |pv| {
                    if (!semver.targetAllowsUpgrade(base, pv.version, opts.target)) continue;
                    if (selected == null or pv.version.order(selected.?.version) == .gt) {
                        selected = pv;
                    }
                }
            }
        },
        .semver => {
            for (eligible.items) |pv| {
                if (!current_constraint.satisfiesWithPre(pv.version, allow_pre)) continue;
                if (selected == null or pv.version.order(selected.?.version) == .gt) {
                    selected = pv;
                }
            }
        },
    }

    const chosen = selected orelse {
        if (cooldown_skipped_best) |skipped| {
            return .{
                .status = .skipped_cooldown,
                .cooldown_skipped_version = try allocator.dupe(u8, skipped.version_str),
                .cooldown_skipped_epoch = skipped.published_epoch,
                .is_discontinued = info.is_discontinued,
                .replaced_by = if (info.replaced_by) |s| try allocator.dupe(u8, s) else null,
            };
        }
        return .{ .status = .up_to_date };
    };

    if (base_opt) |base| {
        if (chosen.version.order(base) != .gt) {
            if (cooldown_skipped_best) |skipped| {
                return .{
                    .status = .skipped_cooldown,
                    .cooldown_skipped_version = try allocator.dupe(u8, skipped.version_str),
                    .cooldown_skipped_epoch = skipped.published_epoch,
                    .is_discontinued = info.is_discontinued,
                    .replaced_by = if (info.replaced_by) |s| try allocator.dupe(u8, s) else null,
                };
            }
            return .{ .status = .up_to_date };
        }
    }

    if (opts.minimal and current_constraint.satisfiesWithPre(chosen.version, allow_pre)) {
        return .{ .status = .up_to_date };
    }

    const rewritten = try semver.rewriteConstraint(
        allocator,
        dep.raw_constraint,
        current_constraint,
        chosen.version,
        opts.target,
        opts.remove_range,
    );
    errdefer allocator.free(rewritten);

    if (std.mem.eql(u8, rewritten, dep.raw_constraint)) {
        allocator.free(rewritten);
        return .{ .status = .up_to_date };
    }

    const level: semver.UpgradeLevel = if (base_opt) |base|
        semver.classifyUpgrade(base, chosen.version)
    else
        .major;

    return .{
        .status = .upgrade,
        .new_version_str = try allocator.dupe(u8, chosen.version_str),
        .new_constraint = rewritten,
        .level = level,
        .published_epoch = chosen.published_epoch,
        .cooldown_skipped_version = if (cooldown_skipped_best) |s| try allocator.dupe(u8, s.version_str) else null,
        .cooldown_skipped_epoch = if (cooldown_skipped_best) |s| s.published_epoch else null,
        .is_discontinued = info.is_discontinued,
        .replaced_by = if (info.replaced_by) |s| try allocator.dupe(u8, s) else null,
        .homepage = if (info.homepage) |s| try allocator.dupe(u8, s) else null,
        .repository = if (info.repository) |s| try allocator.dupe(u8, s) else null,
    };
}

pub fn resolveRegistryBase(dep: pubspec.Dependency, opts: QueryOptions) []const u8 {
    if (dep.hosted_url) |u| {
        if (u.len > 0) return std.mem.trimEnd(u8, u, "/");
    }
    if (opts.registry_override) |r| {
        if (r.len > 0) return std.mem.trimEnd(u8, r, "/");
    }
    if (opts.pub_hosted_url_env) |e| {
        if (e.len > 0) return std.mem.trimEnd(u8, e, "/");
    }
    return "https://pub.dev";
}

pub fn fetchPackageRaw(
    allocator: Allocator,
    io: Io,
    client: *std.http.Client,
    registry_base: []const u8,
    pkg_name: []const u8,
    retry_count: usize,
) ![]u8 {
    const url = try std.fmt.allocPrint(allocator, "{s}/api/packages/{s}", .{ registry_base, pkg_name });
    defer allocator.free(url);

    const attempts = retry_count + 1;
    var attempt: usize = 0;
    var last_err: anyerror = error.FetchFailed;

    while (attempt < attempts) : (attempt += 1) {
        if (attempt > 0) {
            const backoff_ms: i96 = @intCast(200 * attempt);
            Io.sleep(io, .{ .nanoseconds = backoff_ms * std.time.ns_per_ms }, .real) catch {};
        }

        var body: Io.Writer.Allocating = .init(allocator);
        errdefer body.deinit();

        const res = client.fetch(.{
            .location = .{ .url = url },
            .extra_headers = &.{
                .{ .name = "Accept", .value = "application/vnd.pub.v2+json" },
                .{ .name = "User-Agent", .value = "pcu/0.1.0 (dart_pub_check_updates)" },
            },
            .response_writer = &body.writer,
        }) catch |err| {
            body.deinit();
            last_err = err;
            continue;
        };

        if (res.status == .ok) {
            var al = body.toArrayList();
            return al.toOwnedSlice(allocator);
        }

        body.deinit();
        if (res.status == .not_found) {
            return error.PackageNotFound;
        }
        last_err = error.HttpErrorStatus;
    }

    return last_err;
}

pub const FetchTask = struct {
    dep_index: usize,
    name: []const u8,
    registry_base: []const u8,
    cache_key: []const u8,
    cached_json: ?[]const u8 = null,
    fetched_json: ?[]u8 = null,
    decision: ?UpgradeDecision = null,
    err_msg: ?[]u8 = null,
};

const WorkerCtx = struct {
    allocator: Allocator,
    io: Io,
    client: *std.http.Client,
    tasks: []FetchTask,
    deps: []const pubspec.Dependency,
    project_sdk: ?semver.Constraint,
    opts: QueryOptions,
    now_epoch: i64,
    next_idx: std.atomic.Value(usize),
    completed: std.atomic.Value(usize),
    progress_cb: ?*const fn (ctx: ?*anyopaque, done: usize, total: usize) void,
    progress_ctx: ?*anyopaque,
};

fn workerMain(ctx: *WorkerCtx) void {
    while (true) {
        const idx = ctx.next_idx.fetchAdd(1, .monotonic);
        if (idx >= ctx.tasks.len) break;

        var task = &ctx.tasks[idx];
        const dep = ctx.deps[task.dep_index];

        var raw_slice: ?[]const u8 = task.cached_json;
        if (raw_slice == null) {
            const fetched = fetchPackageRaw(
                ctx.allocator,
                ctx.io,
                ctx.client,
                task.registry_base,
                task.name,
                ctx.opts.retry,
            ) catch |err| {
                task.err_msg = std.fmt.allocPrint(ctx.allocator, "{s}", .{@errorName(err)}) catch null;
                task.decision = .{
                    .status = .fetch_error,
                    .error_message = if (task.err_msg) |m| ctx.allocator.dupe(u8, m) catch null else null,
                };
                const done = ctx.completed.fetchAdd(1, .monotonic) + 1;
                if (ctx.progress_cb) |cb| cb(ctx.progress_ctx, done, ctx.tasks.len);
                continue;
            };
            task.fetched_json = fetched;
            raw_slice = fetched;
        }

        const pkg_info = parsePackageJson(ctx.allocator, task.name, raw_slice.?) catch |err| {
            task.err_msg = std.fmt.allocPrint(ctx.allocator, "invalid JSON: {s}", .{@errorName(err)}) catch null;
            task.decision = .{
                .status = .fetch_error,
                .error_message = if (task.err_msg) |m| ctx.allocator.dupe(u8, m) catch null else null,
            };
            const done = ctx.completed.fetchAdd(1, .monotonic) + 1;
            if (ctx.progress_cb) |cb| cb(ctx.progress_ctx, done, ctx.tasks.len);
            continue;
        };
        defer pkg_info.deinit(ctx.allocator);

        task.decision = selectUpgrade(
            ctx.allocator,
            dep,
            pkg_info,
            ctx.project_sdk,
            ctx.opts,
            ctx.now_epoch,
        ) catch .{ .status = .fetch_error };

        const done = ctx.completed.fetchAdd(1, .monotonic) + 1;
        if (ctx.progress_cb) |cb| cb(ctx.progress_ctx, done, ctx.tasks.len);
    }
}

pub fn checkDependencies(
    allocator: Allocator,
    io: Io,
    deps: []const pubspec.Dependency,
    dep_indices: []const usize,
    project_sdk: ?semver.Constraint,
    opts: QueryOptions,
    cache_opt: ?*cache_mod.Cache,
    cache_expiration_secs: i64,
    now_epoch: i64,
    progress_cb: ?*const fn (ctx: ?*anyopaque, done: usize, total: usize) void,
    progress_ctx: ?*anyopaque,
) ![]FetchTask {
    const tasks = try allocator.alloc(FetchTask, dep_indices.len);
    errdefer allocator.free(tasks);

    for (dep_indices, 0..) |dep_idx, i| {
        const dep = deps[dep_idx];
        const reg = resolveRegistryBase(dep, opts);
        const ckey = try std.fmt.allocPrint(allocator, "{s}|{s}", .{ reg, dep.name });
        const cached = if (cache_opt) |c| c.getValid(ckey, now_epoch, cache_expiration_secs) else null;
        tasks[i] = .{
            .dep_index = dep_idx,
            .name = dep.name,
            .registry_base = reg,
            .cache_key = ckey,
            .cached_json = cached,
        };
    }

    if (tasks.len == 0) return tasks;

    var client: std.http.Client = .{
        .allocator = allocator,
        .io = io,
    };
    defer client.deinit();

    var ctx: WorkerCtx = .{
        .allocator = allocator,
        .io = io,
        .client = &client,
        .tasks = tasks,
        .deps = deps,
        .project_sdk = project_sdk,
        .opts = opts,
        .now_epoch = now_epoch,
        .next_idx = std.atomic.Value(usize).init(0),
        .completed = std.atomic.Value(usize).init(0),
        .progress_cb = progress_cb,
        .progress_ctx = progress_ctx,
    };

    const worker_count = @min(@max(opts.concurrency, 1), tasks.len);
    if (worker_count <= 1) {
        workerMain(&ctx);
    } else {
        const threads = try allocator.alloc(std.Thread, worker_count);
        defer allocator.free(threads);

        var spawned: usize = 0;
        for (0..worker_count) |w| {
            threads[w] = std.Thread.spawn(.{}, workerMain, .{&ctx}) catch {
                break;
            };
            spawned += 1;
        }
        if (spawned == 0) {
            workerMain(&ctx);
        } else {
            for (threads[0..spawned]) |t| t.join();
        }
    }

    return tasks;
}

pub fn freeFetchTasks(allocator: Allocator, tasks: []FetchTask) void {
    for (tasks) |t| {
        allocator.free(t.cache_key);
        if (t.fetched_json) |fj| allocator.free(fj);
        if (t.decision) |d| d.deinit(allocator);
        if (t.err_msg) |em| allocator.free(em);
    }
    allocator.free(tasks);
}

test "parsePackageJson and selectUpgrade targets, retracted, cooldown, sdk" {
    const alloc = std.testing.allocator;
    const sample_json =
        \\{
        \\  "name": "http",
        \\  "isDiscontinued": false,
        \\  "latest": {
        \\    "version": "1.3.0",
        \\    "pubspec": {
        \\      "homepage": "https://dart.dev",
        \\      "repository": "https://github.com/dart-lang/http"
        \\    }
        \\  },
        \\  "versions": [
        \\    {"version": "1.1.0", "published": "2024-01-01T00:00:00Z", "pubspec": {"environment": {"sdk": "^3.0.0"}}},
        \\    {"version": "1.1.2", "published": "2024-02-01T00:00:00Z", "pubspec": {"environment": {"sdk": "^3.0.0"}}},
        \\    {"version": "1.2.0", "published": "2024-03-01T00:00:00Z", "pubspec": {"environment": {"sdk": "^3.0.0"}}},
        \\    {"version": "1.2.5", "retracted": true, "published": "2024-04-01T00:00:00Z", "pubspec": {"environment": {"sdk": "^3.0.0"}}},
        \\    {"version": "1.3.0", "published": "2024-05-10T00:00:00Z", "pubspec": {"environment": {"sdk": "^3.3.0"}}},
        \\    {"version": "2.0.0-beta.1", "published": "2024-05-12T00:00:00Z", "pubspec": {"environment": {"sdk": "^3.4.0"}}},
        \\    {"version": "2.0.0", "published": "2024-05-11T00:00:00Z", "pubspec": {"environment": {"sdk": "^4.0.0"}}}
        \\  ]
        \\}
    ;

    const info = try parsePackageJson(alloc, "http", sample_json);
    defer info.deinit(alloc);

    const dep: pubspec.Dependency = .{
        .name = "http",
        .section = .prod,
        .source = .hosted,
        .raw_constraint = "^1.1.0",
        .quote = .none,
        .value_start = 0,
        .value_end = 0,
        .line_number = 1,
    };

    const now_epoch = try time_util.parseIso8601ToEpochSeconds("2024-05-12T12:00:00Z");

    // 1. Default target: latest (1.3.0)
    const d1 = try selectUpgrade(alloc, dep, info, null, .{}, now_epoch);
    defer d1.deinit(alloc);
    try std.testing.expectEqual(DecisionStatus.upgrade, d1.status);
    try std.testing.expectEqualStrings("^1.3.0", d1.new_constraint.?);
    try std.testing.expectEqualStrings("https://github.com/dart-lang/http", d1.repository.?);

    // 2. Patch target: should pick 1.1.2
    const d2 = try selectUpgrade(alloc, dep, info, null, .{ .target = .patch }, now_epoch);
    defer d2.deinit(alloc);
    try std.testing.expectEqualStrings("^1.1.2", d2.new_constraint.?);

    // 3. Cooldown 5 days: 1.3.0 (2.5d old) and 2.0.0 (1.5d old) are within cooldown, so fallback to 1.2.0 (1.2.5 is retracted)
    const d3 = try selectUpgrade(alloc, dep, info, null, .{ .cooldown_secs = 5 * 86400 }, now_epoch);
    defer d3.deinit(alloc);
    try std.testing.expectEqualStrings("^1.2.0", d3.new_constraint.?);
    try std.testing.expectEqualStrings("2.0.0", d3.cooldown_skipped_version.?);

    // 4. Greatest + SDK ^3.4.0: 2.0.0 requires ^4.0.0 so excluded; 2.0.0-beta.1 is compatible and pre auto-enabled!
    const psdk = try semver.Constraint.parse(alloc, "^3.4.0");
    defer psdk.deinit(alloc);
    const d4 = try selectUpgrade(alloc, dep, info, psdk, .{ .target = .greatest, .sdk_check = true }, now_epoch);
    defer d4.deinit(alloc);
    try std.testing.expectEqualStrings("^2.0.0-beta.1", d4.new_constraint.?);

    // 5. Minimal: ^1.1.0 already satisfies 1.3.0 -> up_to_date
    const d5 = try selectUpgrade(alloc, dep, info, null, .{ .minimal = true }, now_epoch);
    defer d5.deinit(alloc);
    try std.testing.expectEqual(DecisionStatus.up_to_date, d5.status);
}
