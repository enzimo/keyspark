//! Keys of one's own that open an app, or bring it to the front if it is
//! open already: ⌃⌘W for Safari. Set in Settings (App Shortcuts) by
//! choosing the app in the panel, then pressing the keys; kept in the
//! app's defaults as JSON. Carbon's hot keys take them from any app
//! (hotkey_mac.zig), so they are the Mac's alone: a PC records no keys.
const std = @import("std");
const nanoui = @import("nanoui");
const Choice = @import("shortcut.zig").Choice;
const prefs = @import("prefs.zig");

pub const max = 24;
const store_key = prefs.app_keys;

pub const Binding = struct {
    choice: Choice,
    name_buf: [96]u8 = undefined,
    name_len: usize = 0,
    path_buf: [1024]u8 = undefined,
    path_len: usize = 0,

    pub fn name(b: *const Binding) []const u8 {
        return b.name_buf[0..b.name_len];
    }

    pub fn path(b: *const Binding) []const u8 {
        return b.path_buf[0..b.path_len];
    }

    fn init(choice: Choice, app_name: []const u8, app_path: []const u8) ?Binding {
        var b: Binding = .{ .choice = choice };
        if (app_path.len == 0 or app_path.len > b.path_buf.len) return null;
        b.name_len = @min(app_name.len, b.name_buf.len);
        @memcpy(b.name_buf[0..b.name_len], app_name[0..b.name_len]);
        b.path_len = app_path.len;
        @memcpy(b.path_buf[0..b.path_len], app_path);
        return b;
    }
};

/// What `put` did.
pub const Put = enum {
    /// A new key for the app.
    added,
    /// The app had another key, or the key opened another app: replaced.
    replaced,
    /// `max` apps have keys already.
    full,
    /// The app's path is longer than one can be.
    invalid,
};

pub const AppKeys = struct {
    items: [max]Binding = undefined,
    n: usize = 0,

    pub fn slice(k: *const AppKeys) []const Binding {
        return k.items[0..k.n];
    }

    /// The binding for `choice`, if one has it.
    pub fn find(k: *const AppKeys, choice: Choice) ?usize {
        for (k.slice(), 0..) |b, i| if (b.choice.eql(choice)) return i;
        return null;
    }

    fn findPath(k: *const AppKeys, app_path: []const u8) ?usize {
        for (k.slice(), 0..) |*b, i| if (std.mem.eql(u8, b.path(), app_path)) return i;
        return null;
    }

    /// `choice` opens the app: the app's old key, and the key's old app,
    /// let go. Kept in the order they were added.
    pub fn put(k: *AppKeys, choice: Choice, app_name: []const u8, app_path: []const u8) Put {
        const b = Binding.init(choice, app_name, app_path) orelse return .invalid;
        var replaced = false;
        if (k.findPath(app_path)) |i| {
            k.remove(i);
            replaced = true;
        }
        if (k.find(choice)) |i| {
            k.remove(i);
            replaced = true;
        }
        if (k.n == max) return .full;
        k.items[k.n] = b;
        k.n += 1;
        return if (replaced) .replaced else .added;
    }

    pub fn remove(k: *AppKeys, i: usize) void {
        if (i >= k.n) return;
        std.mem.copyForwards(Binding, k.items[i .. k.n - 1], k.items[i + 1 .. k.n]);
        k.n -= 1;
    }

    const Kept = struct { key: []const u8 = "", name: []const u8 = "", path: []const u8 = "" };

    /// Those kept; any that can't be read (a key from another machine, a
    /// garbled entry) passed over.
    pub fn load(k: *AppKeys, store: nanoui.kv.Store, gpa: std.mem.Allocator) void {
        k.n = 0;
        const raw = (store.get(gpa, store_key) catch null) orelse return;
        defer gpa.free(raw);
        k.decode(gpa, raw);
    }

    pub fn decode(k: *AppKeys, gpa: std.mem.Allocator, raw: []const u8) void {
        k.n = 0;
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        const list = std.json.parseFromSliceLeaky([]const Kept, arena.allocator(), raw, .{ .ignore_unknown_fields = true }) catch return;
        for (list) |e| {
            const c = Choice.parse(e.key) orelse continue;
            if (k.n == max) break;
            if (k.find(c) != null) continue;
            k.items[k.n] = Binding.init(c, e.name, e.path) orelse continue;
            k.n += 1;
        }
    }

    pub fn save(k: *const AppKeys, store: nanoui.kv.Store, gpa: std.mem.Allocator) void {
        const raw = k.encode(gpa) catch return;
        defer gpa.free(raw);
        store.set(store_key, raw) catch {};
    }

    pub fn encode(k: *const AppKeys, gpa: std.mem.Allocator) ![]u8 {
        var names: [max][32]u8 = undefined;
        var kept: [max]Kept = undefined;
        for (k.slice(), 0..) |*b, i| kept[i] = .{ .key = b.choice.name(&names[i]), .name = b.name(), .path = b.path() };
        return std.json.Stringify.valueAlloc(gpa, kept[0..k.n], .{});
    }
};

