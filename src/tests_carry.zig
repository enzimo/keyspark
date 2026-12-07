//! The answer stays after Return, and carries on: the panel keeps the
//! calculation on screen once it is copied, and the next one can start from
//! it ("* 2", "ans", "to ft", Tab). Through a Tester; nothing is opened.
const std = @import("std");
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const Index = @import("apps.zig").Index;
const view = @import("view.zig");
const results = @import("results.zig");
const tests = @import("tests.zig");
const press = tests.press;

const expect = std.testing.expect;
const eq = std.testing.expectEqualStrings;

fn index(gpa: std.mem.Allocator, names: []const []const u8) !Index {
    var ix: Index = .init(gpa);
    for (names) |n| {
        var buf: [96]u8 = undefined;
        try ix.add(n, try std.fmt.bufPrint(&buf, "/Applications/{s}.app", .{n}));
    }
    return ix;
}

const clear: ui.TextOp = .{ .command = .select_all };
const del: ui.TextOp = .{ .command = .delete_backward };
const enter: ui.TextOp = .{ .command = .insert_newline };

fn retype(t: *ui.Tester, q: []const u8) void {
    press(t, &.{ clear, del, .{ .insert = q } });
}

fn open(t: *ui.Tester, s: *view.Nanolight, web: *tests.Web, dark: bool) !void {
    s.host = web.host();
    s.reveal();
    try t.init(std.testing.allocator, .init(s, view.Nanolight.view), .{ .width = view.width, .height = view.max_height, .theme = if (dark) .dark_theme else .light });
    t.settle(1);
}

fn reshow(t: *ui.Tester, s: *view.Nanolight, web: *tests.Web) void {
    web.probe.hidden = false;
    s.reveal();
    t.settle(1);
}

test "Return copies the answer and the calculation stays, for each kind" {
    const gpa = std.testing.allocator;
    var ix = try index(gpa, &.{ "Safari", "Notes" });
    defer ix.deinit();
    var web: tests.Web = .{};
    var s: view.Nanolight = .{ .index = &ix };
    defer s.query.deinit();
    var t: ui.Tester = undefined;
    try open(&t, &s, &web, true);
    defer t.deinit();

    const Case = struct { q: []const u8, shown: []const u8, copied: []const u8 };
    for ([_]Case{
        .{ .q = "2^10 * 3", .shown = "3,072", .copied = "3072" },
        .{ .q = "20% of 50", .shown = "10", .copied = "10" },
        .{ .q = "50 + 10%", .shown = "55", .copied = "55" },
        .{ .q = "5 km to miles", .shown = "3.107 mi", .copied = "3.107" },
    }) |k| {
        retype(&t, k.q);
        press(&t, &.{enter});
        try eq(k.copied, t.clipboard.items);
        try expect(!web.probe.hidden);
        try expect(web.probe.opened_len == 0);
        try eq(k.q, s.query.text());
        try std.testing.expectEqual(results.Kind.calc, s.res.rows[0].kind);
        try expect(t.hasText(k.shown));
        try expect(t.hasText("Copied"));
        try expect(t.shortcut(.{ .key = ui.Shortcut.enter, .cmd = true }));
        try expect(!web.probe.hidden);
        try eq(k.copied, t.clipboard.items);
    }
    _ = t.shortcut(.{ .key = ui.Shortcut.escape });
    try eq("", s.query.text());
    try expect(!web.probe.hidden);
    _ = t.shortcut(.{ .key = ui.Shortcut.escape });
    try expect(web.probe.hidden);
}

