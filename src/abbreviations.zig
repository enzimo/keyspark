//! Query-specific choices, local to this computer. Global searches and
//! individual folders learn separately. Explicit assignments always win.
const std = @import("std");
const nanoui = @import("nanoui");
const apps = @import("apps.zig");
const search = @import("search.zig");
const prefs = @import("prefs.zig");

pub const store_key = prefs.abbreviations;
pub const max_entries = 512;
pub const max_manual = 64;
const max_choices = 8;

pub const Entry = struct {
    query: []const u8,
    scope: []const u8,
    target: []const u8,
    name: []const u8,
    kind: apps.Kind,
    manual: bool = false,
    uses: u32 = 0,
    last: u64 = 0,
};

pub const Matches = struct {
    entries: [max_choices + 1]*const Entry = undefined,
    n: usize = 0,

    pub fn preference(m: *const Matches, target: []const u8) search.Preference {
        var best: search.Preference = .{};
        for (m.entries[0..m.n]) |e| if (std.mem.eql(u8, e.target, target)) {
            best.manual = best.manual or e.manual;
            best.uses = @max(best.uses, e.uses);
            best.last = @max(best.last, e.last);
        };
        return best;
    }
};

pub const Book = struct {
    gpa: std.mem.Allocator,
    kv: ?nanoui.kv.Store = null,
    entries: std.ArrayList(Entry) = .empty,
    serial: u64 = 0,
    persist_failed: bool = false,

    pub fn deinit(b: *Book) void {
        for (b.entries.items) |e| b.free(e);
        b.entries.deinit(b.gpa);
    }

    fn free(b: *Book, e: Entry) void {
        b.gpa.free(e.query);
        b.gpa.free(e.scope);
        b.gpa.free(e.target);
        b.gpa.free(e.name);
    }

    pub fn load(b: *Book) void {
        const kv = b.kv orelse return;
        const body = (kv.get(b.gpa, store_key) catch null) orelse return;
        defer b.gpa.free(body);
        if (body.len > 6 * 1024 * 1024) return;
        const Saved = struct { v: u8, entries: []const Entry };
        const parsed = std.json.parseFromSlice(Saved, b.gpa, body, .{ .ignore_unknown_fields = true }) catch return;
        defer parsed.deinit();
        if (parsed.value.v != 1 or parsed.value.entries.len > max_entries) return;
        for (parsed.value.entries) |e| {
            if (!valid(e.scope, e.query, e.target, e.name)) continue;
            const i = b.ensure(e.scope, e.query, e.target, e.name, e.kind, e.manual) catch continue;
            b.entries.items[i].uses = e.uses;
            b.entries.items[i].last = e.last;
            b.serial = @max(b.serial, e.last);
        }
    }

    pub fn save(b: *const Book) !void {
        const kv = b.kv orelse return;
        const body = try std.json.Stringify.valueAlloc(b.gpa, .{ .v = @as(u8, 1), .entries = b.entries.items }, .{});
        defer b.gpa.free(body);
        try kv.set(store_key, body);
    }

    pub fn matches(b: *const Book, scope: []const u8, query: []const u8) Matches {
        var m: Matches = .{};
        const q = std.mem.trim(u8, query, " \t\r\n");
        if (q.len == 0) return m;
        for (b.entries.items) |*e| if ((std.mem.eql(u8, e.scope, scope) or (e.manual and e.scope.len == 0 and std.mem.eql(u8, std.fs.path.dirname(e.target) orelse "", scope))) and std.ascii.eqlIgnoreCase(e.query, q)) {
            if (m.n == m.entries.len) break;
            m.entries[m.n] = e;
            m.n += 1;
        };
        return m;
    }

    pub fn hasManualTarget(b: *const Book, path: []const u8) bool {
        for (b.entries.items) |e| if (e.manual and e.scope.len == 0 and std.mem.eql(u8, e.target, path)) return true;
        return false;
    }

    pub fn learn(b: *Book, scope: []const u8, query: []const u8, item: apps.App) void {
        const i = b.ensure(scope, query, item.path, item.name, item.kind, false) catch return;
        b.serial +|= 1;
        b.entries.items[i].uses +|= 1;
        b.entries.items[i].last = b.serial;
        b.save() catch {
            b.persist_failed = true;
            return;
        };
        b.persist_failed = false;
    }

    pub fn assign(b: *Book, query: []const u8, item: apps.App) !void {
        var next = try b.clone();
        errdefer next.deinit();
        _ = try next.ensure("", query, item.path, item.name, item.kind, true);
        try next.save();
        b.replace(next);
    }

    pub fn remove(b: *Book, i: usize) void {
        if (i >= b.entries.items.len) return;
        b.free(b.entries.orderedRemove(i));
    }

    pub fn forget(b: *Book, i: usize) !void {
        var next = try b.clone();
        errdefer next.deinit();
        next.remove(i);
        try next.save();
        b.replace(next);
    }

    pub fn forgetLearned(b: *Book) !void {
        var next = try b.clone();
        errdefer next.deinit();
        var i = next.entries.items.len;
        while (i > 0) {
            i -= 1;
            if (!next.entries.items[i].manual) next.remove(i) else {
                next.entries.items[i].uses = 0;
                next.entries.items[i].last = 0;
            }
        }
        try next.save();
        b.replace(next);
    }

    fn clone(b: *const Book) !Book {
        var next: Book = .{ .gpa = b.gpa };
        errdefer next.deinit();
        for (b.entries.items) |e| {
            const i = try next.ensure(e.scope, e.query, e.target, e.name, e.kind, e.manual);
            next.entries.items[i].uses = e.uses;
            next.entries.items[i].last = e.last;
        }
        next.serial = b.serial;
        next.kv = b.kv;
        return next;
    }

    fn replace(b: *Book, next: Book) void {
        var old = b.*;
        b.* = next;
        old.deinit();
    }

    /// Explicit global assignments can refer to a file selected while
    /// browsing beyond catalog depth. Add only that item, if it exists.
    pub fn addTargets(b: *const Book, ix: *apps.Index, io: std.Io) void {
        for (b.entries.items) |e| {
            if (!e.manual or e.scope.len != 0) continue;
            addTarget(ix, io, .{ .name = e.name, .path = e.target, .folder = "", .kind = e.kind });
        }
    }

    /// Called on the main thread before spawning a job. Strings belong
    /// to the job's arena, so editing preferences cannot race the worker.
    pub fn snapshotTargets(b: *const Book, arena: std.mem.Allocator) ![]const apps.App {
        var list: std.ArrayList(apps.App) = .empty;
        for (b.entries.items) |e| {
            if (!e.manual or e.scope.len != 0 or !std.fs.path.isAbsolute(e.target)) continue;
            try list.append(arena, .{ .name = try arena.dupe(u8, e.name), .path = try arena.dupe(u8, e.target), .folder = "", .kind = e.kind });
        }
        return list.items;
    }

    fn ensure(b: *Book, scope: []const u8, query: []const u8, target: []const u8, name: []const u8, kind: apps.Kind, manual: bool) !usize {
        const q = std.mem.trim(u8, query, " \t\r\n");
        if (!valid(scope, q, target, name)) return error.InvalidAbbreviation;
        var existing: ?usize = null;
        var same: usize = 0;
        var pinned: usize = 0;
        var replacing_manual = false;
        for (b.entries.items, 0..) |e, i| {
            if (e.manual) pinned += 1;
            if (!std.mem.eql(u8, e.scope, scope) or !std.ascii.eqlIgnoreCase(e.query, q)) continue;
            same += 1;
            if (e.manual) replacing_manual = true;
            if (std.mem.eql(u8, e.target, target)) existing = i;
        }
        if (manual and !replacing_manual and pinned >= max_manual) return error.TooManyAbbreviations;
        if (existing) |i| {
            if (manual) {
                for (b.entries.items) |*e| if (std.mem.eql(u8, e.scope, scope) and std.ascii.eqlIgnoreCase(e.query, q)) {
                    e.manual = false;
                };
                b.entries.items[i].manual = true;
            }
            return i;
        }
        const key = try std.ascii.allocLowerString(b.gpa, q);
        errdefer b.gpa.free(key);
        const parent = try b.gpa.dupe(u8, scope);
        errdefer b.gpa.free(parent);
        const path = try b.gpa.dupe(u8, target);
        errdefer b.gpa.free(path);
        const title = try b.gpa.dupe(u8, name);
        errdefer b.gpa.free(title);
        try b.entries.ensureUnusedCapacity(b.gpa, 1);
        if (same >= max_choices or b.entries.items.len >= max_entries) {
            var victim: ?usize = null;
            for (b.entries.items, 0..) |e, i| {
                if (e.manual) continue;
                if (same >= max_choices and (!std.mem.eql(u8, e.scope, scope) or !std.ascii.eqlIgnoreCase(e.query, q))) continue;
                if (victim == null or e.last < b.entries.items[victim.?].last) victim = i;
            }
            b.remove(victim orelse return error.TooManyAbbreviations);
        }
        if (manual) for (b.entries.items) |*e| if (std.mem.eql(u8, e.scope, scope) and std.ascii.eqlIgnoreCase(e.query, q)) {
            e.manual = false;
        };
        const i = b.entries.items.len;
        b.entries.appendAssumeCapacity(.{ .query = key, .scope = parent, .target = path, .name = title, .kind = kind, .manual = manual });
        return i;
    }
};

pub fn addTarget(ix: *apps.Index, io: std.Io, item: apps.App) void {
    if (ix.paths.contains(item.path) or !std.fs.path.isAbsolute(item.path)) return;
    const stat = std.Io.Dir.cwd().statFile(io, item.path, .{ .follow_symlinks = false }) catch return;
    if (stat.kind != .file and stat.kind != .directory) return;
    if (stat.kind == .file and item.kind != .file) return;
    if (stat.kind == .directory and item.kind != .folder and item.kind != .app) return;
    ix.addExact(item.name, item.path, std.fs.path.dirname(item.path) orelse "", item.kind) catch {};
}

fn valid(scope: []const u8, query: []const u8, target: []const u8, name: []const u8) bool {
    if (query.len == 0 or query.len > 64 or scope.len >= 4096 or target.len == 0 or target.len >= 4096 or name.len == 0 or name.len > 512) return false;
    if (std.mem.indexOfScalar(u8, query, '/') != null) return false;
    for ([_][]const u8{ query, scope, target, name }) |s| if (std.mem.indexOfScalar(u8, s, 0) != null) return false;
    for (query) |ch| if (ch < 32 or ch == 127) return false;
    return true;
}
