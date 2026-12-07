//! A command's screen in the panel (command_view.zig), driven through a
//! Tester: a script's output, a list's rows and actions, a form. No
//! process runs; what a host would say is handed to the screen directly.
const std = @import("std");
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const Index = @import("apps.zig").Index;
const view = @import("view.zig");
const model = @import("command_model.zig");
const Ext = @import("command_view.zig").Ext;

const Heard = struct {
    buf: [4096]u8 = undefined,
    len: usize = 0,

    fn said(ctx: *anyopaque, line: []const u8) void {
        const h: *Heard = @ptrCast(@alignCast(ctx));
        const n = @min(line.len, h.buf.len - h.len);
        @memcpy(h.buf[h.len..][0..n], line[0..n]);
        h.len += n;
    }

    fn text(h: *const Heard) []const u8 {
        return h.buf[0..h.len];
    }
};

fn noop(_: *anyopaque) void {}
fn noopOpen(_: *anyopaque, _: []const u8) void {}

test "extension passwords are masked and dropdowns can choose past four options" {
    const gpa = std.testing.allocator;
    var ix: Index = .init(gpa);
    defer ix.deinit();
    var s: view.Nanolight = .{ .index = &ix };
    defer s.query.deinit();
    var ext: Ext = .{ .gpa = gpa, .back = &s.query };
    defer ext.deinit();
    s.ext = &ext;
    var heard: Heard = .{};
    ext.start("Preferences", null, .{ .ctx = &heard, .func = Heard.said });
    var arena: std.heap.ArenaAllocator = .init(gpa);
    const a = arena.allocator();
    const fields = try a.dupe(model.Field, &.{
        .{ .id = "token", .type = "password", .title = "Token", .value = .{ .string = "private-token" } },
        .{ .id = "choice", .type = "dropdown", .title = "Choice", .value = .{ .string = "4" }, .options = &.{
            .{ .value = "0", .title = "Zero" },  .{ .value = "1", .title = "One" },  .{ .value = "2", .title = "Two" },
            .{ .value = "3", .title = "Three" }, .{ .value = "4", .title = "Four" }, .{ .value = "5", .title = "Five" },
        } },
    });
    ext.show(arena, .{ .kind = "form", .title = "Preferences", .fields = fields });
    var t: ui.Tester = undefined;
    try t.init(gpa, .init(&s, view.Nanolight.view), .{ .width = view.width, .height = view.max_height, .dark = true });
    defer t.deinit();
    t.settle(1);
    try std.testing.expect(!t.hasText("private-token"));
    try std.testing.expect(t.hasText("Four"));
    try t.clickText("›");
    t.settle(0.2);
    try std.testing.expect(std.mem.indexOf(u8, heard.text(), "\"value\":\"5\"") != null);
}

test "a script's output shows every line, and Escape gives the search its keys back" {
    const gpa = std.testing.allocator;
    var ix: Index = .init(gpa);
    defer ix.deinit();
    var s: view.Nanolight = .{ .index = &ix };
    defer s.query.deinit();
    var probe: u8 = 0;
    s.host = .{ .ctx = &probe, .open = noopOpen, .hide = noop };
    var ext: Ext = .{ .gpa = gpa, .back = &s.query };
    defer ext.deinit();
    s.ext = &ext;
    s.reveal();
    var heard: Heard = .{};
    ext.start("System Info", null, .{ .ctx = &heard, .func = Heard.said });
    var t: ui.Tester = undefined;
    try t.init(gpa, .init(&s, view.Nanolight.view), .{ .width = view.width, .height = view.max_height, .dark = true });
    defer t.deinit();
    // As a script prints: its first line, then the rest.
    for ([_][]const u8{ "", "Linux 6.17 on x86_64\n", "Linux 6.17 on x86_64\nUp: 3 min\n\nFilesystem Size Used\n/dev/vda1 10G 2G" }) |sofar| {
        var arena: std.heap.ArenaAllocator = .init(gpa);
        const out = try arena.allocator().dupe(u8, sofar);
        ext.show(arena, .{ .kind = "detail", .title = "System Info", .output = out, .loading = sofar.len < 40 });
        t.settle(0.2);
    }
    t.settle(1);
    if (std.c.getenv("NANOLIGHT_SHOT")) |p| try t.screenshot(std.mem.span(p));
    try std.testing.expect(t.hasText("Linux 6.17 on x86_64"));
    try std.testing.expect(t.hasText("Up: 3 min"));
    try std.testing.expect(t.hasText("/dev/vda1 10G 2G"));
    _ = t.shortcut(.{ .key = ui.Shortcut.escape });
    try std.testing.expect(std.mem.indexOf(u8, heard.text(), "\"pop\"") != null);
    // The runner stops the screen on a pop; the search has the keys again.
    ext.stop();
    t.settle(1);
    t.typeText("gre");
    t.settle(1);
    try std.testing.expectEqualStrings("gre", s.query.text());
}