test "an operator goes on from the last answer, written out on the card" {
    const gpa = std.testing.allocator;
    var ix = try index(gpa, &.{ "Safari", "Notes" });
    defer ix.deinit();
    var web: tests.Web = .{};
    var s: view.Nanolight = .{ .index = &ix };
    defer s.query.deinit();
    var t: ui.Tester = undefined;
    try open(&t, &s, &web, true);
    defer t.deinit();

    retype(&t, "2^10 * 3");
    press(&t, &.{enter});
    retype(&t, "* 2");
    try std.testing.expectEqual(results.Kind.calc, s.res.rows[0].kind);
    try expect(t.hasText("3,072 × 2"));
    try expect(t.hasText("6,144"));
    try expect(t.hasText("Copy Answer"));
    press(&t, &.{enter});
    try eq("6144", t.clipboard.items);
    try expect(t.hasText("3,072 × 2") and t.hasText("6,144"));
    retype(&t, "- 10%");
    try expect(t.hasText("6,144 − 10%") and t.hasText("5529.6"));
    retype(&t, "/ 4");
    try expect(t.hasText("6,144 ÷ 4") and t.hasText("1,536"));
    retype(&t, "^ 2");
    try expect(t.hasText("37,748,736"));
    retype(&t, "+ 5 * 2");
    try expect(t.hasText("6,144 + 5 * 2") and t.hasText("6,154"));
    retype(&t, "-2*2");
    try expect(t.hasText("-4"));
    try expect(!t.hasText("6,144 − 2*2"));
    retype(&t, "-5");
    try expect(t.hasText("6,144 − 5") and t.hasText("6,139"));
    retype(&t, "- 5");
    try expect(t.hasText("6,139"));
    retype(&t, "2 + 2");
    try expect(t.hasText("2 + 2") and t.hasText("4"));
    try std.testing.expectEqual(@as(usize, 0), web.asked_len);
}

test "ans names the last answer, and a conversion goes on to another unit" {
    const gpa = std.testing.allocator;
    var ix = try index(gpa, &.{ "Safari", "Notes" });
    defer ix.deinit();
    var web: tests.Web = .{};
    var s: view.Nanolight = .{ .index = &ix };
    defer s.query.deinit();
    var t: ui.Tester = undefined;
    try open(&t, &s, &web, true);
    defer t.deinit();

    retype(&t, "4^2");
    press(&t, &.{enter});
    retype(&t, "ans * 1.5");
    try expect(t.hasText("16 * 1.5") and t.hasText("24"));
    retype(&t, "sqrt(ans)");
    try expect(t.hasText("sqrt(16)") and t.hasText("4"));
    retype(&t, "ans km to mi");
    try expect(t.hasText("16 km") and t.hasText("9.942 mi"));
    try expect(t.hasText("Kilometers"));
    retype(&t, "to ft");
    for (s.res.slice()) |row| try expect(row.kind != .calc);
    web.asked_len = 0;

    retype(&t, "5 km to miles");
    press(&t, &.{enter});
    retype(&t, "to ft");
    try std.testing.expectEqual(results.Kind.calc, s.res.rows[0].kind);
    try expect(t.hasText("3.107 mi") and t.hasText("16,404 ft"));
    try expect(t.hasText("Miles") and t.hasText("Feet"));
    press(&t, &.{enter});
    try eq("16404", t.clipboard.items);
    retype(&t, "in m");
    try expect(t.hasText("5,000 m"));
    retype(&t, "* 2");
    try expect(t.hasText("16,404 × 2"));
    try std.testing.expectEqual(@as(usize, 0), web.asked_len);
}

test "Tab, or → at the end, puts the answer in the field to type on" {
    const gpa = std.testing.allocator;
    var ix = try index(gpa, &.{ "Safari", "Notes" });
    defer ix.deinit();
    var web: tests.Web = .{};
    var s: view.Nanolight = .{ .index = &ix };
    defer s.query.deinit();
    var t: ui.Tester = undefined;
    try open(&t, &s, &web, true);
    defer t.deinit();

    retype(&t, "2^10 * 3");
    try expect(t.hasText("Use Answer"));
    try expect(t.shortcut(.{ .key = ui.Shortcut.tab }));
    t.settle(1);
    try eq("3072", s.query.text());
    try eq("", t.clipboard.items);
    try std.testing.expectEqual(@as(usize, 0), web.asked_len);
    press(&t, &.{.{ .insert = " * 2" }});
    try eq("3072 * 2", s.query.text());
    try expect(t.hasText("6,144"));
    press(&t, &.{.{ .command = .move_right }});
    try eq("6144", s.query.text());
    retype(&t, "+ 1");
    try expect(t.hasText("6,144 + 1") and t.hasText("6,145"));
    retype(&t, "5 km to miles");
    try expect(t.shortcut(.{ .key = ui.Shortcut.tab }));
    t.settle(1);
    try eq("3.107", s.query.text());
    retype(&t, "2^10 * 3");
    press(&t, &.{.{ .command = .move_left }});
    press(&t, &.{.{ .command = .move_right }});
    try eq("2^10 * 3", s.query.text());
    retype(&t, "saf");
    try expect(!t.hasText("Use Answer"));
    try expect(t.shortcut(.{ .key = ui.Shortcut.tab }));
    t.settle(1);
    try expect(std.ascii.eqlIgnoreCase("safari", s.query.text()));
}

