//! Folders searched on this computer. The selected root, its children,
//! and its grandchildren are indexed. Links and package contents are not.
const std = @import("std");
const builtin = @import("builtin");
const nanoui = @import("nanoui");
const apps = @import("apps.zig");
const prefs = @import("prefs.zig");

pub const max = 32;
pub const max_path = 4096;
pub const store_key = prefs.folders;
pub const default_roots = [_][]const u8{
    "/Applications",
    "/System/Applications",
    "/System/Library/CoreServices/Applications",
};

pub const Folder = struct {
    buf: [max_path]u8 = undefined,
    len: usize = 0,

    pub fn path(f: *const Folder) []const u8 {
        return f.buf[0..f.len];
    }
};

pub const Added = enum { added, duplicate, full, invalid, unavailable };

pub const Folders = struct {
    items: [max]Folder = undefined,
    n: usize = 0,

    pub fn slice(f: *const Folders) []const Folder {
        return f.items[0..f.n];
    }

    /// An empty saved list deliberately disables folder search defaults.
    pub fn load(f: *Folders, kv: nanoui.kv.Store, gpa: std.mem.Allocator, home: ?[]const u8) void {
        f.n = 0;
        if (kv.get(gpa, store_key) catch null) |body| {
            defer gpa.free(body);
            const parsed = std.json.parseFromSlice([]const []const u8, gpa, body, .{}) catch return f.defaults(home);
            defer parsed.deinit();
            for (parsed.value) |p| _ = f.put(p);
            return;
        }
        f.defaults(home);
    }

    fn defaults(f: *Folders, home: ?[]const u8) void {
        if (builtin.os.tag != .macos) return;
        for (default_roots) |p| _ = f.put(p);
        if (home) |h| {
            var buf: [max_path]u8 = undefined;
            _ = f.put(std.fmt.bufPrint(&buf, "{s}/Applications", .{h}) catch return);
        }
    }

    /// Used when loading paths too: an unmounted volume stays in the list.
    pub fn put(f: *Folders, path_in: []const u8) Added {
        if (!std.fs.path.isAbsolute(path_in) or path_in.len >= max_path or std.mem.indexOfScalar(u8, path_in, 0) != null) return .invalid;
        var p = path_in;
        const root_len: usize = if (builtin.os.tag == .windows) 3 else 1;
        while (p.len > root_len and (p[p.len - 1] == '/' or (builtin.os.tag == .windows and p[p.len - 1] == '\\'))) p = p[0 .. p.len - 1];
        for (f.slice()) |have| if (std.mem.eql(u8, have.path(), p)) return .duplicate;
        if (f.n == max) return .full;
        @memcpy(f.items[f.n].buf[0..p.len], p);
        f.items[f.n].len = p.len;
        f.n += 1;
        return .added;
    }

    /// Checks the root without following its final component if it is a
    /// symlink. A real path also collapses overlapping spellings.
    pub fn add(f: *Folders, io: std.Io, path: []const u8) Added {
        if (!std.fs.path.isAbsolute(path)) return .invalid;
        var dir = std.Io.Dir.cwd().openDir(io, path, .{ .iterate = true, .follow_symlinks = false }) catch return .unavailable;
        defer dir.close(io);
        if (isPackage(path)) return .invalid;
        var buf: [max_path]u8 = undefined;
        const len = dir.realPath(io, &buf) catch return .unavailable;
        return f.put(buf[0..len]);
    }

    pub fn remove(f: *Folders, i: usize) void {
        if (i >= f.n) return;
        for (i..f.n - 1) |j| f.items[j] = f.items[j + 1];
        f.n -= 1;
    }

    pub fn save(f: *const Folders, kv: nanoui.kv.Store, gpa: std.mem.Allocator) !void {
        var paths: [max][]const u8 = undefined;
        for (f.slice(), 0..) |p, i| paths[i] = p.path();
        const body = try std.json.Stringify.valueAlloc(gpa, paths[0..f.n], .{});
        defer gpa.free(body);
        try kv.set(store_key, body);
    }
};

