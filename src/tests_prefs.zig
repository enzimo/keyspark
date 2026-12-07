//! Issues #8, #9 and #10 through the Tester: the panel's first frame on
//! the Mac, searches sent to the browser, and the two Settings rows.
const std = @import("std");
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const Index = @import("apps.zig").Index;
const view = @import("view.zig");
const settings_view = @import("settings_view.zig");
const tests = @import("tests.zig");
const shortcut = @import("shortcut.zig");
const mac = @import("builtin").os.tag == .macos;
const placeholder = "Search apps, files, settings…";

/// Where the field's placeholder is in the first frame after the panel
/// shows, and once it has settled.
fn firstAndSettled(fades: bool) ![2]ui.Rect {
    const gpa = std.testing.allocator;
    var ix: Index = .init(gpa);
    defer ix.deinit();
    var s: view.Nanolight = .{ .index = &ix, .window_fades = fades, .margin = view.shadow_margin };
    defer s.query.deinit();
    s.reveal();
    var t: ui.Tester = undefined;
    try t.init(gpa, .init(&s, view.Nanolight.view), .{ .width = view.width + 2 * view.shadow_margin, .height = view.max_height, .dark = true });
    defer t.deinit();
    t.frame();
    const first = t.findText(placeholder) orelse return error.NoField;
    t.settle(1);
    return .{ first, t.findText(placeholder) orelse return error.NoField };
}

test "on the Mac the panel's first frame is where it settles (issue #9)" {
    // The window fades in, the system's glass with it: the panel drawn
    // over that glass comes in at once, not from above and transparent.
    const r = try firstAndSettled(true);
    try std.testing.expectEqual(r[1].y, r[0].y);
    try std.testing.expectEqual(r[1].x, r[0].x);
    // Over its own glass (the film, the promo) it still comes in: this is
    // what the Mac's panel did over a glass that didn't.
    const own = try firstAndSettled(false);
    try std.testing.expect(own[0].y < own[1].y);
}

fn findRow(t: *ui.Tester, s: *view.Nanolight, words: []const u8) void {
    tests.press(t, &.{ .{ .command = .select_all }, .{ .command = .delete_backward }, .{ .insert = words } });
    while (s.res.rows[s.sel].kind != .search_web) _ = t.shortcut(.{ .key = ui.Shortcut.down });
}

test "searches can open in the browser, ⌘↩ showing them in the panel (issue #10)" {
    const gpa = std.testing.allocator;
    var ix: Index = .init(gpa);
    defer ix.deinit();
    try ix.add("Safari", "/Applications/Safari.app");
    var web: tests.Web = .{};
    var s: view.Nanolight = .{ .index = &ix, .searches_out = true };
    defer s.query.deinit();
    s.host = web.host();
    s.reveal();
    var t: ui.Tester = undefined;
    try t.init(gpa, .init(&s, view.Nanolight.view), .{ .width = view.width, .height = view.max_height, .dark = true });
    defer t.deinit();
    t.settle(1);
    // Return: the browser, and the panel goes.
    findRow(&t, &s, "pizza");
    tests.press(&t, &.{.{ .command = .insert_newline }});
    try std.testing.expectEqualStrings("https://www.google.com/search?q=pizza", web.probe.opened[0..web.probe.opened_len]);
    try std.testing.expect(web.probe.hidden and web.page_len == null and !s.previewing);
    // ⌘↩: the page in the panel, which stays.
    web.probe = .{};
    s.reveal();
    t.settle(1);
    findRow(&t, &s, "pasta");
    try std.testing.expect(t.shortcut(.{ .key = ui.Shortcut.enter, .cmd = true }));
    try std.testing.expectEqualStrings("https://www.google.com/search?q=pasta", web.page[0..web.page_len.?]);
    try std.testing.expect(!web.probe.hidden and web.probe.opened_len == 0 and s.previewing);
}

test "Settings hides the menu bar icon and sends searches out (issues #8, #10)" {
    if (!mac) return error.SkipZigTest;
    const gpa = std.testing.allocator;
    var ix: Index = .init(gpa);
    defer ix.deinit();
    var prefs: tests.Prefs = .{};
    prefs.init();
    var s: view.Nanolight = .{ .index = &ix };
    defer s.query.deinit();
    s.host = prefs.host();
    s.openSettings();
    var t: ui.Tester = undefined;
    try t.init(gpa, .init(&s, view.Nanolight.view), .{ .width = view.width, .height = view.max_height, .dark = true });
    defer t.deinit();
    t.settle(1);
    try t.clickText("Show in Menu Bar");
    t.settle(1);
    try std.testing.expect(!prefs.menu_bar_on);
    try t.clickText("Open Searches in Browser");
    t.settle(1);
    try std.testing.expect(s.searches_out and prefs.searches_out.?);
    // Twice more each: back as they were.
    try t.clickText("Show in Menu Bar");
    try t.clickText("Open Searches in Browser");
    t.settle(1);
    try std.testing.expect(prefs.menu_bar_on and !s.searches_out and !prefs.searches_out.?);
    // Settings fits the window; what is below scrolls, and ↑ from the
    // first row (round to the last) brings it into view.
    try std.testing.expect(settings_view.height <= view.max_height);
    try std.testing.expect(t.shortcut(.{ .key = ui.Shortcut.up }));
    t.settle(3);
    const quit = t.findText("Quit Nanolight").?;
    try std.testing.expect(quit.y + quit.h <= settings_view.height);
}

