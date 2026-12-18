//! Dynamic panel height fitting, result counts, whole-row scrolling, and
//! launcher Actions (⌘K), Favorites, Aliases, and Quicklinks.
const std = @import("std");
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const Index = @import("apps.zig").Index;
const view = @import("view.zig");
const font = @import("font.zig");
const results = @import("results.zig");
const suggest = @import("suggest.zig");
const personal = @import("personal.zig");
const prefs = @import("prefs.zig");
const tests = @import("tests.zig");

const placeholder = "Search apps, files, settings…";

fn tenApps(ix: *Index) !void {
    for ([_][]const u8{ "Safari", "Mail", "Maps", "Music", "Notes", "Numbers", "Pages", "Photos", "Calendar", "Calculator" }) |n| {
        var buf: [64]u8 = undefined;
        try ix.add(n, try std.fmt.bufPrint(&buf, "/Applications/{s}.app", .{n}));
    }
    ix.sort();
}

test "the panel fits suggestions and answers, and a long list scrolls by whole rows" {
    const gpa = std.testing.allocator;
    var ix: Index = .init(gpa);
    defer ix.deinit();
    try tenApps(&ix);
    ix.starters = &.{ "Safari", "Mail", "Maps", "Music", "Notes", "Numbers" };
    var web: tests.Web = .{};
    var s: view.Nanolight = .{ .index = &ix };
    defer s.query.deinit();
    defer s.library.deinit();
    defer s.actions.deinit();
    s.host = web.host();
    s.reveal();
    var t: ui.Tester = undefined;
    try t.init(gpa, .init(&s, view.Nanolight.view), .{ .width = view.width, .height = view.max_height, .theme = font.themed(.light) });
    defer t.deinit();
    t.settle(1);
    // Six suggestions and one heading; then just the calculator card.
    try std.testing.expectEqual(@as(f32, 374), s.last_h);
    try std.testing.expect(t.hasText("Close"));
    const field_y = t.findText(placeholder).?.y;

    tests.press(&t, &.{.{ .insert = "2+2" }});
    try std.testing.expectEqual(@as(f32, 226), s.last_h);
    try std.testing.expect(t.hasText("Keyspark · 1 result"));
    try std.testing.expect(t.hasText("Clear"));

    tests.press(&t, &.{ .{ .command = .select_all }, .{ .command = .delete_backward } });
    try std.testing.expectEqual(@as(f32, 374), s.last_h);
    try std.testing.expectEqual(field_y, t.findText(placeholder).?.y);
    try std.testing.expect(t.hasText("Close"));

    // Long list caps at rows_height and scrolls to reveal the last row.
    tests.press(&t, &.{.{ .insert = "a" }});
    var four: suggest.List = .{};
    for ([_][]const u8{ "a1", "a2", "a3", "a4" }) |w| four.push(w);
    s.answered("a", &four);
    t.frame();
    try std.testing.expectEqual(view.rows_height, s.last_h);
    try std.testing.expect(s.res.n >= 10);
    var count_buf: [32]u8 = undefined;
    try std.testing.expect(t.hasText(try std.fmt.bufPrint(&count_buf, "Keyspark · {d} results", .{s.res.n})));
    const last = "Search X for “a”";
    try std.testing.expect(!t.hasText(last));
    for (0..s.res.n - 1) |_| _ = t.shortcut(.{ .key = ui.Shortcut.down });
    try std.testing.expect(t.hasText(last));
}

