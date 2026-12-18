//! Explicit local choices on this computer: favorites, app aliases, and
//! quicklinks. A rescan can reorder applications, so remember paths and
//! command IDs, never result or index positions. Stored under `keyspark.*`
//! and never uploaded to the optional sync server.
const std = @import("std");
const nanoui = @import("nanoui");
const links = @import("quicklinks.zig");
const results = @import("results.zig");
const system = @import("system_commands.zig");
const prefs = @import("prefs.zig");
const Index = @import("apps.zig").Index;
const eq = std.mem.eql;

const key = prefs.favorites;
pub const max_items = 64;

pub const Item = struct {
    kind: enum { app, file, website, quicklink, system, pane, settings },
    name: []const u8,
    target: []const u8,
    keyword: []const u8 = "",
    pinned: bool = false,

    pub fn valid(item: Item) bool {
        if (item.name.len == 0 or item.name.len > 1024 or item.target.len > 4096) return false;
        if (item.keyword.len != 0 and !links.validKeyword(item.keyword)) return false;
        return switch (item.kind) {
            .quicklink => item.keyword.len > 0 and links.valid(item.target),
            .website => links.valid(item.target),
            .file => std.fs.path.isAbsolute(item.target) and std.mem.findScalar(u8, item.target, 0) == null,
            else => true,
        };
    }

    pub fn same(a: Item, b: Item) bool {
        if (a.kind != b.kind) return false;
        return if (a.kind == .quicklink) std.ascii.eqlIgnoreCase(a.keyword, b.keyword) else eq(u8, a.target, b.target);
    }

    fn row(item: Item, i: usize, ix: *const Index) ?results.Row {
        switch (item.kind) {
            // Both apps and discovered System Settings panes live in Index.apps by path.
            .app, .pane => return .{ .kind = .app, .app = ix.findPath(item.target) orelse return null },
            .system => {
                const id = std.meta.stringToEnum(system.Id, item.target) orelse return null;
                if (!system.available(id)) return null;
                return .{ .kind = .system, .app = @intFromEnum(id) };
            },
            .settings => return .{ .kind = .settings },
            .file, .website, .quicklink => return .{ .kind = .saved, .app = @intCast(i) },
        }
    }
};

const starters = [_]Item{
    .{ .kind = .quicklink, .name = "GitHub", .keyword = "gh", .target = "https://github.com/search?q={query}" },
    .{ .kind = .quicklink, .name = "YouTube", .keyword = "yt", .target = "https://www.youtube.com/results?search_query={query}" },
};

