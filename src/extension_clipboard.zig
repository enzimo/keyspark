//! File clipboard content for extension actions such as copying a GIF.
const std = @import("std");
const nanoui = @import("nanoui");
const objc = nanoui.objc;
const mac = @import("builtin").os.tag == .macos;

extern "c" fn CGEventCreateKeyboardEvent(source: ?*anyopaque, key: u16, down: bool) ?*anyopaque;
extern "c" fn CGEventSetFlags(event: *anyopaque, flags: u64) void;
extern "c" fn CGEventPost(location: c_uint, event: *anyopaque) void;
extern "c" fn CFRelease(object: *anyopaque) void;

/// Only after an explicit paste action, and only with Accessibility access.
pub fn paste() bool {
    if (!mac) return false;
    const lib = std.c.dlopen("/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices", .{ .NOW = true }) orelse return false;
    defer _ = std.c.dlclose(lib);
    const trusted: *const fn () callconv(.c) bool = @ptrCast(@alignCast(std.c.dlsym(lib, "AXIsProcessTrusted") orelse return false));
    if (!trusted()) return false;
    const app = objc.msg(?objc.Object, objc.msg(objc.Object, objc.class("NSWorkspace"), "sharedWorkspace", .{}), "frontmostApplication", .{}) orelse return false;
    const pid = objc.msg(c_int, app, "processIdentifier", .{});
    if (pid <= 0) return false;
    objc.dispatchAfter(120 * std.time.ns_per_ms, @ptrFromInt(@as(usize, @intCast(pid))), postPaste);
    return true;
}

fn postPaste(ctx: ?*anyopaque) callconv(.c) void {
    const app = objc.msg(?objc.Object, objc.msg(objc.Object, objc.class("NSWorkspace"), "sharedWorkspace", .{}), "frontmostApplication", .{}) orelse return;
    if (@as(usize, @intCast(@max(0, objc.msg(c_int, app, "processIdentifier", .{})))) != @intFromPtr(ctx)) return;
    const down = CGEventCreateKeyboardEvent(null, 9, true) orelse return;
    defer CFRelease(down);
    const up = CGEventCreateKeyboardEvent(null, 9, false) orelse return;
    defer CFRelease(up);
    CGEventSetFlags(down, 1 << 20);
    CGEventSetFlags(up, 1 << 20);
    CGEventPost(0, down);
    CGEventPost(0, up);
}

pub fn writePrivate(text: []const u8) void {
    if (!mac) return nanoui.clipboard.writeText(text);
    const pool = objc.Pool.push();
    defer pool.pop();
    privateTo(text, objc.msg(objc.Object, objc.class("NSPasteboard"), "generalPasteboard", .{}));
}

fn privateTo(text: []const u8, board: objc.Object) void {
    _ = objc.msg(objc.NSInteger, board, "clearContents", .{});
    _ = objc.msg(objc.BOOL, board, "setString:forType:", .{ objc.nsString(text), objc.nsString("public.utf8-plain-text") });
    for ([_][]const u8{ "org.nspasteboard.TransientType", "org.nspasteboard.ConcealedType" }) |kind| {
        const ty = objc.nsString(kind);
        const types = objc.msg(objc.Object, objc.class("NSArray"), "arrayWithObject:", .{ty});
        _ = objc.msg(objc.NSInteger, board, "addTypes:owner:", .{ types, @as(?objc.Object, null) });
        _ = objc.msg(objc.BOOL, board, "setString:forType:", .{ objc.nsString(""), ty });
    }
}

pub fn writeFile(path: []const u8) bool {
    if (!mac) return false;
    const pool = objc.Pool.push();
    defer pool.pop();
    return writeTo(path, objc.msg(objc.Object, objc.class("NSPasteboard"), "generalPasteboard", .{}));
}

fn writeTo(path: []const u8, board: objc.Object) bool {
    if (!std.fs.path.isAbsolute(path)) return false;
    const data = objc.msg(?objc.Object, objc.class("NSData"), "dataWithContentsOfFile:", .{objc.nsString(path)}) orelse return false;
    const url = objc.msg(objc.Object, objc.class("NSURL"), "fileURLWithPath:", .{objc.nsString(path)});
    _ = objc.msg(objc.NSInteger, board, "clearContents", .{});
    const urls = objc.msg(objc.Object, objc.class("NSArray"), "arrayWithObject:", .{url});
    if (!objc.msg(objc.BOOL, board, "writeObjects:", .{urls})) return false;
    const ext = std.fs.path.extension(path);
    const mime: ?[]const u8 = if (std.ascii.eqlIgnoreCase(ext, ".gif")) "com.compuserve.gif" else if (std.ascii.eqlIgnoreCase(ext, ".png")) "public.png" else if (std.ascii.eqlIgnoreCase(ext, ".jpg") or std.ascii.eqlIgnoreCase(ext, ".jpeg")) "public.jpeg" else null;
    if (mime) |kind| {
        const ty = objc.nsString(kind);
        const types = objc.msg(objc.Object, objc.class("NSArray"), "arrayWithObject:", .{ty});
        _ = objc.msg(objc.NSInteger, board, "addTypes:owner:", .{ types, @as(?objc.Object, null) });
        if (!objc.msg(objc.BOOL, board, "setData:forType:", .{ data, ty })) return false;
    }
    return true;
}

test "GIF clipboard actions preserve image bytes and the file URL" {
    if (!mac) return error.SkipZigTest;
    const t = std.testing;
    const pool = objc.Pool.push();
    defer pool.pop();
    const board = objc.msg(objc.Object, objc.class("NSPasteboard"), "pasteboardWithUniqueName", .{});
    defer objc.msg(void, board, "releaseGlobally", .{});
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(t.io, .{ .sub_path = "image.gif", .data = "GIF89a" });
    var buf: [4096]u8 = undefined;
    const len = try tmp.dir.realPath(t.io, &buf);
    const path = try std.fs.path.join(t.allocator, &.{ buf[0..len], "image.gif" });
    defer t.allocator.free(path);
    try t.expect(writeTo(path, board));
    const data = objc.msg(?objc.Object, board, "dataForType:", .{objc.nsString("com.compuserve.gif")}).?;
    try t.expectEqual(@as(objc.NSUInteger, 6), objc.msg(objc.NSUInteger, data, "length", .{}));
    const bytes = objc.msg([*]const u8, data, "bytes", .{});
    try t.expectEqualStrings("GIF89a", bytes[0..6]);
    try t.expect(objc.msg(?objc.Object, board, "stringForType:", .{objc.nsString("public.file-url")}) != null);
    try t.expect(!writeTo("missing.gif", board));
    privateTo("synthetic password", board);
    try t.expect(objc.msg(?objc.Object, board, "stringForType:", .{objc.nsString("org.nspasteboard.TransientType")}) != null);
    try t.expect(objc.msg(?objc.Object, board, "stringForType:", .{objc.nsString("org.nspasteboard.ConcealedType")}) != null);
}
