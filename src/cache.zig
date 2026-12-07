const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;

pub const CacheEntry = struct {
    fetched_at: i64,
    body: []const u8,
};

pub const Cache = struct {
    entries: std.StringHashMapUnmanaged(CacheEntry) = .empty,

    pub fn deinit(self: *Cache, allocator: Allocator) void {
        var it = self.entries.iterator();
        while (it.next()) |kv| {
            allocator.free(kv.key_ptr.*);
            allocator.free(kv.value_ptr.body);
        }
        self.entries.deinit(allocator);
    }

    pub fn getValid(self: *const Cache, key: []const u8, now_epoch: i64, expiration_secs: i64) ?[]const u8 {
        const entry = self.entries.get(key) orelse return null;
        if (now_epoch - entry.fetched_at > expiration_secs) return null;
        return entry.body;
    }

    pub fn put(self: *Cache, allocator: Allocator, key: []const u8, fetched_at: i64, body: []const u8) Allocator.Error!void {
        const gop = try self.entries.getOrPut(allocator, key);
        if (!gop.found_existing) {
            gop.key_ptr.* = try allocator.dupe(u8, key);
            gop.value_ptr.* = .{
                .fetched_at = fetched_at,
                .body = try allocator.dupe(u8, body),
            };
        } else {
            allocator.free(gop.value_ptr.body);
            gop.value_ptr.* = .{
                .fetched_at = fetched_at,
                .body = try allocator.dupe(u8, body),
            };
        }
    }

    pub fn load(allocator: Allocator, io: Io, path: []const u8) Cache {
        var cache: Cache = .{};
        const raw = Io.Dir.cwd().readFileAlloc(io, path, allocator, .limited(32 * 1024 * 1024)) catch return cache;
        defer allocator.free(raw);

        var parsed = std.json.parseFromSlice(std.json.Value, allocator, raw, .{}) catch return cache;
        defer parsed.deinit();

        if (parsed.value != .object) return cache;
        const entries_val = parsed.value.object.get("entries") orelse return cache;
        if (entries_val != .object) return cache;

        var it = entries_val.object.iterator();
        while (it.next()) |kv| {
            if (kv.value_ptr.* != .object) continue;
            const fa_val = kv.value_ptr.object.get("fetched_at") orelse continue;
            const body_val = kv.value_ptr.object.get("body") orelse continue;
            if (fa_val != .integer or body_val != .string) continue;
            cache.put(allocator, kv.key_ptr.*, fa_val.integer, body_val.string) catch continue;
        }
        return cache;
    }

    pub fn save(self: *const Cache, allocator: Allocator, io: Io, path: []const u8) !void {
        if (std.fs.path.dirname(path)) |parent| {
            if (parent.len > 0) {
                Io.Dir.cwd().createDirPath(io, parent) catch {};
            }
        }

        var out: Io.Writer.Allocating = .init(allocator);
        defer out.deinit();

        var jw: std.json.Stringify = .{
            .writer = &out.writer,
            .options = .{},
        };

        try jw.beginObject();
        try jw.objectField("entries");
        try jw.beginObject();

        var it = self.entries.iterator();
        while (it.next()) |kv| {
            try jw.objectField(kv.key_ptr.*);
            try jw.beginObject();
            try jw.objectField("fetched_at");
            try jw.write(kv.value_ptr.fetched_at);
            try jw.objectField("body");
            try jw.write(kv.value_ptr.body);
            try jw.endObject();
        }

        try jw.endObject();
        try jw.endObject();

        try Io.Dir.cwd().writeFile(io, .{
            .sub_path = path,
            .data = out.written(),
        });
    }
};

pub fn defaultCachePath(allocator: Allocator, home_dir: ?[]const u8) Allocator.Error![]u8 {
    if (home_dir) |home| {
        return std.fs.path.join(allocator, &.{ home, ".pcu-cache.json" });
    }
    return allocator.dupe(u8, ".pcu-cache.json");
}

pub fn clearCacheFile(io: Io, path: []const u8) void {
    Io.Dir.cwd().deleteFile(io, path) catch {};
}

test "cache put, save, load, expiration, and clear" {
    const alloc = std.testing.allocator;
    const io = std.testing.io;
    const tmp_path = "/tmp/pcu_test_cache_zig.json";
    clearCacheFile(io, tmp_path);
    defer clearCacheFile(io, tmp_path);

    var c1: Cache = .{};
    defer c1.deinit(alloc);

    try c1.put(alloc, "https://pub.dev|http", 1000, "{\"name\":\"http\"}");
    try c1.save(alloc, io, tmp_path);

    var c2 = Cache.load(alloc, io, tmp_path);
    defer c2.deinit(alloc);

    try std.testing.expectEqualStrings("{\"name\":\"http\"}", c2.getValid("https://pub.dev|http", 1200, 600).?);
    try std.testing.expect(c2.getValid("https://pub.dev|http", 2000, 600) == null);

    clearCacheFile(io, tmp_path);
    var c3 = Cache.load(alloc, io, tmp_path);
    defer c3.deinit(alloc);
    try std.testing.expect(c3.getValid("https://pub.dev|http", 1200, 600) == null);
}
