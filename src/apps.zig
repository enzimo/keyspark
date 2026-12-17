//! The apps Nanolight finds: on the Mac every `.app` in the usual folders
//! (and one folder down, for Utilities and suites), named without `.app`;
//! on Linux the desktop entries (apps_linux.zig), on Windows the Start
//! menu's shortcuts (apps_win.zig). Sorted and without duplicates. How often each was opened is kept in the
//! app's defaults and lifts it in the ranking. Icons are asked of the
//! system only for the rows on screen, and kept.
const std = @import("std");
const builtin = @import("builtin");
const nanoui = @import("nanoui");
const mac = builtin.os.tag == .macos;
const objc = nanoui.objc;

pub const App = struct {
    name: []const u8,
    path: []const u8,
    /// The folder it is in, as the row shows it: "Applications", "Utilities".
    folder: []const u8,
    kind: Kind = .app,
    /// The file it is (scan time): a rescan takes the icon of an app still
    /// the same file, not of one reinstalled at its path.
    inode: std.Io.File.INode = 0,
};

pub const Kind = enum {
    command,
    app,
    folder,
    file,
    setting,

    pub fn action(k: Kind) []const u8 {
        return switch (k) {
            .command => "Run Command",
            .app => "Open Application",
            .folder => "Open Folder",
            .file => "Open File",
            .setting => "Open System Setting",
        };
    }
};

/// Where apps are, in the order a name is first taken from.
pub const roots = @import("folders.zig").default_roots ++ [_][]const u8{
    // /Applications/Safari.app is a symlink on modern macOS. Discover
    // its real bundle here while keeping all folder walks link-free.
    "/System/Cryptexes/App/System/Applications",
};

/// Shown with an empty query before anything was opened.
pub const default_starters: []const []const u8 = switch (builtin.os.tag) {
    .macos => &.{ "Safari", "Notes", "Calendar", "System Settings", "Finder" },
    .windows => &.{ "File Explorer", "Microsoft Edge", "Settings", "Notepad", "Calculator" },
    else => &.{ "Files", "Firefox", "Terminal", "Settings", "Text Editor" },
};

/// Finds this machine's apps.
pub fn scanSystem(ix: *Index, io: std.Io, env: *const std.process.Environ.Map) void {
    collect(ix, io, env, null);
    ix.sort();
}

/// `scanSystem`'s apps, unsorted (a caller adding more sorts once).
pub fn collect(ix: *Index, io: std.Io, env: *const std.process.Environ.Map, _: ?*const Index) void {
    switch (builtin.os.tag) {
        .macos => {
            ix.scanFrom(io, env.get("HOME"));
            @import("system_settings.zig").scan(ix, io, env.get("HOME"));
        },
        .windows => @import("apps_win.zig").scan(ix, io, env),
        else => @import("apps_linux.zig").scan(ix, io),
    }
    ix.seen.named = now(io);
}

/// What a scan looked at: each folder it listed and file it read, as it
/// was (date, size, inode; none if it wasn't there), noted before it was
/// read. Finding them all as they were (`Index.stale`), a scan would find
/// the same rows. `Index.due` asks for a full scan every few minutes for
/// changes directory mtimes cannot see.
pub const Seen = struct {
    marks: std.ArrayList(Mark) = .empty,
    paths: std.ArrayList(u8) = .empty,
    /// When every entry was last checked (`now`).
    named: i96 = 0,

    const Mark = struct { at: u32, len: u32, stamp: ?Stamp };

    fn path(seen: *const Seen, m: Mark) []const u8 {
        return seen.paths.items[m.at..][0..m.len];
    }

    fn deinit(seen: *Seen, gpa: std.mem.Allocator) void {
        seen.marks.deinit(gpa);
        seen.paths.deinit(gpa);
    }
};

const Stamp = struct { mtime: i96, size: u64, inode: std.Io.File.INode };

fn stampOf(io: std.Io, path: []const u8) ?Stamp {
    const st = std.Io.Dir.cwd().statFile(io, path, .{}) catch return null;
    return .{ .mtime = st.mtime.nanoseconds, .size = st.size, .inode = st.inode };
}

