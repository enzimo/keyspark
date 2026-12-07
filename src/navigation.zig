//! A displayed folder path is separate from its real filesystem path.
//! Browser results borrow a single, asynchronously populated directory.
const std = @import("std");
const apps = @import("apps.zig");
const search = @import("search.zig");
const abbreviations = @import("abbreviations.zig");

pub const max_path = 4096;

pub const Accepted = struct {
    text_buf: [max_path]u8 = undefined,
    text_len: usize = 0,
    path_buf: [max_path]u8 = undefined,
    path_len: usize = 0,

    pub fn set(a: *Accepted, text: []const u8, path: []const u8) void {
        if (text.len >= max_path or path.len >= max_path) return;
        @memcpy(a.text_buf[0..text.len], text);
        @memcpy(a.path_buf[0..path.len], path);
        a.text_len = text.len;
        a.path_len = path.len;
    }

    pub fn matches(a: *const Accepted, query: []const u8, path: []const u8) bool {
        return a.text_len > 0 and std.ascii.eqlIgnoreCase(a.text_buf[0..a.text_len], query) and std.mem.eql(u8, a.path_buf[0..a.path_len], path);
    }
};

pub const State = struct {
    active: bool = false,
    loading: bool = false,
    index: ?*apps.Index = null,
    path_buf: [max_path]u8 = undefined,
    path_len: usize = 0,
    prefix_buf: [max_path]u8 = undefined,
    prefix_len: usize = 0,
    note: []const u8 = "",
    status: []const u8 = "",
    count: usize = 0,

    pub fn path(s: *const State) []const u8 {
        return s.path_buf[0..s.path_len];
    }
    pub fn prefix(s: *const State) []const u8 {
        return s.prefix_buf[0..s.prefix_len];
    }

    pub fn set(s: *State, path_in: []const u8, prefix_in: []const u8) bool {
        if (path_in.len >= max_path or prefix_in.len >= max_path or prefix_in.len == 0) return false;
        std.mem.copyForwards(u8, s.path_buf[0..path_in.len], path_in);
        std.mem.copyForwards(u8, s.prefix_buf[0..prefix_in.len], prefix_in);
        s.path_len = path_in.len;
        s.prefix_len = prefix_in.len;
        s.active = true;
        s.loading = true;
        s.index = null;
        s.note = "Loading folder…";
        s.status = "";
        s.count = 0;
        return true;
    }

    pub fn clear(s: *State) void {
        s.active = false;
        s.loading = false;
        s.index = null;
        s.path_len = 0;
        s.prefix_len = 0;
        s.note = "";
        s.status = "";
        s.count = 0;
    }

    pub fn containsQuery(s: *const State, query: []const u8) bool {
        return s.active and std.ascii.startsWithIgnoreCase(query, s.prefix());
    }

    pub fn leaf(s: *const State, query: []const u8) []const u8 {
        return if (s.containsQuery(query)) query[s.prefix_len..] else query;
    }
};

pub const Ranking = struct {
    index: *const apps.Index,
    choices: abbreviations.Matches = .{},
    scope: []const u8 = "",
    folders_only: bool = false,
    accepted: ?*const Accepted = null,
    query: []const u8 = "",

    pub fn options(r: *const Ranking) search.Options {
        return .{ .ctx = r, .preference = preference, .filter = filter, .alternative = alternative, .allow_empty = r.scope.len > 0 };
    }

    fn alternative(ctx: *const anyopaque, query: []const u8, i: usize) ?search.Match {
        const r: *const Ranking = @ptrCast(@alignCast(ctx));
        const item = r.index.apps.items[i];
        return if (item.kind == .setting) @import("settings_panes.zig").match(query, item.path) else null;
    }

    fn preference(ctx: *const anyopaque, i: usize) search.Preference {
        const r: *const Ranking = @ptrCast(@alignCast(ctx));
        const path = r.index.apps.items[i].path;
        if (r.accepted) |a| if (a.matches(r.query, path)) return .{ .manual = true, .uses = std.math.maxInt(u32), .last = std.math.maxInt(u64) };
        return r.choices.preference(path);
    }

    fn filter(ctx: *const anyopaque, i: usize) bool {
        const r: *const Ranking = @ptrCast(@alignCast(ctx));
        const item = r.index.apps.items[i];
        if (r.folders_only and item.kind != .folder) return false;
        if (r.scope.len > 0 and !std.mem.eql(u8, std.fs.path.dirname(item.path) orelse "", r.scope)) return false;
        return !std.mem.eql(u8, item.path, r.scope);
    }
};