test "with no last answer, and for ordinary words, nothing changes" {
    const gpa = std.testing.allocator;
    var ix = try index(gpa, &.{ "Safari", "Meter", "Answers", "Mail", "Fans" });
    defer ix.deinit();
    const carry = @import("carry.zig");
    const queries = [_][]const u8{
        "+ 5",    "* 2",    "ans",    "to miles", "to ft",   "-5",   "- 10%",  "ans * 2",
        "safari", "5 m",    "100",    "e",        "meter",   "mail", "answers", "fans * 2",
        "in",     "ft",     "10%",    "what is love", "+1 555 123 4567", "+ safari", "/ 0",
    };
    var before: [queries.len]results.Results = undefined;
    for (queries, 0..) |q, i| {
        before[i] = .{};
        before[i].build(q, ix.names.items, ix.launches.items, &.{}, &.{});
    }
    for (queries[0..8], 0..) |q, i| {
        for (before[i].slice()) |row| try expect(row.kind != .calc);
        var web: tests.Web = .{};
        var s: view.Nanolight = .{ .index = &ix };
        defer s.query.deinit();
        s.host = web.host();
        s.query.set(q);
        s.rebuild();
        try eq(q, web.asked[0..web.asked_len]);
        try expect(!s.continues(q));
    }
    for ([_]carry.Last{ .{ .value = 3072 }, .{ .value = 3.1, .unit = units_mi } }) |l| {
        for (queries[8..], 8..) |q, i| {
            var r: results.Results = .{ .base = l };
            r.build(q, ix.names.items, ix.launches.items, &.{}, &.{});
            try std.testing.expectEqual(before[i].n, r.n);
            for (r.slice(), before[i].slice()) |a, b| {
                try std.testing.expectEqual(b.kind, a.kind);
                try std.testing.expectEqual(b.app, a.app);
            }
        }
    }
}

const units_mi: *const @import("units.zig").Unit = blk: {
    for (&@import("units.zig").all) |*u| if (std.mem.eql(u8, u.sym, "mi")) break :blk u;
    unreachable;
};

test "the last answer outlives hiding the panel, and only a taken one counts" {
    const gpa = std.testing.allocator;
    var ix = try index(gpa, &.{ "Safari", "Notes" });
    defer ix.deinit();
    var web: tests.Web = .{};
    var s: view.Nanolight = .{ .index = &ix };
    defer s.query.deinit();
    var t: ui.Tester = undefined;
    try open(&t, &s, &web, true);
    defer t.deinit();

    retype(&t, "6 * 7");
    retype(&t, "* 2");
    for (s.res.slice()) |row| try expect(row.kind != .calc);
    web.asked_len = 0;
    retype(&t, "6 * 7");
    press(&t, &.{enter});
    _ = t.shortcut(.{ .key = ui.Shortcut.escape });
    _ = t.shortcut(.{ .key = ui.Shortcut.escape });
    try expect(web.probe.hidden);
    reshow(&t, &s, &web);
    try eq("", s.query.text());
    retype(&t, "* 2");
    try expect(t.hasText("42 × 2") and t.hasText("84"));
    retype(&t, "* 3");
    try expect(t.hasText("42 × 3") and t.hasText("126"));
    press(&t, &.{enter});
    reshow(&t, &s, &web);
    retype(&t, "+ 4");
    try expect(t.hasText("126 + 4") and t.hasText("130"));
    try std.testing.expectEqual(@as(usize, 0), web.asked_len);
}
