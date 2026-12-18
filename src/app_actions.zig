//! Actions on a result's path. Check the target again at selection time:
//! the app may have quit or been replaced while the menu was open.
const std = @import("std");
const os = @import("builtin").os.tag;
const nanoui = @import("nanoui");
const objc = nanoui.objc;

pub const Action = enum { reveal, new_window, incognito, quit };

pub fn supports(action: Action, path: []const u8) bool {
    return perform(null, action, path);
}

/// True if the request was sent, not a promise the app launched or quit.
pub fn run(io: std.Io, action: Action, path: []const u8) bool {
    return perform(io, action, path);
}

/// No io means check only.
fn perform(io: ?std.Io, action: Action, path: []const u8) bool {
    if (!std.fs.path.isAbsolute(path) or std.mem.indexOf(u8, path, "\x00") != null or !std.unicode.utf8ValidateSlice(path)) return false;
    if (os != .macos) {
        if (action != .reveal or (os != .linux and os != .windows)) return false;
        const dir = std.fs.path.dirname(path) orelse return false;
        const live = io orelse return true;
        std.Io.Dir.accessAbsolute(live, path, .{}) catch return false;
        return nanoui.shell.openPath(dir);
    }

    const pool = objc.Pool.push();
    defer pool.pop();
    const file = objc.nsString(path);
    const fm = objc.msg(objc.Object, objc.class("NSFileManager"), "defaultManager", .{});
    if (action == .reveal) {
        if (!objc.msg(objc.BOOL, fm, "fileExistsAtPath:", .{file})) return false;
        if (io == null) return true;
        const ws = objc.msg(objc.Object, objc.class("NSWorkspace"), "sharedWorkspace", .{});
        return objc.msg(objc.BOOL, ws, "selectFile:inFileViewerRootedAtPath:", .{ file, objc.nsString("") });
    }
    if (!std.mem.endsWith(u8, path, ".app")) return false;
    const bundle = objc.msg(?objc.Object, objc.class("NSBundle"), "bundleWithPath:", .{file}) orelse return false;
    const id = objc.msg(?objc.Object, bundle, "bundleIdentifier", .{}) orelse return false;
    if (action == .quit) {
        if (objc.msg(objc.BOOL, id, "isEqualToString:", .{objc.nsString("com.enzimo.keyspark")})) return false;
        const cls = objc.class("NSRunningApplication");
        const me = objc.msg(objc.Object, cls, "currentApplication", .{});
        const apps = objc.msg(objc.Object, cls, "runningApplicationsWithBundleIdentifier:", .{id});
        for (0..objc.msg(objc.NSUInteger, apps, "count", .{})) |i| {
            const app = objc.msg(objc.Object, apps, "objectAtIndex:", .{i});
            if (objc.msg(objc.BOOL, app, "isEqual:", .{me}) or objc.msg(objc.BOOL, app, "isTerminated", .{})) continue;
            const url = objc.msg(?objc.Object, app, "bundleURL", .{}) orelse continue;
            const running_path = objc.fromNSString(objc.msg(?objc.Object, url, "path", .{}));
            if (std.mem.eql(u8, running_path, path)) return io == null or objc.msg(objc.BOOL, app, "terminate", .{});
        }
        return false;
    }

    if (!objc.msg(objc.BOOL, id, "isEqualToString:", .{objc.nsString("com.google.Chrome")})) return false;
    const exe = objc.msg(?objc.Object, bundle, "executablePath", .{}) orelse return false;
    if (!objc.msg(objc.BOOL, fm, "isExecutableFileAtPath:", .{exe})) return false;
    if (io == null) return true;

    // LaunchServices only delivers arguments to a fresh process. Chrome
    // forwards them to the existing browser when it already owns the profile.
    const config = objc.msg(objc.Object, objc.class("NSWorkspaceOpenConfiguration"), "configuration", .{});
    objc.msg(void, config, "setCreatesNewApplicationInstance:", .{objc.YES});
    const args = objc.msg(objc.Object, objc.class("NSMutableArray"), "arrayWithObject:", .{objc.nsString("--new-window")});
    if (action == .incognito) objc.msg(void, args, "addObject:", .{objc.nsString("--incognito")});
    objc.msg(void, config, "setArguments:", .{args});
    const ws = objc.msg(objc.Object, objc.class("NSWorkspace"), "sharedWorkspace", .{});
    const url = objc.msg(objc.Object, objc.class("NSURL"), "fileURLWithPath:", .{file});
    objc.msg(void, ws, "openApplicationAtURL:configuration:completionHandler:", .{ url, config, @as(?*anyopaque, null) });
    return true;
}

test "actions reject commands, URLs and malformed paths before reaching the desktop" {
    for ([_][]const u8{ "--new-window", "https://example.org/Chrome.app", "../Foo.app", "/tmp/a\x00b.app", "/tmp/\xff.app" }) |path| {
        try std.testing.expect(!supports(.reveal, path));
        try std.testing.expect(!run(std.testing.io, .quit, path));
    }
}