test "a list's rows, its actions on ⌘K, and Return runs the first" {
    const gpa = std.testing.allocator;
    var ix: Index = .init(gpa);
    defer ix.deinit();
    var s: view.Nanolight = .{ .index = &ix };
    defer s.query.deinit();
    var probe: u8 = 0;
    s.host = .{ .ctx = &probe, .open = noopOpen, .hide = noop };
    var ext: Ext = .{ .gpa = gpa, .back = &s.query };
    defer ext.deinit();
    s.ext = &ext;
    var heard: Heard = .{};
    ext.start("Hacker News", null, .{ .ctx = &heard, .func = Heard.said });
    var arena: std.heap.ArenaAllocator = .init(gpa);
    const line = "{\"type\":\"render\",\"view\":{\"kind\":\"list\",\"sections\":[{\"title\":\"Front Page\",\"items\":[{\"id\":\"a\",\"title\":\"Show HN: Nanolight\",\"subtitle\":\"rach\",\"icon\":{\"text\":\"1\"},\"accessories\":[\"128\"],\"actions\":[{\"id\":\"open\",\"title\":\"Open in Browser\"},{\"id\":\"copy\",\"title\":\"Copy Link\"}]},{\"id\":\"b\",\"title\":\"Zig 0.17\",\"actions\":[{\"id\":\"open2\",\"title\":\"Open in Browser\"}]}]}]}}";
    const m = try model.parse(arena.allocator(), line);
    ext.show(arena, m.view.?);
    var t: ui.Tester = undefined;
    try t.init(gpa, .init(&s, view.Nanolight.view), .{ .width = view.width, .height = view.max_height, .dark = true });
    defer t.deinit();
    t.settle(1);
    try std.testing.expect(t.hasText("Front Page"));
    try std.testing.expect(t.hasText("Show HN: Nanolight"));
    try std.testing.expect(t.hasText("128"));
    try std.testing.expect(t.shortcut(.{ .key = 'k', .cmd = true }));
    t.settle(1);
    try std.testing.expect(t.hasText("Copy Link"));
    _ = t.shortcut(.{ .key = ui.Shortcut.down });
    t.textOps(&.{.{ .command = .insert_newline }});
    t.settle(1);
    try std.testing.expect(std.mem.indexOf(u8, heard.text(), "\"id\":\"copy\"") != null);
}

test "a script's arguments: typed at once, Return runs it" {
    const gpa = std.testing.allocator;
    var ix: Index = .init(gpa);
    defer ix.deinit();
    var s: view.Nanolight = .{ .index = &ix };
    defer s.query.deinit();
    var probe: u8 = 0;
    s.host = .{ .ctx = &probe, .open = noopOpen, .hide = noop };
    var ext: Ext = .{ .gpa = gpa, .back = &s.query };
    defer ext.deinit();
    s.ext = &ext;
    var heard: Heard = .{};
    ext.start("Greet", null, .{ .ctx = &heard, .func = Heard.said });
    var arena: std.heap.ArenaAllocator = .init(gpa);
    const a = arena.allocator();
    const fields = try a.dupe(model.Field, &.{.{ .id = "arg1", .type = "text", .title = "Name", .value = .{ .string = "" } }});
    const acts = try a.dupe(model.Action, &.{.{ .id = "run", .title = "Run" }});
    ext.show(arena, .{ .kind = "form", .title = "Greet", .fields = fields, .actions = acts });
    var t: ui.Tester = undefined;
    try t.init(gpa, .init(&s, view.Nanolight.view), .{ .width = view.width, .height = view.max_height, .dark = true });
    defer t.deinit();
    t.settle(1);
    t.typeText("Rach");
    t.settle(0.2);
    t.textOps(&.{.{ .command = .insert_newline }});
    t.settle(0.2);
    try std.testing.expect(std.mem.indexOf(u8, heard.text(), "\"value\":\"Rach\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, heard.text(), "\"id\":\"run\"") != null);
}