test "an app's key is kept, replaced, and read back" {
    if (@import("builtin").os.tag != .macos) return error.SkipZigTest;
    const t = std.testing;
    const ctrl_cmd_w: Choice = .{ .code = 13, .mods = (1 << 12) | (1 << 8), .ch = 'w' };
    const ctrl_cmd_m: Choice = .{ .code = 46, .mods = (1 << 12) | (1 << 8), .ch = 'm' };
    var k: AppKeys = .{};
    try t.expectEqual(Put.added, k.put(ctrl_cmd_w, "Safari", "/Applications/Safari.app"));
    try t.expectEqual(Put.added, k.put(ctrl_cmd_m, "Mail", "/System/Applications/Mail.app"));
    try t.expectEqual(@as(?usize, 0), k.find(ctrl_cmd_w));
    // The same key for another app moves to it; Safari has none now.
    try t.expectEqual(Put.replaced, k.put(ctrl_cmd_w, "Notes", "/System/Applications/Notes.app"));
    try t.expectEqual(@as(usize, 2), k.n);
    try t.expectEqualStrings("Notes", k.items[k.find(ctrl_cmd_w).?].name());
    // A new key for Mail replaces its old one.
    const opt_cmd_m: Choice = .{ .code = 46, .mods = (1 << 11) | (1 << 8), .ch = 'm' };
    try t.expectEqual(Put.replaced, k.put(opt_cmd_m, "Mail", "/System/Applications/Mail.app"));
    try t.expectEqual(@as(?usize, null), k.find(ctrl_cmd_m));
    try t.expectEqual(@as(usize, 2), k.n);

    var mem: nanoui.kv.Memory = .{ .gpa = t.allocator };
    defer mem.deinit();
    k.save(mem.store(), t.allocator);
    var back: AppKeys = .{};
    back.load(mem.store(), t.allocator);
    try t.expectEqual(@as(usize, 2), back.n);
    try t.expectEqualStrings("Notes", back.items[0].name());
    try t.expectEqualStrings("/System/Applications/Notes.app", back.items[0].path());
    try t.expect(back.items[0].choice.eql(ctrl_cmd_w));
    try t.expect(back.items[1].choice.eql(opt_cmd_m));

    back.remove(0);
    try t.expectEqual(@as(usize, 1), back.n);
    try t.expectEqualStrings("Mail", back.items[0].name());

    // Garbled or unusable entries are passed over, not fatal.
    var odd: AppKeys = .{};
    odd.decode(t.allocator, "[{\"key\":\"key:7:0:120\",\"name\":\"X\",\"path\":\"/x.app\"},{\"key\":\"key:13:4352:119\",\"name\":\"Safari\",\"path\":\"/Applications/Safari.app\"},{\"nope\":1}]");
    try t.expectEqual(@as(usize, 1), odd.n);
    odd.decode(t.allocator, "not json");
    try t.expectEqual(@as(usize, 0), odd.n);

    // Full at `max`.
    var full: AppKeys = .{};
    for (0..max) |i| {
        var p: [32]u8 = undefined;
        const c: Choice = .{ .code = @intCast(i), .mods = 1 << 8 };
        try t.expectEqual(Put.added, full.put(c, "A", try std.fmt.bufPrint(&p, "/A{d}.app", .{i})));
    }
    try t.expectEqual(Put.full, full.put(.{ .code = 99, .mods = 1 << 8 }, "B", "/B.app"));
}