test "an app gets a key of its own: chosen in the panel, recorded in Settings" {
    if (!mac) return error.SkipZigTest;
    const gpa = std.testing.allocator;
    var ix: Index = .init(gpa);
    defer ix.deinit();
    try ix.add("Safari", "/Applications/Safari.app");
    try ix.add("Mail", "/System/Applications/Mail.app");
    ix.sort();
    var prefs: tests.Prefs = .{};
    prefs.init();
    var s: view.Nanolight = .{ .index = &ix };
    defer s.query.deinit();
    defer s.settings_ui.server.deinit();
    s.host = prefs.host();
    s.openSettings();
    var t: ui.Tester = undefined;
    try t.init(gpa, .init(&s, view.Nanolight.view), .{ .width = view.width, .height = view.max_height, .dark = true });
    defer t.deinit();
    t.settle(1);
    try std.testing.expect(t.hasText("App Shortcuts"));
    try t.clickText("Add App Shortcut…");
    t.settle(1);
    // The panel's search, choosing: Return takes the app back to Settings.
    try std.testing.expect(s.picking and !s.settings_ui.open);
    try std.testing.expect(t.hasText("Choose App"));
    tests.press(&t, &.{.{ .insert = "saf" }});
    tests.press(&t, &.{.{ .command = .insert_newline }});
    t.settle(1);
    try std.testing.expect(!s.picking and s.settings_ui.open and prefs.recording);
    try std.testing.expect(t.hasText("Type a shortcut for Safari"));
    // Nothing opened: the probe saw no app.
    try std.testing.expectEqual(@as(usize, 0), prefs.probe.opened_len);
    // A letter alone won't do; ⌃⌘W will.
    s.settings_ui.took(&s, shortcut.recorded(13, 0, 'w'));
    t.settle(1);
    try std.testing.expect(t.hasText("Add ⌘, ⌥ or ⌃"));
    s.settings_ui.took(&s, shortcut.recorded(13, (1 << 18) | (1 << 20), 'w'));
    t.settle(1);
    try std.testing.expect(!prefs.recording);
    try std.testing.expectEqual(@as(usize, 1), prefs.keys.n);
    try std.testing.expectEqualStrings("/Applications/Safari.app", prefs.keys.items[0].path());
    try std.testing.expect(t.hasText("⌃ ⌘ W"));
    try std.testing.expect(t.hasText("Safari"));
    // The panel's own key can't open an app.
    try t.clickText("Add App Shortcut…");
    t.settle(1);
    tests.press(&t, &.{.{ .insert = "mail" }});
    tests.press(&t, &.{.{ .command = .insert_newline }});
    t.settle(1);
    s.settings_ui.took(&s, .{ .key = prefs.key });
    t.settle(1);
    try std.testing.expect(t.hasText("That key opens Nanolight; choose another."));
    try std.testing.expectEqual(@as(usize, 1), prefs.keys.n);
    // Removed.
    try t.clickText("Remove");
    t.settle(1);
    try std.testing.expectEqual(@as(usize, 0), prefs.keys.n);
    // Esc while choosing goes back to Settings, nothing chosen.
    try t.clickText("Add App Shortcut…");
    t.settle(1);
    _ = t.shortcut(.{ .key = ui.Shortcut.escape });
    t.settle(1);
    try std.testing.expect(!s.picking and s.settings_ui.open and !prefs.recording);
}

test "the sync server's address is typed in Settings, and Connect signs in" {
    const gpa = std.testing.allocator;
    var ix: Index = .init(gpa);
    defer ix.deinit();
    var prefs: tests.Prefs = .{};
    prefs.init();
    var s: view.Nanolight = .{ .index = &ix };
    defer s.query.deinit();
    defer s.settings_ui.server.deinit();
    s.host = prefs.host();
    s.openSettings();
    var t: ui.Tester = undefined;
    try t.init(gpa, .init(&s, view.Nanolight.view), .{ .width = view.width, .height = view.max_height, .dark = true });
    defer t.deinit();
    t.settle(1);
    // Not an address: nothing kept, no sign-in.
    s.settings_ui.server.set("not an address");
    try t.clickText("Connect");
    t.settle(1);
    try std.testing.expectEqual(@as(u8, 0), prefs.signed_in);
    s.settings_ui.server.set("sync.example.com/");
    try t.clickText("Connect");
    t.settle(1);
    try std.testing.expectEqual(@as(u8, 1), prefs.signed_in);
    try std.testing.expectEqualStrings("https://sync.example.com", prefs.server_addr[0..prefs.server_len]);
}

test "recalling the panel returns to the main launcher with an empty query" {
    const gpa = std.testing.allocator;
    var index: Index = .init(gpa);
    defer index.deinit();
    var state: view.Nanolight = .{ .index = &index };
    defer state.query.deinit();
    var ext: @import("command_view.zig").Ext = .{ .gpa = gpa };
    defer ext.deinit();
    const Sender = struct {
        fn send(_: *anyopaque, _: []const u8) void {}
    };
    var context: u8 = 0;
    state.ext = &ext;
    ext.start("Old integration", null, .{ .ctx = &context, .func = Sender.send });
    state.query.set("Applications/Helium");
    try std.testing.expect(state.nav.set("/Applications", "Applications/"));
    state.previewing = true;
    state.settings_ui.show();
    state.picking = true;
    state.picking_alias = true;
    state.res.n = 1;
    state.reveal();
    try std.testing.expect(!ext.open and !state.nav.active and !state.previewing and !state.settings_ui.open);
    try std.testing.expect(!state.picking and !state.picking_alias);
    try std.testing.expectEqualStrings("", state.query.text());
    try std.testing.expectEqual(@as(usize, 0), state.res.n);
    var tester: ui.Tester = undefined;
    try tester.init(gpa, .init(&state, view.Nanolight.view), .{ .width = view.width, .height = view.max_height, .dark = true });
    defer tester.deinit();
    tester.settle(0.2);
    try std.testing.expect(tester.hasText(placeholder));
}