/// Bounds work as well as depth, including hidden files and links which
/// were examined but not indexed. One budget covers every selected root.
pub const max_entries = 20_000;
pub const Scan = struct {
    depth: u8 = 2,
    remaining: usize = max_entries,
    limited: bool = false,
    unavailable: usize = 0,
    cancel: ?*const std.atomic.Value(bool) = null,

    fn cancelled(s: *const Scan) bool {
        return if (s.cancel) |flag| flag.load(.acquire) else false;
    }

    pub fn run(s: *Scan, ix: *apps.Index, io: std.Io, folders: *const Folders) void {
        for (folders.slice()) |f| {
            if (s.cancelled()) return;
            if (s.remaining == 0) {
                s.limited = true;
                break;
            }
            const path = f.path();
            var dir = std.Io.Dir.cwd().openDir(io, path, .{ .iterate = true, .follow_symlinks = false }) catch {
                s.unavailable += 1;
                continue;
            };
            defer dir.close(io);
            if (isPackage(path)) continue;
            const base = std.fs.path.basename(path);
            ix.addEntry(if (base.len > 0) base else path, path, std.fs.path.dirname(path) orelse "", .folder) catch return;
            s.walk(ix, io, dir, path, s.depth);
        }
    }

    fn walk(s: *Scan, ix: *apps.Index, io: std.Io, dir: std.Io.Dir, path: []const u8, depth: u8) void {
        var it = dir.iterate();
        var buf: [max_path]u8 = undefined;
        while (it.next(io) catch null) |e| {
            if (s.cancelled()) return;
            if (s.remaining == 0) {
                s.limited = true;
                return;
            }
            s.remaining -= 1;
            if (e.name.len == 0 or e.name[0] == '.' or e.kind == .sym_link) continue;
            const kind = if (e.kind == .unknown) (dir.statFile(io, e.name, .{ .follow_symlinks = false }) catch continue).kind else e.kind;
            if (kind != .file and kind != .directory) continue;
            const full = std.fmt.bufPrint(&buf, "{s}{s}{s}", .{ path, if (std.mem.endsWith(u8, path, "/")) "" else "/", e.name }) catch continue;
            const app = kind == .directory and std.ascii.endsWithIgnoreCase(e.name, ".app");
            ix.addEntry(if (app) e.name[0 .. e.name.len - 4] else e.name, full, path, if (app) .app else if (kind == .directory) .folder else .file) catch return;
            if (kind != .directory or depth <= 1 or isPackage(full)) continue;
            // Relative to the open parent, with no symlink following: a
            // directory replaced by a link during the scan isn't entered.
            var child = dir.openDir(io, e.name, .{ .iterate = true, .follow_symlinks = false }) catch continue;
            defer child.close(io);
            s.walk(ix, io, child, full, depth - 1);
        }
    }
};

pub fn isPackage(path: []const u8) bool {
    // These are opaque on every platform, including in scanner tests.
    for ([_][]const u8{ ".app", ".bundle", ".framework", ".plugin", ".appex", ".prefPane", ".photoslibrary", ".pages", ".numbers", ".key" }) |suffix|
        if (std.ascii.endsWithIgnoreCase(path, suffix)) return true;
    if (builtin.os.tag == .macos) {
        // Apple explicitly supports this method on background threads:
        // https://developer.apple.com/documentation/appkit/nsworkspace/isfilepackage(atpath:)
        const objc = nanoui.objc;
        const pool = objc.Pool.push();
        defer pool.pop();
        const ws = objc.msg(objc.Object, objc.class("NSWorkspace"), "sharedWorkspace", .{});
        return objc.msg(objc.BOOL, ws, "isFilePackageAtPath:", .{objc.nsString(path)});
    }
    return false;
}
