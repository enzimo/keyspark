//! Installed macOS Settings extensions advertise their pane identifiers
//! and whether they accept the System Settings URL scheme. Reading their
//! bundle metadata never loads the extension's executable.
const std = @import("std");
const builtin = @import("builtin");
const nanoui = @import("nanoui");
const objc = nanoui.objc;
const apps = @import("apps.zig");

pub const prefix = "x-apple.systempreferences:";

pub fn scan(ix: *apps.Index, io: std.Io, home: ?[]const u8) void {
    if (builtin.os.tag != .macos) return;
    scanDir(ix, io, "/System/Library/ExtensionKit/Extensions", true);
    scanDir(ix, io, "/System/Applications/System Settings.app/Contents/PlugIns", true);
    // Third-party preference panes remain supported by System Settings.
    scanDir(ix, io, "/Library/PreferencePanes", false);
    if (home) |h| {
        var buf: [4096]u8 = undefined;
        scanDir(ix, io, std.fmt.bufPrint(&buf, "{s}/Library/PreferencePanes", .{h}) catch return, false);
    }
}

fn scanDir(ix: *apps.Index, io: std.Io, path: []const u8, extension: bool) void {
    ix.saw(io, path);
    var dir = std.Io.Dir.cwd().openDir(io, path, .{ .iterate = true, .follow_symlinks = false }) catch return;
    defer dir.close(io);
    var it = dir.iterate();
    var buf: [4096]u8 = undefined;
    while (it.next(io) catch null) |e| {
        if (e.kind != .directory or !std.mem.endsWith(u8, e.name, if (extension) ".appex" else ".prefPane")) continue;
        const full = std.fmt.bufPrint(&buf, "{s}/{s}", .{ path, e.name }) catch continue;
        addBundle(ix, full, extension);
    }
}

pub fn addBundle(ix: *apps.Index, path: []const u8, extension: bool) void {
    if (builtin.os.tag != .macos) return;
    const pool = objc.Pool.push();
    defer pool.pop();
    const bundle = objc.msg(?objc.Object, objc.class("NSBundle"), "bundleWithPath:", .{objc.nsString(path)}) orelse return;
    if (extension) {
        const attrs = dictionary(info(bundle, "EXAppExtensionAttributes")) orelse return;
        if (!std.mem.eql(u8, string(get(attrs, "EXExtensionPointIdentifier")), "com.apple.Settings.extension.ui")) return;
        const settings = dictionary(get(attrs, "SettingsExtensionAttributes")) orelse return;
        const allowed = get(settings, "allowsXAppleSystemPreferencesURLScheme") orelse return;
        if (!objc.msg(objc.BOOL, allowed, "isKindOfClass:", .{objc.class("NSNumber")}) or !objc.msg(objc.BOOL, allowed, "boolValue", .{})) return;
    }
    const id = string(info(bundle, "CFBundleIdentifier"));
    if (id.len == 0 or id.len > 255) return;
    for (id) |ch| if (!std.ascii.isAlphanumeric(ch) and ch != '.' and ch != '-' and ch != '_') return;
    var name = string(info(bundle, if (extension) "CFBundleDisplayName" else "NSPrefPaneIconLabel"));
    if (name.len == 0) name = string(info(bundle, "CFBundleName"));
    if (name.len == 0) return;
    var name_buf: [512]u8 = undefined;
    name = normalizeName(&name_buf, name) orelse return;
    var url: [512]u8 = undefined;
    ix.addEntry(name, std.fmt.bufPrint(&url, "{s}{s}", .{ prefix, id }) catch return, "System Settings", .setting) catch {};
}

fn info(bundle: objc.Object, key: []const u8) ?objc.Object {
    // objectForInfoDictionaryKey: includes the bundle's localized title.
    return objc.msg(?objc.Object, bundle, "objectForInfoDictionaryKey:", .{objc.nsString(key)});
}

fn get(dict: objc.Object, key: []const u8) ?objc.Object {
    return objc.msg(?objc.Object, dict, "objectForKey:", .{objc.nsString(key)});
}

fn dictionary(value: ?objc.Object) ?objc.Object {
    const v = value orelse return null;
    return if (objc.msg(objc.BOOL, v, "isKindOfClass:", .{objc.class("NSDictionary")})) v else null;
}

fn string(value: ?objc.Object) []const u8 {
    const v = value orelse return "";
    if (!objc.msg(objc.BOOL, v, "isKindOfClass:", .{objc.class("NSString")})) return "";
    return objc.fromNSString(v);
}

/// macOS calls the pane "Wi‑Fi" with a nonbreaking hyphen. Keep typing
/// the usual "Wi-Fi" useful with the launcher's ASCII fuzzy matcher.
fn normalizeName(buf: []u8, raw: []const u8) ?[]const u8 {
    if (raw.len > buf.len) return null;
    var from: usize = 0;
    var to: usize = 0;
    while (from < raw.len) : (to += 1) {
        if (std.mem.startsWith(u8, raw[from..], "\xe2\x80\x91") or std.mem.startsWith(u8, raw[from..], "\xe2\x80\x90")) {
            buf[to] = '-';
            from += 3;
        } else if (std.mem.startsWith(u8, raw[from..], "\xc2\xa0")) {
            buf[to] = ' ';
            from += 2;
        } else {
            buf[to] = raw[from];
            from += 1;
        }
    }
    return buf[0..to];
}

test "localized settings titles accept ordinary keyboard punctuation" {
    var buf: [128]u8 = undefined;
    try std.testing.expectEqualStrings("Wi-Fi", normalizeName(&buf, "Wi‑Fi").?);
    try std.testing.expectEqualStrings("Wallet & Apple Pay", normalizeName(&buf, "Wallet & Apple\xc2\xa0Pay").?);
}