/// A full scan's age at which `Index.due` asks for another.
pub const recheck_ns: i96 = 5 * std.time.ns_per_min;

fn now(io: std.Io) i96 {
    return std.Io.Timestamp.now(io, .awake).nanoseconds;
}

/// Opens an app found by `scanSystem` (or a file, a folder).
pub fn launch(io: std.Io, path: []const u8) bool {
    if (mac and std.mem.startsWith(u8, path, "x-apple.systempreferences:")) return nanoui.shell.openUrl(path);
    if (builtin.os.tag == .linux and std.mem.endsWith(u8, path, ".desktop")) return @import("apps_linux.zig").launch(io, path);
    if (mac and std.mem.endsWith(u8, path, ".app")) {
        openApp(path);
        return true;
    }
    return nanoui.shell.openPath(path);
}

pub const Icon = struct { png: []u8 };

pub const Index = struct {
    gpa: std.mem.Allocator,
    arena: std.heap.ArenaAllocator,
    apps: std.ArrayList(App) = .empty,
    /// The names alone, for `search.rank`.
    names: std.ArrayList([]const u8) = .empty,
    /// Times each was opened.
    launches: std.ArrayList(u16) = .empty,
    icons: std.AutoHashMapUnmanaged(u32, ?Icon) = .empty,
    paths: std.StringHashMapUnmanaged(void) = .empty,
    /// Listed with an empty query before anything was opened.
    starters: []const []const u8 = default_starters,
    seen: Seen = .{},

    pub fn init(gpa: std.mem.Allocator) Index {
        return .{ .gpa = gpa, .arena = .init(gpa) };
    }

    pub fn deinit(ix: *Index) void {
        var it = ix.icons.valueIterator();
        while (it.next()) |v| if (v.*) |i| ix.gpa.free(i.png);
        ix.icons.deinit(ix.gpa);
        ix.paths.deinit(ix.gpa);
        ix.apps.deinit(ix.gpa);
        ix.names.deinit(ix.gpa);
        ix.launches.deinit(ix.gpa);
        ix.seen.deinit(ix.gpa);
        ix.arena.deinit();
    }

    /// Notes `path` as it is now, before a scan lists or reads it (`Seen`).
    pub fn saw(ix: *Index, io: std.Io, path: []const u8) void {
        const seen = &ix.seen;
        const at = seen.paths.items.len;
        seen.paths.appendSlice(ix.gpa, path) catch return;
        seen.marks.append(ix.gpa, .{ .at = @intCast(at), .len = @intCast(path.len), .stamp = stampOf(io, path) }) catch
            seen.paths.shrinkRetainingCapacity(at);
    }

    /// Whether a scan now could find other rows than the one that made
    /// this index: what it looked at changed, or it looked at nothing.
    pub fn stale(ix: *const Index, io: std.Io) bool {
        if (ix.seen.marks.items.len == 0) return true;
        for (ix.seen.marks.items) |m| {
            if (!std.meta.eql(m.stamp, stampOf(io, ix.seen.path(m)))) return true;
        }
        return false;
    }

    /// Whether a full scan is due (`recheck_ns` since the last one).
    pub fn due(ix: *const Index, io: std.Io) bool {
        return now(io) - ix.seen.named >= recheck_ns;
    }

    /// After a rescan that found the same rows (`same`): its look kept in
    /// place of this index's own.
    pub fn took(ix: *Index, fresh: *Index) void {
        std.mem.swap(Seen, &ix.seen, &fresh.seen);
    }

    /// Takes `old`'s icons for the apps this index has too, the same files
    /// at the same paths: a rescan draws none of them again. `old` is
    /// deinit'd after.
    pub fn keepIcons(ix: *Index, old: *Index) void {
        var it = old.icons.iterator();
        while (it.next()) |e| {
            const was = old.apps.items[e.key_ptr.*];
            const i = ix.findPath(was.path) orelse continue;
            if (ix.apps.items[i].inode != was.inode or ix.icons.contains(i)) continue;
            ix.icons.put(ix.gpa, i, e.value_ptr.*) catch continue;
            e.value_ptr.* = null;
        }
    }

    /// Adds an app unless one of its name is there already, its folder
    /// the one it is in.
    pub fn add(ix: *Index, name: []const u8, path: []const u8) !void {
        return ix.addIn(name, path, std.fs.path.basename(std.fs.path.dirname(path) orelse ""));
    }

    /// Adds an app, its row saying `folder` ("Applications", "Start").
    pub fn addIn(ix: *Index, name: []const u8, path: []const u8, folder: []const u8) !void {
        return ix.addEntry(name, path, folder, .app);
    }

    /// Files and folders share names freely. Apps still prefer the first
    /// copy found in the standard application folders.
    pub fn addEntry(ix: *Index, name: []const u8, path: []const u8, folder: []const u8, kind: Kind) !void {
        if (ix.paths.contains(path)) return;
        if (kind == .app) for (ix.apps.items) |have| {
            if (have.kind == .app and std.ascii.eqlIgnoreCase(have.name, name)) return;
        };
        return ix.addExact(name, path, folder, kind);
    }

    /// An explicitly assigned target can be a second copy of an app.
    /// Preserve that choice even when its name matches a catalog app.
    pub fn addExact(ix: *Index, name: []const u8, path: []const u8, folder: []const u8, kind: Kind) !void {
        if (ix.paths.contains(path)) return;
        const a = ix.arena.allocator();
        const p = try a.dupe(u8, path);
        const n = try a.dupe(u8, name);
        const f = try a.dupe(u8, folder);
        try ix.apps.ensureUnusedCapacity(ix.gpa, 1);
        try ix.names.ensureUnusedCapacity(ix.gpa, 1);
        try ix.launches.ensureUnusedCapacity(ix.gpa, 1);
        try ix.paths.put(ix.gpa, p, {});
        ix.apps.appendAssumeCapacity(.{ .name = n, .path = p, .folder = f, .kind = kind });
        ix.names.appendAssumeCapacity(n);
        ix.launches.appendAssumeCapacity(0);
    }

    /// Finds the apps on this machine; `home` adds ~/Applications.
    pub fn scan(ix: *Index, io: std.Io, home: ?[]const u8) void {
        ix.scanFrom(io, home);
        ix.sort();
    }

    fn scanFrom(ix: *Index, io: std.Io, home: ?[]const u8) void {
        for (roots) |r| ix.scanDir(io, r, 1);
        ix.add("Finder", "/System/Library/CoreServices/Finder.app") catch {};
        if (home) |h| {
            var buf: [512]u8 = undefined;
            if (std.fmt.bufPrint(&buf, "{s}/Applications", .{h})) |p| ix.scanDir(io, p, 1) else |_| {}
        }
        ix.seen.named = now(io);
    }

    fn scanDir(ix: *Index, io: std.Io, dir_path: []const u8, depth: u8) void {
        ix.saw(io, dir_path);
        var dir = std.Io.Dir.cwd().openDir(io, dir_path, .{ .iterate = true, .follow_symlinks = false }) catch return;
        defer dir.close(io);
        var it = dir.iterate();
        var buf: [1024]u8 = undefined;
        while (it.next(io) catch null) |e| {
            if (e.name.len == 0 or e.name[0] == '.') continue;
            const full = std.fmt.bufPrint(&buf, "{s}/{s}", .{ dir_path, e.name }) catch continue;
            if (e.kind == .directory and std.mem.endsWith(u8, e.name, ".app")) {
                const n = ix.apps.items.len;
                ix.add(e.name[0 .. e.name.len - 4], full) catch return;
                if (ix.apps.items.len > n) ix.apps.items[n].inode = e.inode;
            } else if (depth > 0 and e.kind == .directory) {
                // The callee formats into its own buffer: copy the path first.
                var sub: [1024]u8 = undefined;
                @memcpy(sub[0..full.len], full);
                ix.scanDir(io, sub[0..full.len], depth - 1);
            }
        }
    }

    /// Alphabetical, case-insensitive; names and counts kept in step.
    /// (Icons are cached by place: dropped, they are made again.)
    pub fn sort(ix: *Index) void {
        const Ctx = struct {
            apps: []App,
            launches: []u16,
            pub fn lessThan(c: @This(), a: usize, b: usize) bool {
                if (std.ascii.eqlIgnoreCase(c.apps[a].name, c.apps[b].name))
                    return std.mem.lessThan(u8, c.apps[a].path, c.apps[b].path);
                return std.ascii.lessThanIgnoreCase(c.apps[a].name, c.apps[b].name);
            }
            pub fn swap(c: @This(), a: usize, b: usize) void {
                std.mem.swap(App, &c.apps[a], &c.apps[b]);
                std.mem.swap(u16, &c.launches[a], &c.launches[b]);
            }
        };
        std.sort.pdqContext(0, ix.apps.items.len, Ctx{ .apps = ix.apps.items, .launches = ix.launches.items });
        for (ix.apps.items, 0..) |a, i| ix.names.items[i] = a.name;
        var it = ix.icons.valueIterator();
        while (it.next()) |v| if (v.*) |i| ix.gpa.free(i.png);
        ix.icons.clearRetainingCapacity();
    }

    /// Whether `other` lists the same apps and commands, at the same
    /// paths: a rescan that found nothing new (command_live.zig `refresh`).
    pub fn same(ix: *const Index, other: *const Index) bool {
        if (ix.apps.items.len != other.apps.items.len) return false;
        for (ix.apps.items, other.apps.items) |a, b| {
            if (!std.mem.eql(u8, a.path, b.path) or !std.mem.eql(u8, a.name, b.name) or a.kind != b.kind or !std.mem.eql(u8, a.folder, b.folder)) return false;
        }
        return true;
    }

    pub fn find(ix: *const Index, name: []const u8) ?u32 {
        if (ix.findApp(name)) |i| return i;
        for (ix.names.items, 0..) |n, i| if (std.ascii.eqlIgnoreCase(n, name)) return @intCast(i);
        return null;
    }

    pub fn findApp(ix: *const Index, name: []const u8) ?u32 {
        for (ix.apps.items, 0..) |a, i| if (a.kind == .app and std.ascii.eqlIgnoreCase(a.name, name)) return @intCast(i);
        return null;
    }

    pub fn findPath(ix: *const Index, path: []const u8) ?u32 {
        for (ix.apps.items, 0..) |a, i| if (std.mem.eql(u8, a.path, path)) return @intCast(i);
        return null;
    }

    /// Up to `out.len` apps for an empty query: the most opened, else a
    /// few every Mac has.
    pub fn suggestions(ix: *const Index, out: []u32) usize {
        var n: usize = 0;
        // Most opened first: a few passes from the highest count down.
        var best: u16 = std.math.maxInt(u16);
        while (n < out.len) {
            var next: u16 = 0;
            for (ix.launches.items) |l| if (l < best and l > next) {
                next = l;
            };
            if (next == 0) break;
            for (ix.launches.items, 0..) |l, i| if (l == next and n < out.len) {
                out[n] = @intCast(i);
                n += 1;
            };
            best = next;
        }
        for (ix.starters) |s| {
            if (n == out.len) break;
            const i = ix.find(s) orelse continue;
            if (std.mem.indexOfScalar(u32, out[0..n], i) == null) {
                out[n] = i;
                n += 1;
            }
        }
        return n;
    }

    /// Counts an opening, and keeps the counts in `store`.
    pub fn opened(ix: *Index, i: u32, store: ?nanoui.kv.Store) void {
        if (ix.apps.items[i].kind == .app) {
            // App usage is shared by name across computers. An explicit
            // alias may select a second installed copy; both copies keep
            // that shared count while the alias retains its exact path.
            const name = ix.apps.items[i].name;
            var count = ix.launches.items[i];
            for (ix.apps.items, ix.launches.items) |a, n| if (a.kind == .app and std.ascii.eqlIgnoreCase(a.name, name)) {
                count = @max(count, n);
            };
            count +|= 1;
            for (ix.apps.items, ix.launches.items) |a, *n| if (a.kind == .app and std.ascii.eqlIgnoreCase(a.name, name)) {
                n.* = count;
            };
        } else ix.launches.items[i] +|= 1;
        if (store) |kv| ix.save(kv);
    }

    /// Keeps every count in `kv` (as `opened` does, and a sync after it).
    /// Counts kept for apps this index doesn't list (one being updated, on
    /// a disk not mounted, an extension whose Node wasn't found) stay: an
    /// app missing for a moment doesn't lose its count.
    pub fn save(ix: *Index, kv: nanoui.kv.Store) void {
        var aw: std.Io.Writer.Allocating = .init(ix.gpa);
        defer aw.deinit();
        for (ix.apps.items, ix.launches.items, 0..) |a, l, i| if (a.kind == .app and l > 0 and ix.findApp(a.name).? == i) aw.writer.print("{s}\t{d}\n", .{ a.name, l }) catch return;
        if (kv.get(ix.gpa, store_key) catch null) |old| {
            defer ix.gpa.free(old);
            var lines = std.mem.splitScalar(u8, old, '\n');
            while (lines.next()) |line| {
                const tab = std.mem.indexOfScalar(u8, line, '\t') orelse continue;
                if (tab == 0 or ix.findApp(line[0..tab]) != null) continue;
                aw.writer.print("{s}\n", .{line}) catch return;
            }
        }
        kv.set(store_key, aw.written()) catch {};
        ix.saveLocal(kv);
    }

    /// File paths and setting targets never enter the shared app counts.
    fn saveLocal(ix: *Index, kv: nanoui.kv.Store) void {
        var arena: std.heap.ArenaAllocator = .init(ix.gpa);
        defer arena.deinit();
        const gpa = arena.allocator();
        var counts: std.StringHashMapUnmanaged(u16) = .empty;
        if (kv.get(gpa, local_store_key) catch null) |body| {
            if (std.json.parseFromSliceLeaky(std.json.Value, gpa, body, .{}) catch null) |v| {
                if (v == .object) {
                    var it = v.object.iterator();
                    while (it.next()) |e| {
                        if (e.value_ptr.* == .integer and e.value_ptr.integer > 0 and e.value_ptr.integer <= std.math.maxInt(u16))
                            counts.put(gpa, e.key_ptr.*, @intCast(e.value_ptr.integer)) catch return;
                    }
                }
            }
        }
        for (ix.apps.items, ix.launches.items) |a, n| if (a.kind != .app and n > 0) counts.put(gpa, a.path, n) catch return;
        // JSON map serialization uses an object, not the hash map's internals.
        var object: std.json.ObjectMap = .empty;
        var it = counts.iterator();
        while (it.next()) |e| object.put(gpa, e.key_ptr.*, .{ .integer = e.value_ptr.* }) catch return;
        const body = std.json.Stringify.valueAlloc(gpa, std.json.Value{ .object = object }, .{}) catch return;
        kv.set(local_store_key, body) catch {};
    }

    /// The counts `opened` kept.
    pub fn load(ix: *Index, store: nanoui.kv.Store) void {
        ix.loadLocal(store);
        const v = (store.get(ix.gpa, store_key) catch null) orelse return;
        defer ix.gpa.free(v);
        var lines = std.mem.splitScalar(u8, v, '\n');
        while (lines.next()) |line| {
            const tab = std.mem.indexOfScalar(u8, line, '\t') orelse continue;
            const count = std.fmt.parseInt(u16, line[tab + 1 ..], 10) catch continue;
            for (ix.apps.items, ix.launches.items) |a, *n| if (a.kind == .app and std.ascii.eqlIgnoreCase(a.name, line[0..tab])) {
                n.* = @max(n.*, count);
            };
        }
    }

    fn loadLocal(ix: *Index, kv: nanoui.kv.Store) void {
        const body = (kv.get(ix.gpa, local_store_key) catch null) orelse return;
        defer ix.gpa.free(body);
        const parsed = std.json.parseFromSlice(std.json.Value, ix.gpa, body, .{}) catch return;
        defer parsed.deinit();
        if (parsed.value != .object) return;
        for (ix.apps.items, ix.launches.items) |a, *n| {
            if (a.kind == .app) continue;
            const v = parsed.value.object.get(a.path) orelse continue;
            if (v == .integer and v.integer > 0 and v.integer <= std.math.maxInt(u16)) n.* = @intCast(v.integer);
        }
    }

    /// The app's icon as PNG, made the first time it is asked for.
    pub fn icon(ix: *Index, i: u32) ?[]const u8 {
        if (ix.icons.get(i)) |cached| return if (cached) |c| c.png else null;
        const path = ix.apps.items[i].path;
        const png = if (std.mem.startsWith(u8, path, "native:")) null else switch (builtin.os.tag) {
            .macos => iconPng(ix.gpa, if (ix.apps.items[i].kind == .setting) "/System/Applications/System Settings.app" else path),
            .windows => @import("apps_win.zig").icon(ix.gpa, path),
            else => @import("apps_linux.zig").icon(ix.gpa, std.Io.Threaded.global_single_threaded.io(), path),
        };
        ix.icons.put(ix.gpa, i, if (png) |p| .{ .png = p } else null) catch {};
        return png;
    }
};

