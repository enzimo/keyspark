//! Connects the running launcher to compiled-in commands and optional scripts.
const std = @import("std");
const nanoui = @import("nanoui");
const main = @import("main.zig");
const native = @import("native_commands.zig");
const sc = @import("script_commands.zig");
const apps = @import("apps.zig");
const Live = main.Live;

pub fn isCommand(target: []const u8) bool {
    return std.mem.startsWith(u8, target, native.prefix) or
        std.mem.startsWith(u8, target, sc.prefix) or std.mem.eql(u8, target, sc.folder_path);
}

/// Sets up native framework delegates, command workers, and the panel.
pub fn init(l: *Live, env: *const std.process.Environ.Map) void {
    const gpa = l.app.gpa;
    l.ext_ui = .{ .gpa = gpa, .back = &l.s.query };
    @import("integrations/apple.zig").prepare();
    @import("integrations/http.zig").prepare();
    l.runner = .{ .ext = &l.ext_ui, .hooks = hooks(l), .kv = l.kv, .home = env.get("HOME") orelse "" };
    l.scripts = .{ .gpa = gpa, .io = l.app.io, .ext = &l.ext_ui, .hooks = .{ .ctx = l, .hide = hide, .redraw = redraw, .copy = copy, .footer = footer } };
    l.s.ext = &l.ext_ui;
    l.env = env;
    l.folder_scan.init(l.app.io, &l.folders, l, folderChanged);
    l.folder_scan.targets = l.s.book;
    l.browse_scan.init(l.app.io, &l.browse_folders, l, browseChanged);
}

pub fn browse(ctx: *anyopaque, path: ?[]const u8) void {
    const l = live(ctx);
    if (path) |p| {
        l.browse_folders.n = 0;
        if (l.browse_folders.put(p) != .added) {
            l.s.nav.loading = false;
            l.s.nav.note = "That folder path is not supported.";
            l.s.nav.status = l.s.nav.note;
            return;
        }
        l.browse_scan.invalidate();
        if (l.browse_scan.failed) {
            l.s.nav.loading = false;
            l.s.nav.note = "The folder could not be loaded. Try again.";
            l.s.nav.status = l.s.nav.note;
        }
    } else l.browse_scan.cancel();
}

fn browseChanged(ctx: *anyopaque) void {
    const l = live(ctx);
    const ix = if (l.browse_scan.index) |*i| i else return;
    ix.load(l.kv);
    const note: []const u8 = if (l.browse_scan.unavailable > 0) "This folder could not be read. Check its permissions or connection." else if (l.browse_scan.limited) "Only the first 20,000 entries in this folder are listed." else "";
    l.s.browsed(l.browse_folders.items[0].path(), ix, note);
    redraw(l);
}

fn folderChanged(ctx: *anyopaque) void {
    const l = live(ctx);
    const env = l.env orelse return;
    if (reload(l, env, true)) redraw(l);
}

fn footer(ctx: *anyopaque, text: []const u8) void {
    const l = live(ctx);
    l.s.note = text;
    redraw(l);
}

pub fn deinit(l: *Live) void {
    l.s.nav.clear();
    l.browse_scan.deinit();
    l.folder_scan.deinit();
    l.scripts.deinit();
    l.runner.deinit();
    l.ext_ui.deinit();
}

/// Stop command owners before discarding their UI, so late workers and
/// script output cannot restore a dismissed screen after the hotkey opens it.
pub fn reveal(l: *Live) void {
    l.runner.stop();
    l.scripts.stop();
    l.scripts.shown = false;
    l.keep_open = false;
    l.s.reveal();
}

/// A command's row was chosen: it runs in the panel, which stays up (the
/// panel hides after opening a row; this open keeps it).
pub fn start(l: *Live, target: []const u8) void {
    if (std.mem.eql(u8, target, sc.folder_path)) {
        const d = sc.dir(l.app.gpa) catch return;
        defer l.app.gpa.free(d);
        _ = nanoui.shell.openPath(d);
        return;
    }
    l.keep_open = true;
    const ix = l.s.index;
    var title: []const u8 = "Native Integration";
    var png: ?[]const u8 = null;
    for (ix.apps.items, 0..) |a, i| if (std.mem.eql(u8, a.path, target)) {
        title = a.name;
        png = ix.icon(@intCast(i));
        break;
    };
    l.s.query.clear();
    // The other kind's command, if one runs, ends.
    if (std.mem.startsWith(u8, target, sc.prefix)) {
        l.runner.stop();
        return l.scripts.start(target, title, png);
    }
    l.scripts.stop();
    l.runner.start(target, title, png);
}

