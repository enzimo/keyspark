//! Key combinations the whole system hands to this app, from any app:
//! Carbon's hot keys, which every launcher uses (they need no
//! Accessibility permission, and the keys go to no other app). One opens
//! the panel; the others open apps (app_keys.zig).
const std = @import("std");

const EventTypeSpec = extern struct { class: u32, kind: u32 };
const HotKeyId = extern struct { signature: u32, id: u32 };
const Handler = *const fn (call: ?*anyopaque, event: ?*anyopaque, user: ?*anyopaque) callconv(.c) i32;

extern "c" fn GetApplicationEventTarget() ?*anyopaque;
extern "c" fn InstallEventHandler(target: ?*anyopaque, handler: Handler, count: u32, list: [*]const EventTypeSpec, user: ?*anyopaque, out: ?*?*anyopaque) i32;
extern "c" fn RegisterEventHotKey(key_code: u32, modifiers: u32, id: HotKeyId, target: ?*anyopaque, options: u32, out: *?*anyopaque) i32;
extern "c" fn UnregisterEventHotKey(ref: ?*anyopaque) i32;
extern "c" fn GetEventParameter(event: ?*anyopaque, name: u32, desired: u32, actual: ?*u32, size: usize, actual_size: ?*usize, out: ?*anyopaque) i32;

/// Carbon's modifier bits.
pub const cmd: u32 = 1 << 8;
pub const shift: u32 = 1 << 9;
pub const option: u32 = 1 << 11;
pub const control: u32 = 1 << 12;
/// kVK_Space.
pub const space: u32 = 49;

pub const Pressed = struct { ctx: *anyopaque, func: *const fn (ctx: *anyopaque) void };
pub const AppPressed = struct { ctx: *anyopaque, func: *const fn (ctx: *anyopaque, i: usize) void };

/// The panel's key is id 1; app `i`'s is `app_base + i`.
const panel_id: u32 = 1;
const app_base: u32 = 100;
pub const max_apps = 24;

var pressed: ?Pressed = null;
var app_pressed: ?AppPressed = null;
var installed = false;
var current: ?*anyopaque = null;
var apps: [max_apps]?*anyopaque = @splat(null);

fn handle(_: ?*anyopaque, event: ?*anyopaque, _: ?*anyopaque) callconv(.c) i32 {
    var id: HotKeyId = .{ .signature = 0, .id = panel_id };
    // kEventParamDirectObject, typeEventHotKeyID: which key it was.
    _ = GetEventParameter(event, fourcc("----"), fourcc("hkid"), null, @sizeOf(HotKeyId), null, &id);
    if (id.id >= app_base and id.id < app_base + max_apps) {
        if (app_pressed) |p| p.func(p.ctx, id.id - app_base);
        return 0;
    }
    if (pressed) |p| p.func(p.ctx);
    return 0;
}

fn install() !void {
    if (installed) return;
    const spec = [_]EventTypeSpec{.{ .class = fourcc("keyb"), .kind = 5 }}; // kEventHotKeyPressed
    if (InstallEventHandler(GetApplicationEventTarget(), &handle, 1, &spec, null, null) != 0) return error.HandlerFailed;
    installed = true;
}

/// Calls `on` on the main thread each time `key` with `modifiers` is
/// pressed. One panel key per app: registering again replaces it. Carbon
/// grants it even when another app holds the same keys (`shortcut.zig`
/// looks for those).
pub fn registerKey(key: u32, modifiers: u32, on: Pressed) !void {
    pressed = on;
    try install();
    if (current) |r| _ = UnregisterEventHotKey(r);
    current = null;
    if (RegisterEventHotKey(key, modifiers, .{ .signature = fourcc("nsPL"), .id = panel_id }, GetApplicationEventTarget(), 0, &current) != 0) return error.HotKeyTaken;
}

/// `choice`'s key with its modifiers (hotkey.zig).
pub fn register(choice: @import("shortcut.zig").Choice, on: Pressed) !void {
    return registerKey(choice.code, choice.mods, on);
}

/// Gives the key back (while another is recorded); `register` takes one again.
pub fn unregister() void {
    if (current) |r| _ = UnregisterEventHotKey(r);
    current = null;
}

/// The apps' keys, in place of any before: `on` hears which was pressed,
/// by its place in `choices`. How many Carbon refused.
pub fn registerApps(choices: []const @import("shortcut.zig").Choice, on: AppPressed) !usize {
    app_pressed = on;
    try install();
    unregisterApps();
    var refused: usize = 0;
    for (choices[0..@min(choices.len, max_apps)], 0..) |c, i| {
        const id: HotKeyId = .{ .signature = fourcc("nsPL"), .id = app_base + @as(u32, @intCast(i)) };
        if (RegisterEventHotKey(c.code, c.mods, id, GetApplicationEventTarget(), 0, &apps[i]) != 0) {
            apps[i] = null;
            refused += 1;
        }
    }
    return refused;
}

/// Whether app `i`'s key was given by the last `registerApps`.
pub fn appRegistered(i: usize) bool {
    return i < max_apps and apps[i] != null;
}

/// Gives the apps' keys back (while a key is recorded).
pub fn unregisterApps() void {
    for (&apps) |*r| {
        if (r.*) |ref| _ = UnregisterEventHotKey(ref);
        r.* = null;
    }
}

fn fourcc(comptime s: *const [4]u8) u32 {
    return std.mem.readInt(u32, s, .big);
}

test "four characters read as Carbon's codes" {
    try std.testing.expectEqual(@as(u32, 0x6B657962), fourcc("keyb"));
    try std.testing.expectEqual(@as(u32, 0x686B6964), fourcc("hkid"));
}