const prefs = @import("prefs.zig");
const store_key = prefs.launches;
const local_store_key = prefs.local_launches;

/// Opens the Mac app at `path` without waiting for it: LaunchServices
/// answers when the app has started, which can take seconds (an app
/// reinstalled while Nanolight ran, issue #7), and `openURL:` waited on
/// the main thread meanwhile, with the panel frozen in front.
fn openApp(path: []const u8) void {
    const pool = objc.Pool.push();
    defer pool.pop();
    const url = objc.msg(objc.Object, objc.class("NSURL"), "fileURLWithPath:", .{objc.nsString(path)});
    const config = objc.msg(objc.Object, objc.class("NSWorkspaceOpenConfiguration"), "configuration", .{});
    const ws = objc.msg(objc.Object, objc.class("NSWorkspace"), "sharedWorkspace", .{});
    objc.msg(void, ws, "openApplicationAtURL:configuration:completionHandler:", .{ url, config, @as(?*anyopaque, null) });
}

/// The Finder's icon for `path`, drawn at 64 pixels and encoded as PNG.
fn iconPng(gpa: std.mem.Allocator, path: []const u8) ?[]u8 {
    const pool = objc.Pool.push();
    defer pool.pop();
    const ws = objc.msg(objc.Object, objc.class("NSWorkspace"), "sharedWorkspace", .{});
    const img = objc.msg(objc.Object, ws, "iconForFile:", .{objc.nsString(path)});
    var rect: objc.CGRect = .{ .size = .{ .width = 64, .height = 64 } };
    const cg = objc.msg(?*anyopaque, img, "CGImageForProposedRect:context:hints:", .{ &rect, @as(?objc.Object, null), @as(?objc.Object, null) }) orelse return null;
    const rep = objc.msg(objc.Object, objc.alloc("NSBitmapImageRep"), "initWithCGImage:", .{cg});
    defer objc.release(rep);
    const props = objc.msg(objc.Object, objc.class("NSDictionary"), "dictionary", .{});
    // NSBitmapImageFileTypePNG
    const data = objc.msg(?objc.Object, rep, "representationUsingType:properties:", .{ @as(objc.NSUInteger, 4), props }) orelse return null;
    const len = objc.msg(objc.NSUInteger, data, "length", .{});
    const bytes = objc.msg(?[*]const u8, data, "bytes", .{}) orelse return null;
    return gpa.dupe(u8, bytes[0..len]) catch null;
}

