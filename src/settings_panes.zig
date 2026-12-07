//! Search words for installed System Settings panes. Discovery stays dynamic.
const std = @import("std");
const search = @import("search.zig");
const prefix = @import("system_settings.zig").prefix;
const Entry = struct { id: []const u8, keywords: []const []const u8 };
const all = [_]Entry{
    .{ .id = "com.apple.wifi-settings-extension", .keywords = &.{ "wifi", "wireless" } },
    .{ .id = "com.apple.Network-Settings.extension", .keywords = &.{ "ethernet", "internet", "firewall", "proxy", "dns" } },
    .{ .id = "com.apple.Notifications-Settings.extension", .keywords = &.{ "alerts", "banners" } },
    .{ .id = "com.apple.Sound-Settings.extension", .keywords = &.{ "volume", "audio", "speakers", "microphone", "output", "input" } },
    .{ .id = "com.apple.Focus-Settings.extension", .keywords = &.{ "do not disturb", "dnd" } },
    .{ .id = "com.apple.Screen-Time-Settings.extension", .keywords = &.{ "parental controls", "app limits" } },
    .{ .id = "com.apple.SystemProfiler.AboutExtension", .keywords = &.{ "about this mac", "serial number", "macos version" } },
    .{ .id = "com.apple.Software-Update-Settings.extension", .keywords = &.{ "update macos", "upgrade" } },
    .{ .id = "com.apple.settings.Storage", .keywords = &.{ "disk space", "free space" } },
    .{ .id = "com.apple.AirDrop-Handoff-Settings.extension", .keywords = &.{ "airplay receiver", "continuity" } },
    .{ .id = "com.apple.LoginItems-Settings.extension", .keywords = &.{ "open at login", "startup items", "background items", "extensions" } },
    .{ .id = "com.apple.Localization-Settings.extension", .keywords = &.{ "language", "region", "locale", "date format" } },
    .{ .id = "com.apple.Date-Time-Settings.extension", .keywords = &.{ "clock", "time zone" } },
    .{ .id = "com.apple.Sharing-Settings.extension", .keywords = &.{ "file sharing", "screen sharing", "remote login", "ssh", "computer name" } },
    .{ .id = "com.apple.Time-Machine-Settings.extension", .keywords = &.{"backup"} },
    .{ .id = "com.apple.Transfer-Reset-Settings.extension", .keywords = &.{ "erase all content", "factory reset" } },
    .{ .id = "com.apple.Profiles-Settings.extension", .keywords = &.{ "profiles", "mdm" } },
    .{ .id = "com.apple.Appearance-Settings.extension", .keywords = &.{ "dark mode", "light mode", "accent color", "theme" } },
    .{ .id = "com.apple.Accessibility-Settings.extension", .keywords = &.{ "voiceover", "zoom", "reduce motion" } },
    .{ .id = "com.apple.ControlCenter-Settings.extension", .keywords = &.{"menu bar"} },
    .{ .id = "com.apple.Siri-Settings.extension", .keywords = &.{ "apple intelligence", "dictation" } },
    .{ .id = "com.apple.settings.PrivacySecurity.extension", .keywords = &.{ "permissions", "full disk access", "accessibility access", "location services", "camera access", "filevault", "gatekeeper" } },
    .{ .id = "com.apple.Desktop-Settings.extension", .keywords = &.{ "dock", "mission control", "hot corners", "stage manager", "widgets" } },
    .{ .id = "com.apple.Displays-Settings.extension", .keywords = &.{ "monitor", "resolution", "brightness", "night shift" } },
    .{ .id = "com.apple.Wallpaper-Settings.extension", .keywords = &.{ "background", "desktop picture" } },
    .{ .id = "com.apple.Battery-Settings.extension", .keywords = &.{ "energy", "power", "low power mode" } },
    .{ .id = "com.apple.Lock-Screen-Settings.extension", .keywords = &.{ "screen saver", "require password" } },
    .{ .id = "com.apple.Touch-ID-Settings.extension", .keywords = &.{ "fingerprint", "password" } },
    .{ .id = "com.apple.Users-Groups-Settings.extension", .keywords = &.{ "accounts", "users", "guest user" } },
    .{ .id = "com.apple.Internet-Accounts-Settings.extension", .keywords = &.{ "mail accounts", "email accounts" } },
    .{ .id = "com.apple.Game-Controller-Settings.extension", .keywords = &.{"gamepad"} },
    .{ .id = "com.apple.Keyboard-Settings.extension", .keywords = &.{ "keyboard shortcuts", "input sources", "key repeat" } },
    .{ .id = "com.apple.Mouse-Settings.extension", .keywords = &.{ "pointer speed", "natural scrolling" } },
    .{ .id = "com.apple.Trackpad-Settings.extension", .keywords = &.{ "gestures", "tap to click", "natural scrolling" } },
    .{ .id = "com.apple.Print-Scan-Settings.extension", .keywords = &.{"printer"} },
    .{ .id = "com.apple.systempreferences.AppleIDSettings", .keywords = &.{ "apple id", "icloud" } },
    .{ .id = "com.apple.Family-Settings.extension", .keywords = &.{"family sharing"} },
};

pub fn match(query: []const u8, target: []const u8) ?search.Match {
    if (!std.mem.startsWith(u8, target, prefix)) return null;
    var q = std.mem.trim(u8, query, " ");
    for ([_][]const u8{ " settings", " preferences", " pane" }) |tail| {
        if (q.len > tail.len and std.ascii.endsWithIgnoreCase(q, tail)) q = std.mem.trimEnd(u8, q[0 .. q.len - tail.len], " ");
    }
    if (q.len < 2) return null;
    var best: ?search.Match = null;
    for (all) |pane| {
        if (!std.mem.eql(u8, target[prefix.len..], pane.id)) continue;
        for (pane.keywords) |word| if (search.score(q, word)) |m| {
            if (m.score < 500) continue;
            if (best == null or m.score - 40 > best.?.score) best = .{ .score = m.score - 40 };
        };
    }
    return best;
}

test "Settings keywords match only their installed target and never highlight its name" {
    const t = std.testing;
    const wifi = prefix ++ "com.apple.wifi-settings-extension";
    const m = match("wireless settings", wifi).?;
    try t.expectEqual(@as(u8, 0), m.n);
    try t.expect(match("wireless", prefix ++ "com.apple.Sound-Settings.extension") == null);
    try t.expect(match("wireless", "/Applications/Wi-Fi.app") == null);
}