test "actions menu pins favorites, sets aliases, creates quicklinks, and skips Google Suggestions" {
    const gpa = std.testing.allocator;
    var mem: nanoui.kv.Memory = .{ .gpa = gpa };
    defer mem.deinit();
    const kv = mem.store();

    var ix: Index = .init(gpa);
    defer ix.deinit();
    ix.starters = &.{ "Safari", "Notes", "Mail" };
    try ix.add("Safari", "/Applications/Safari.app");
    try ix.add("Google Chrome", "/Applications/Google Chrome.app");
    try ix.add("Notes", "/System/Applications/Notes.app");
    try ix.add("Mail", "/System/Applications/Mail.app");
    ix.sort();

    var web: tests.Web = .{};
    var s: view.Nanolight = .{ .index = &ix, .kv = kv };
    defer s.query.deinit();
    defer s.library.deinit();
    defer s.actions.deinit();
    s.library = personal.Library.load(kv, gpa);
    s.host = web.host();
    s.reveal();

    var t: ui.Tester = undefined;
    try t.init(gpa, .init(&s, view.Nanolight.view), .{ .width = view.width, .height = view.max_height, .dark = true });
    defer t.deinit();
    t.settle(1);

    // Built-in starter quicklink `gh` expands URL and never queries Google Suggestions.
    tests.press(&t, &.{.{ .insert = "gh nanoui" }});
    try std.testing.expectEqual(@as(usize, 1), s.res.n);
    try std.testing.expectEqual(results.Kind.saved, s.res.rows[0].kind);
    try std.testing.expectEqual(@as(usize, 0), web.asked_len);
    try std.testing.expect(t.containsText("Search GitHub for"));
    tests.press(&t, &.{.{ .command = .insert_newline }});
    try std.testing.expectEqualStrings("https://github.com/search?q=nanoui", web.probe.opened[0..web.probe.opened_len]);

    // Open Actions with ⌘K on Chrome, Escape closes without clearing query.
    web.probe = .{};
    s.reveal();
    t.settle(1);
    tests.press(&t, &.{.{ .insert = "chrome" }});
    try std.testing.expect(t.shortcut(.{ .key = 'k', .cmd = true }));
    t.settle(1);
    try std.testing.expect(t.hasText("Actions"));
    try std.testing.expect(t.hasText("Pin to Favorites"));
    try std.testing.expect(t.hasText("Set Alias…"));
    try std.testing.expect(t.shortcut(.{ .key = ui.Shortcut.escape }));
    t.settle(1);
    try std.testing.expectEqualStrings("chrome", s.query.text());

    // Pin Chrome to Favorites via ⌘K -> ⌘P.
    try std.testing.expect(t.shortcut(.{ .key = 'k', .cmd = true }));
    t.settle(1);
    try std.testing.expect(t.shortcut(.{ .key = 'p', .cmd = true }));
    t.settle(1);
    try std.testing.expect(kv.has(prefs.favorites));

    // Empty query now shows Favorites above Suggestions without duplicating Chrome.
    tests.press(&t, &.{ .{ .command = .select_all }, .{ .command = .delete_backward } });
    try std.testing.expect(t.hasText("Favorites"));
    try std.testing.expect(t.hasText("Suggestions"));
    try std.testing.expectEqual(@as(usize, 1), s.res.pins);
    try std.testing.expectEqual(ix.findPath("/Applications/Google Chrome.app").?, s.res.rows[0].app);

    // Set Alias `gc` on Chrome via ⌘K -> ⌘E.
    try std.testing.expect(t.shortcut(.{ .key = 'k', .cmd = true }));
    t.settle(1);
    try std.testing.expect(t.shortcut(.{ .key = 'e', .cmd = true }));
    t.settle(1);
    try std.testing.expect(t.hasText("Application Alias"));
    tests.press(&t, &.{ .{ .insert = "gc" }, .{ .command = .insert_newline } });
    t.settle(1);

    // Typing `gc` puts Google Chrome first and skips Google Suggestions.
    web.asked_len = 0;
    tests.press(&t, &.{.{ .insert = "gc" }});
    try std.testing.expectEqual(@as(usize, 0), web.asked_len);
    try std.testing.expectEqual(results.Kind.app, s.res.rows[0].kind);
    try std.testing.expectEqual(ix.findPath("/Applications/Google Chrome.app").?, s.res.rows[0].app);

    // Copy Path via ⌘K -> ⌘C copies to clipboard and updates footer note.
    try std.testing.expect(t.shortcut(.{ .key = 'k', .cmd = true }));
    t.settle(1);
    try std.testing.expect(t.shortcut(.{ .key = 'c', .cmd = true }));
    t.settle(1);
    try std.testing.expectEqualStrings("/Applications/Google Chrome.app", t.clipboard.items);
    try std.testing.expectEqualStrings("Copied", s.note);

    // Create a custom quicklink via ⌘K -> ⌘L.
    try std.testing.expect(t.shortcut(.{ .key = 'k', .cmd = true }));
    t.settle(1);
    try std.testing.expect(t.shortcut(.{ .key = 'l', .cmd = true }));
    t.settle(1);
    try std.testing.expect(t.hasText("Create Quicklink"));
    s.actions.fields[0].set("docs");
    s.actions.fields[1].set("Docs");
    s.actions.fields[2].set("https://example.org/search?q={query}");
    tests.press(&t, &.{.{ .command = .insert_newline }});
    t.settle(1);

    web.asked_len = 0;
    web.probe = .{};
    tests.press(&t, &.{ .{ .command = .select_all }, .{ .command = .delete_backward }, .{ .insert = "docs zig" } });
    try std.testing.expectEqual(@as(usize, 0), web.asked_len);
    try std.testing.expectEqual(@as(usize, 1), s.res.n);
    try std.testing.expectEqual(results.Kind.saved, s.res.rows[0].kind);
    tests.press(&t, &.{.{ .command = .insert_newline }});
    try std.testing.expectEqualStrings("https://example.org/search?q=zig", web.probe.opened[0..web.probe.opened_len]);
}