test "names are kept once, sorted, and opening one suggests it" {
    const t = std.testing;
    var ix: Index = .init(t.allocator);
    defer ix.deinit();
    ix.starters = &.{ "Safari", "Notes", "Calendar" };
    try ix.add("Safari", "/Applications/Safari.app");
    try ix.add("notes", "/System/Applications/Notes.app");
    try ix.add("Notes", "/Applications/Notes.app");
    try ix.add("Calculator", "/System/Applications/Calculator.app");
    ix.sort();
    try t.expectEqual(@as(usize, 3), ix.apps.items.len);
    try t.expectEqualStrings("Calculator", ix.names.items[0]);
    try t.expectEqualStrings("Applications", ix.apps.items[0].folder);
    var out: [3]u32 = undefined;
    // Nothing opened yet: the starters there are.
    try t.expectEqual(@as(usize, 2), ix.suggestions(&out));
    try t.expectEqualStrings("Safari", ix.names.items[out[0]]);
    var mem: nanoui.kv.Memory = .{ .gpa = t.allocator };
    defer mem.deinit();
    ix.opened(0, mem.store());
    ix.opened(0, mem.store());
    try t.expectEqual(@as(usize, 3), ix.suggestions(&out));
    try t.expectEqualStrings("Calculator", ix.names.items[out[0]]);
    // Kept, and read back.
    ix.launches.items[0] = 0;
    ix.load(mem.store());
    try t.expectEqual(@as(u16, 2), ix.launches.items[0]);
}