test "a compact script's last line, as the detail's heading" {
    const gpa = std.testing.allocator;
    var ix: Index = .init(gpa);
    defer ix.deinit();
    var s: view.Nanolight = .{ .index = &ix };
    defer s.query.deinit();
    var probe: u8 = 0;
    s.host = .{ .ctx = &probe, .open = noopOpen, .hide = noop };
    var ext: Ext = .{ .gpa = gpa, .back = &s.query };
    defer ext.deinit();
    s.ext = &ext;
    var heard: Heard = .{};
    ext.start("Greet", null, .{ .ctx = &heard, .func = Heard.said });
    var arena: std.heap.ArenaAllocator = .init(gpa);
    const md = try arena.allocator().dupe(u8, "# Hello, Rach - from a script");
    ext.show(arena, .{ .kind = "detail", .title = "Greet", .markdown = md });
    var t: ui.Tester = undefined;
    try t.init(gpa, .init(&s, view.Nanolight.view), .{ .width = view.width, .height = view.max_height, .dark = true });
    defer t.deinit();
    t.settle(1);
    if (std.c.getenv("NANOLIGHT_SHOT2")) |p| try t.screenshot(std.mem.span(p));
    try std.testing.expect(t.hasText("Hello, Rach - from a script"));
}

test "a running command keeps its own copy of its icon" {
    const gpa = std.testing.allocator;
    var ext: Ext = .{ .gpa = gpa };
    defer ext.deinit();
    var heard: Heard = .{};
    // The rows' index owns the bytes it hands over, and may free them
    // (the panel opening finds the apps again) while the command runs.
    const png = try gpa.dupe(u8, "\x89PNG icon");
    ext.start("Hacker News", png, .{ .ctx = &heard, .func = Heard.said });
    try std.testing.expect(ext.icon.?.ptr != png.ptr);
    gpa.free(png);
    try std.testing.expectEqualStrings("\x89PNG icon", ext.icon.?);
    // A second start and a stop let the copy go (the allocator checks).
    ext.start("Dad Jokes", "\x89PNG other", .{ .ctx = &heard, .func = Heard.said });
    try std.testing.expectEqualStrings("\x89PNG other", ext.icon.?);
    ext.stop();
    try std.testing.expect(ext.icon == null);
}

test "a command's confirmation: Return says yes, Escape no" {
    const gpa = std.testing.allocator;
    var ix: Index = .init(gpa);
    defer ix.deinit();
    var s: view.Nanolight = .{ .index = &ix };
    defer s.query.deinit();
    var probe: u8 = 0;
    s.host = .{ .ctx = &probe, .open = noopOpen, .hide = noop };
    var ext: Ext = .{ .gpa = gpa, .back = &s.query };
    defer ext.deinit();
    s.ext = &ext;
    var heard: Heard = .{};
    // A no-view command: nothing is on its screen but what it asks.
    ext.start("Clear History", null, .{ .ctx = &heard, .func = Heard.said });
    ext.confirm("7", "Clear the history?", "It can't be undone.", "Clear");
    var t: ui.Tester = undefined;
    try t.init(gpa, .init(&s, view.Nanolight.view), .{ .width = view.width, .height = view.max_height, .dark = true });
    defer t.deinit();
    t.settle(1);
    if (std.c.getenv("NANOLIGHT_SHOT3")) |p| try t.screenshot(std.mem.span(p));
    try std.testing.expect(t.hasText("Clear the history?"));
    try std.testing.expect(t.hasText("It can't be undone."));
    try std.testing.expect(t.hasText("Cancel"));
    t.textOps(&.{.{ .command = .insert_newline }});
    t.settle(0.2);
    try std.testing.expectEqualStrings("{\"type\":\"reply\",\"id\":7,\"result\":true}\n", heard.text());
    try std.testing.expect(!ext.asking);
    try std.testing.expect(!t.hasText("Clear the history?"));

    heard.len = 0;
    ext.confirm("8", "Delete the note?", "", "");
    t.settle(0.5);
    try std.testing.expect(t.hasText("Delete the note?"));
    _ = t.shortcut(.{ .key = ui.Shortcut.escape });
    t.settle(0.2);
    // No: and Escape doesn't leave the command too.
    try std.testing.expectEqualStrings("{\"type\":\"reply\",\"id\":8,\"result\":false}\n", heard.text());
    try std.testing.expect(ext.open);
}