fn hooks(l: *Live) native.Hooks {
    return .{ .ctx = l, .open = open, .copy = copy, .copy_file = copyFile, .copy_private = copyPrivate, .paste = paste, .hide = hide, .redraw = redraw, .rescan = rescan };
}

fn live(ctx: *anyopaque) *Live {
    return @ptrCast(@alignCast(ctx));
}

fn open(ctx: *anyopaque, target: []const u8) void {
    const l = live(ctx);
    if (std.mem.startsWith(u8, target, "https://") or std.mem.startsWith(u8, target, "http://") or std.mem.startsWith(u8, target, "notes:") or std.mem.startsWith(u8, target, "sms:")) {
        _ = nanoui.shell.openUrl(target);
    } else _ = apps.launch(l.app.io, target);
}

fn copy(_: *anyopaque, text: []const u8) void {
    nanoui.clipboard.writeText(text);
}

fn copyFile(_: *anyopaque, path: []const u8) bool {
    return @import("extension_clipboard.zig").writeFile(path);
}

fn copyPrivate(_: *anyopaque, text: []const u8) void {
    @import("extension_clipboard.zig").writePrivate(text);
}

fn paste(_: *anyopaque) bool {
    return @import("extension_clipboard.zig").paste();
}

fn readClipboard(_: *anyopaque, gpa: std.mem.Allocator) ?[]u8 {
    return nanoui.clipboard.readText(gpa) catch null;
}

fn hide(ctx: *anyopaque) void {
    const l = live(ctx);
    l.runner.hidden();
    if (l.window) |w| w.hide();
}

fn redraw(ctx: *anyopaque) void {
    const l = live(ctx);
    if (l.window) |w| w.redraw();
}

/// The apps and installed commands found again, their counts kept.
pub fn rescan(ctx: *anyopaque) void {
    const l = live(ctx);
    const env = l.env orelse return;
    _ = reload(l, env, true);
    redraw(l);
}

/// The apps and commands found the first time (main.zig), into the empty
/// index.
pub fn load(l: *Live) void {
    const env = l.env orelse return;
    fill(l, l.s.index, env, null);
}

/// As the panel opens: an app installed or removed since launch is found
/// (#15). First checks the mtime/size/inode stamps of directories and files
/// read by the last scan (`Index.stale`): when unchanged, skips the app
/// rescan while still letting throttled background folder discovery check.
pub fn refresh(ctx: *anyopaque) void {
    const l = live(ctx);
    const env = l.env orelse return;
    l.folder_scan.refresh();
    if (!l.s.index.stale(l.app.io)) return;
    if (reload(l, env, true)) redraw(l);
}

/// Once the panel is away, every few minutes (`Index.due`): a full scan,
/// for changes that directory mtimes cannot tell.
pub fn recheck(l: *Live) void {
    const env = l.env orelse return;
    if (!l.s.index.due(l.app.io)) return;
    if (reload(l, env, false)) redraw(l);
}

fn reload(l: *Live, env: *const std.process.Environ.Map, reuse: bool) bool {
    const ix = l.s.index;
    var fresh: apps.Index = .init(l.app.gpa);
    fill(l, &fresh, env, if (reuse) ix else null);
    if (ix.same(&fresh)) {
        ix.took(&fresh);
        fresh.deinit();
        return false;
    }
    fresh.keepIcons(ix);
    l.s.reindex(fresh);
    return true;
}

fn fill(l: *Live, ix: *apps.Index, env: *const std.process.Environ.Map, prior: ?*const apps.Index) void {
    apps.collect(ix, l.app.io, env, prior);
    l.folder_scan.append(ix);
    l.folder_scan.refresh();
    native.scan(ix, l.kv);
    sc.scan(ix, l.app.gpa);
    ix.sort();
    ix.load(l.kv);
}