test "a second look tells an app installed since from no change (#15)" {
    const t = std.testing;
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(t.io, "Applications/Alpha.app");
    var buf: [128]u8 = undefined;
    const home = try std.fmt.bufPrint(&buf, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    var ix: Index = .init(t.allocator);
    defer ix.deinit();
    ix.scan(t.io, home);
    var again: Index = .init(t.allocator);
    defer again.deinit();
    again.scan(t.io, home);
    try t.expect(ix.same(&again));
    // DOSBox-X, installed while Nanolight ran.
    try tmp.dir.createDirPath(t.io, "Applications/DOSBox-X.app");
    var later: Index = .init(t.allocator);
    defer later.deinit();
    later.scan(t.io, home);
    try t.expect(!ix.same(&later));
    try t.expect(later.find("DOSBox-X") != null);
}

test "system app discovery finds Safari without entering its Applications symlink" {
    if (!mac) return error.SkipZigTest;
    _ = std.Io.Dir.cwd().statFile(std.testing.io, "/System/Cryptexes/App/System/Applications/Safari.app", .{}) catch return error.SkipZigTest;
    var ix: Index = .init(std.testing.allocator);
    defer ix.deinit();
    ix.scan(std.testing.io, null);
    const i = ix.findApp("Safari") orelse return error.TestUnexpectedResult;
    try std.testing.expectEqualStrings("/System/Cryptexes/App/System/Applications/Safari.app", ix.apps.items[i].path);
}

test "an app missing for a moment keeps its count, and sorting keeps counts with apps" {
    const t = std.testing;
    var mem: nanoui.kv.Memory = .{ .gpa = t.allocator };
    defer mem.deinit();
    {
        var ix: Index = .init(t.allocator);
        defer ix.deinit();
        try ix.add("Xcode", "/Applications/Xcode.app");
        try ix.add("Safari", "/Applications/Safari.app");
        ix.sort();
        ix.opened(ix.find("Xcode").?, mem.store());
        ix.opened(ix.find("Xcode").?, mem.store());
        ix.opened(ix.find("Safari").?, mem.store());
    }
    // Xcode mid-update: not found. Opening Safari keeps Xcode's count.
    {
        var ix: Index = .init(t.allocator);
        defer ix.deinit();
        try ix.add("Safari", "/Applications/Safari.app");
        ix.sort();
        ix.load(mem.store());
        ix.opened(ix.find("Safari").?, mem.store());
    }
    var ix: Index = .init(t.allocator);
    defer ix.deinit();
    try ix.add("Xcode", "/Applications/Xcode.app");
    try ix.add("Safari", "/Applications/Safari.app");
    ix.sort();
    ix.load(mem.store());
    try t.expectEqual(@as(u16, 2), ix.launches.items[ix.find("Xcode").?]);
    try t.expectEqual(@as(u16, 2), ix.launches.items[ix.find("Safari").?]);
    // Sorted again after counts were read: each count stays with its app.
    try ix.add("Automator", "/Applications/Automator.app");
    ix.sort();
    try t.expectEqualStrings("Automator", ix.names.items[0]);
    try t.expectEqual(@as(u16, 0), ix.launches.items[0]);
    try t.expectEqual(@as(u16, 2), ix.launches.items[ix.find("Xcode").?]);
}

test "a look at what the scan read tells no change from an app installed (#15)" {
    const t = std.testing;
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(t.io, "Applications/Alpha.app");
    try tmp.dir.createDirPath(t.io, "Applications/Utilities/Beta.app");
    var buf: [128]u8 = undefined;
    const home = try std.fmt.bufPrint(&buf, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    var ix: Index = .init(t.allocator);
    defer ix.deinit();
    ix.scan(t.io, home);
    try t.expect(!ix.stale(t.io));
    // Inside a bundle: nothing the scan reads.
    try tmp.dir.createDirPath(t.io, "Applications/Alpha.app/Contents");
    try t.expect(!ix.stale(t.io));
    // An app a folder down.
    try tmp.dir.createDirPath(t.io, "Applications/Utilities/Gamma.app");
    try t.expect(ix.stale(t.io));
    var again: Index = .init(t.allocator);
    defer again.deinit();
    again.scan(t.io, home);
    try t.expect(!again.stale(t.io));
    try t.expect(again.find("Gamma") != null);
    // A file read, written in place; a folder that wasn't there.
    try tmp.dir.writeFile(t.io, .{ .sub_path = "script.sh", .data = "# @raycast.title A\n" });
    var files: Index = .init(t.allocator);
    defer files.deinit();
    try t.expect(files.stale(t.io));
    files.saw(t.io, try std.fmt.bufPrint(&buf, ".zig-cache/tmp/{s}/script.sh", .{tmp.sub_path}));
    try t.expect(!files.stale(t.io));
    try tmp.dir.writeFile(t.io, .{ .sub_path = "script.sh", .data = "# @raycast.title Longer\n" });
    try t.expect(files.stale(t.io));
    var none: Index = .init(t.allocator);
    defer none.deinit();
    none.saw(t.io, try std.fmt.bufPrint(&buf, ".zig-cache/tmp/{s}/Later", .{tmp.sub_path}));
    try t.expect(!none.stale(t.io));
    try tmp.dir.createDirPath(t.io, "Later");
    try t.expect(none.stale(t.io));
    // A full scan is due only a while after the last scan.
    try t.expect(!ix.due(t.io));
    ix.seen.named -= recheck_ns;
    try t.expect(ix.due(t.io));
    // A rescan finding the same rows keeps its look.
    ix.took(&again);
    try t.expect(!ix.stale(t.io) and !ix.due(t.io));
}

test "a rescan keeps the icons of the apps still the same files" {
    const t = std.testing;
    var old: Index = .init(t.allocator);
    defer old.deinit();
    try old.add("Notes", "/Applications/Notes.app");
    try old.add("Safari", "/Applications/Safari.app");
    try old.add("Mail", "/Applications/Mail.app");
    old.apps.items[2].inode = 5;
    for (0..3) |i| try old.icons.put(t.allocator, @intCast(i), .{ .png = try t.allocator.dupe(u8, old.apps.items[i].name) });
    var fresh: Index = .init(t.allocator);
    defer fresh.deinit();
    try fresh.add("Calendar", "/Applications/Calendar.app");
    try fresh.add("Mail", "/Applications/Mail.app");
    try fresh.add("Safari", "/Applications/Safari.app");
    fresh.apps.items[1].inode = 6;
    fresh.keepIcons(&old);
    try t.expectEqual(@as(u32, 1), fresh.icons.count());
    try t.expectEqualStrings("Safari", fresh.icons.get(2).?.?.png);
    try t.expect(old.icons.get(1).? == null);
}