pub const Library = struct {
    items: []const Item = &.{},
    owned: ?std.json.Parsed([]const Item) = null,

    pub fn deinit(lib: *Library) void {
        if (lib.owned) |parsed| parsed.deinit();
        lib.* = .{};
    }

    fn parse(gpa: std.mem.Allocator, data: []const u8) !Library {
        const parsed = try std.json.parseFromSlice([]const Item, gpa, data, .{ .allocate = .alloc_always });
        errdefer parsed.deinit();
        if (parsed.value.len > max_items) return error.Full;
        for (parsed.value) |item| if (!item.valid()) return error.Invalid;
        return .{ .items = parsed.value, .owned = parsed };
    }

    pub fn load(kv: nanoui.kv.Store, gpa: std.mem.Allocator) Library {
        const data = (kv.get(gpa, key) catch return .{}) orelse return .{ .items = &starters };
        defer gpa.free(data);
        return parse(gpa, data) catch .{};
    }

    pub fn find(lib: Library, target: Item) ?usize {
        for (lib.items, 0..) |item, i| if (item.same(target)) return i;
        return null;
    }

    /// Build a replacement before freeing anything. The editor can borrow
    /// the old name/target; a failed write leaves the old choices intact.
    pub fn change(lib: *Library, gpa: std.mem.Allocator, kv: ?nanoui.kv.Store, at: ?usize, value: ?Item) !void {
        var next: [max_items]Item = undefined;
        var n: usize = 0;
        var pins: usize = 0;
        for (lib.items, 0..) |item, i| {
            if (at == i) continue;
            if (value) |v| if (v.keyword.len > 0 and std.ascii.eqlIgnoreCase(v.keyword, item.keyword)) return error.InUse;
            if (item.pinned) pins += 1;
            next[n] = item;
            n += 1;
        }
        if (value) |v| {
            if (!v.valid()) return error.Invalid;
            if (n == next.len) return error.Full;
            if (v.pinned and pins >= results.max_apps) return error.PinLimit;
            const i = at orelse n;
            std.mem.copyBackwards(Item, next[i + 1 .. n + 1], next[i..n]);
            next[i] = v;
            n += 1;
        }
        const data = try std.json.Stringify.valueAlloc(gpa, next[0..n], .{});
        defer gpa.free(data);
        var updated = try parse(gpa, data);
        errdefer updated.deinit();
        if (kv) |store| try store.set(key, data);
        lib.deinit();
        lib.* = updated;
    }

    pub fn terms(query: []const u8) []const u8 {
        var words = std.mem.tokenizeAny(u8, query, " \t");
        _ = words.next();
        return std.mem.trim(u8, words.rest(), " \t");
    }

    pub fn exact(lib: Library, query: []const u8) ?usize {
        var words = std.mem.tokenizeAny(u8, query, " \t");
        const keyword = words.next() orelse return null;
        for (lib.items, 0..) |item, i| {
            if (!std.ascii.eqlIgnoreCase(keyword, item.keyword)) continue;
            if (words.next() != null and (item.kind != .quicklink or std.mem.find(u8, item.target, "{query}") == null)) return null;
            return i;
        }
        return null;
    }

    /// Keep the existing result budget and keyboard numbering. A pinned app
    /// need not be repeated in Suggestions, nor an alias in Applications.
    pub fn apply(lib: Library, res: *results.Results, ix: *const Index, query: []const u8) void {
        if (lib.items.len == 0 or res.scoped) return;
        var rows: [results.max_rows]results.Row = undefined;
        var n: usize = 0;
        if (res.suggested) {
            for (lib.items, 0..) |item, i| {
                if (!item.pinned or n == results.max_apps) continue;
                rows[n] = item.row(i, ix) orelse continue;
                n += 1;
            }
            res.pins = n;
        } else if (lib.exact(query)) |i| {
            rows[0] = lib.items[i].row(i, ix) orelse return;
            n = 1;
            if (rows[0].kind == .saved) {
                // This query is addressed to one site, not to Google.
                res.rows[0] = rows[0];
                res.n = 1;
                return;
            }
        }
        if (n == 0) return;
        const added = n;
        outer: for (res.slice()) |r| {
            if (n == rows.len) break;
            if (r.kind == .app) for (rows[0..added]) |p| {
                if (p.kind == .app and p.app == r.app) continue :outer;
            };
            rows[n] = r;
            n += 1;
        }
        @memcpy(res.rows[0..n], rows[0..n]);
        res.n = n;
    }
};

test "favorites, aliases and quicklinks persist under keyspark.favorites.v1" {
    const t = std.testing;
    var mem: nanoui.kv.Memory = .{ .gpa = t.allocator };
    defer mem.deinit();
    const kv = mem.store();

    var lib = Library.load(kv, t.allocator);
    defer lib.deinit();
    try t.expectEqual(@as(usize, 2), lib.items.len);
    try t.expectEqual(@as(?usize, 0), lib.exact("gh nanoui"));
    try t.expectEqualStrings("nanoui", Library.terms("gh nanoui"));

    try lib.change(t.allocator, kv, null, .{
        .kind = .app,
        .name = "Safari",
        .target = "/Applications/Safari.app",
        .keyword = "sf",
        .pinned = true,
    });
    try t.expect(kv.has(prefs.favorites));
    try t.expectError(error.InUse, lib.change(t.allocator, kv, null, .{
        .kind = .quicklink,
        .name = "Duplicate",
        .target = "https://example.org/?q={query}",
        .keyword = "SF",
    }));

    var reloaded = Library.load(kv, t.allocator);
    defer reloaded.deinit();
    try t.expectEqual(@as(usize, 3), reloaded.items.len);
    try t.expectEqual(@as(?usize, 2), reloaded.exact("sf"));
    try t.expect(reloaded.exact("sf extra") == null);
}
