const std = @import("std");
const builtin = @import("builtin");
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const apps = @import("apps.zig");
const aliases = @import("abbreviations.zig");
const folders = @import("folders.zig");
const navigation = @import("navigation.zig");
const search = @import("search.zig");
const view = @import("view.zig");
const tests = @import("tests.zig");
const t = std.testing;

const Fixture = struct {
    ix: apps.Index,
    mem: nanoui.kv.Memory,
    book: aliases.Book,
    prefs: tests.Prefs,
    s: view.Nanolight,
    tester: ui.Tester,

    fn init(f: *Fixture) !void {
        f.ix = .init(t.allocator);
        try f.ix.add("App Store", "/System/Applications/App Store.app");
        try f.ix.addEntry("Applications", "/Applications", "/", .folder);
        try f.ix.addEntry("Applications", "/Other/Applications", "/Other", .folder);
        try f.ix.add("Helium", "/Applications/Helium.app");
        try f.ix.addEntry("Helium", "/Elsewhere/Helium.txt", "/Elsewhere", .file);
        try f.ix.addEntry("Tools", "/Applications/Tools", "/Applications", .folder);
        try f.ix.addEntry("Nested", "/Applications/Tools/Nested", "/Applications/Tools", .folder);
        try f.ix.addEntry("deep.txt", "/Applications/Tools/Nested/deep.txt", "/Applications/Tools/Nested", .file);
        try f.ix.addEntry("readme.txt", "/Applications/readme.txt", "/Applications", .file);
        f.ix.sort();
        for (0..f.ix.apps.items.len) |i| try f.ix.icons.put(t.allocator, @intCast(i), null);
        f.mem = .{ .gpa = t.allocator };
        f.book = .{ .gpa = t.allocator, .kv = f.mem.store() };
        f.prefs = .{ .book = &f.book };
        f.prefs.init();
        f.s = .{ .index = &f.ix, .book = &f.book, .kv = f.mem.store(), .suggest_on = false };
        f.s.host = f.prefs.host();
        f.s.reveal();
        try f.tester.init(t.allocator, .init(&f.s, view.Nanolight.view), .{ .width = view.width, .height = view.max_height, .dark = true });
        f.tester.settle(1);
    }

    fn deinit(f: *Fixture) void {
        f.tester.deinit();
        f.s.query.deinit();
        f.s.settings_ui.server.deinit();
        f.s.settings_ui.alias_query.deinit();
        f.book.deinit();
        f.mem.deinit();
        f.ix.deinit();
    }

    fn typeQuery(f: *Fixture, q: []const u8) void {
        tests.press(&f.tester, &.{ .{ .command = .select_all }, .{ .command = .delete_backward }, .{ .insert = q } });
    }

    fn select(f: *Fixture, path: []const u8) !void {
        const i = f.s.activeIndex().findPath(path) orelse return error.NoTarget;
        for (f.s.res.slice(), 0..) |r, row| if (r.kind == .app and r.app == i) {
            f.s.sel = row;
            return;
        };
        return error.TargetNotListed;
    }

    fn topPath(f: *Fixture) []const u8 {
        const r = f.s.res.rows[0];
        return if (r.kind == .app) f.s.activeIndex().apps.items[r.app].path else "";
    }
};

test "Tab learns the selected Applications folder for app, including native Tab commands" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    f.typeQuery("App");
    try f.select("/Applications");
    tests.press(&f.tester, &.{.{ .command = .insert_tab }});
    try t.expectEqualStrings("Applications", f.s.query.text());
    const learned = f.book.matches("", "app");
    try t.expectEqual(@as(usize, 1), learned.n);
    try t.expectEqualStrings("/Applications", learned.entries[0].target);
    try t.expectEqual(@as(u32, 1), learned.entries[0].uses);
    // A much more frequently launched app does not beat the explicit
    // choice learned for this particular query.
    f.ix.launches.items[f.ix.findApp("App Store").?] = 100;
    f.typeQuery("app");
    try t.expectEqualStrings("/Applications", f.topPath());
    f.typeQuery("app store");
    try t.expectEqualStrings("/System/Applications/App Store.app", f.topPath());
}

test "Applications slash hel completes its child, with scoped learning and the right open target" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    f.typeQuery("App");
    try f.select("/Applications");
    _ = f.tester.shortcut(.{ .key = ui.Shortcut.tab });
    f.tester.settle(1);
    tests.press(&f.tester, &.{.{ .insert = "/" }});
    try t.expect(f.s.nav.active);
    try t.expectEqualStrings("/Applications", f.s.nav.path());
    tests.press(&f.tester, &.{.{ .insert = "hel" }});
    try t.expectEqualStrings("/Applications/Helium.app", f.topPath());
    try t.expect(f.tester.hasText("ium"));
    tests.press(&f.tester, &.{.{ .command = .insert_tab }});
    try t.expectEqualStrings("Applications/Helium", f.s.query.text());
    try t.expectEqual(@as(usize, 1), f.book.matches("/Applications", "hel").n);
    try t.expectEqual(@as(usize, 0), f.book.matches("", "hel").n);
    tests.press(&f.tester, &.{.{ .command = .insert_newline }});
    try t.expectEqualStrings("/Applications/Helium.app", f.prefs.probe.opened[0..f.prefs.probe.opened_len]);
    try t.expect(f.s.height() <= view.max_height);
}

test "pasted paths browse their own children while arithmetic and web addresses keep working" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    f.typeQuery("applications/hel");
    try t.expectEqualStrings("/Applications/Helium.app", f.topPath());
    tests.press(&f.tester, &.{.{ .command = .insert_tab }});
    try t.expectEqualStrings("applications/Helium", f.s.query.text());
    f.typeQuery("8/2");
    try t.expect(!f.s.nav.active);
    try t.expectEqualStrings("4", f.s.res.answer);
    f.typeQuery("https://example.com/a");
    try t.expect(!f.s.nav.active);
}

test "explicit nested paths and parent navigation do not scan packages or invent children" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    f.typeQuery("Applications/Tools/Nested/de");
    try t.expectEqualStrings("/Applications/Tools/Nested", f.s.nav.path());
    try t.expectEqualStrings("/Applications/Tools/Nested/deep.txt", f.topPath());
    _ = f.tester.shortcut(.{ .key = ui.Shortcut.up, .cmd = true });
    f.tester.settle(1);
    try t.expectEqualStrings("/Applications/Tools", f.s.nav.path());
    try t.expectEqualStrings("Applications/Tools/Nested", f.s.query.text());
    // Cocoa can also deliver the parent key as a text-editing command.
    // It must not move the caret to the start of the new parent query.
    f.s.parentFolder();
    tests.press(&f.tester, &.{.{ .command = .move_line_start }});
    tests.press(&f.tester, &.{.{ .insert = "X" }});
    try t.expectEqualStrings("Applications/ToolsX", f.s.query.text());
    f.typeQuery("Applications/Helium/");
    try t.expectEqual(@as(usize, 0), f.s.res.n);
    try t.expect(f.tester.containsText("link or package"));
    f.typeQuery("Applications/Tools/../");
    try t.expectEqual(@as(usize, 0), f.s.res.n);
    try t.expect(f.tester.containsText("parent-folder"));
    f.typeQuery("Applications/no-such-folder/");
    try t.expectEqual(@as(usize, 0), f.s.res.n);
    f.typeQuery("Applications/hel");
    try t.expectEqualStrings("/Applications/Helium.app", f.topPath());
    try t.expectEqualStrings("", f.s.nav.note);
}

test "manual abbreviations match arbitrary names, remain pinned, and survive a reload" {
    var mem: nanoui.kv.Memory = .{ .gpa = t.allocator };
    defer mem.deinit();
    var book: aliases.Book = .{ .gpa = t.allocator, .kv = mem.store() };
    defer book.deinit();
    const helium: apps.App = .{ .name = "Helium", .path = "/Applications/Helium.app", .folder = "Applications" };
    const notes: apps.App = .{ .name = "Notes", .path = "/Applications/Notes.app", .folder = "Applications" };
    book.learn("", "web", notes);
    try book.assign("WEB", helium);
    book.learn("", "web", notes);
    var ix: apps.Index = .init(t.allocator);
    defer ix.deinit();
    try ix.add(helium.name, helium.path);
    try ix.add(notes.name, notes.path);
    const ranking: navigation.Ranking = .{ .index = &ix, .choices = book.matches("", "web") };
    var ranked: [1]search.Ranked = undefined;
    try t.expectEqual(@as(usize, 1), search.rankWith("web", ix.names.items, &.{}, &ranked, ranking.options()));
    try t.expectEqualStrings(helium.path, ix.apps.items[ranked[0].index].path);
    var read: aliases.Book = .{ .gpa = t.allocator, .kv = mem.store() };
    defer read.deinit();
    read.load();
    try t.expect(read.matches("", "web").preference(helium.path).manual);
    try read.forgetLearned();
    try t.expectEqual(@as(usize, 1), read.entries.items.len);
    try t.expect(read.entries.items[0].manual);
}

test "failed persistence leaves manual assignments and removals unchanged" {
    var mem: nanoui.kv.Memory = .{ .gpa = t.allocator };
    defer mem.deinit();
    var book: aliases.Book = .{ .gpa = t.allocator, .kv = mem.store() };
    defer book.deinit();
    const first: apps.App = .{ .name = "Helium", .path = "/Applications/Helium.app", .folder = "Applications" };
    const other: apps.App = .{ .name = "Notes", .path = "/Applications/Notes.app", .folder = "Applications" };
    try book.assign("web", first);
    var failing = std.testing.FailingAllocator.init(t.allocator, .{ .fail_index = 0 });
    // Only the store fails. The prospective in-memory table can allocate.
    mem.gpa = failing.allocator();
    defer mem.gpa = t.allocator;
    try t.expectError(error.OutOfMemory, book.assign("web", other));
    try t.expect(book.matches("", "web").preference(first.path).manual);
    try t.expect(!book.matches("", "web").preference(other.path).manual);
    try t.expectError(error.OutOfMemory, book.forget(0));
    try t.expectEqual(@as(usize, 1), book.entries.items.len);
}

test "manual abbreviation controls choose an item, save it, and clear learned choices independently" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    f.s.openSettings();
    f.tester.settle(1);
    try f.tester.clickText("Add Abbreviation…");
    f.tester.settle(1);
    try t.expect(f.s.picking_alias);
    tests.press(&f.tester, &.{.{ .insert = "helium" }});
    tests.press(&f.tester, &.{.{ .command = .insert_newline }});
    try t.expect(f.s.settings_ui.alias_editing);
    f.s.settings_ui.alias_query.set("web");
    f.tester.settle(1);
    try f.tester.clickText("Save Abbreviation");
    f.tester.settle(1);
    try t.expect(f.book.matches("", "web").preference("/Applications/Helium.app").manual);
    try f.tester.clickText("Forget Learned Abbreviations");
    f.tester.settle(1);
    try t.expect(f.book.matches("", "web").preference("/Applications/Helium.app").manual);
    _ = f.tester.shortcut(.{ .key = ui.Shortcut.escape });
    f.tester.settle(1);
    f.typeQuery("web");
    try t.expectEqualStrings("/Applications/Helium.app", f.topPath());
    f.typeQuery("Applications/web");
    try t.expectEqualStrings("/Applications/Helium.app", f.topPath());
}

test "browser lists one real directory per request, reaches deeper files and rejects stale answers" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(t.io, "One/Two/Three");
    try tmp.dir.createDirPath(t.io, "Opaque.app/Contents");
    try tmp.dir.writeFile(t.io, .{ .sub_path = "One/Two/Three/deep.txt", .data = "test" });
    try tmp.dir.writeFile(t.io, .{ .sub_path = ".hidden", .data = "test" });
    if (builtin.os.tag != .windows) try tmp.dir.symLink(t.io, ".", "loop", .{ .is_directory = true });
    var root_buf: [4096]u8 = undefined;
    const root_len = try tmp.dir.realPath(t.io, &root_buf);
    const root = root_buf[0..root_len];
    var ix: apps.Index = .init(t.allocator);
    defer ix.deinit();
    try ix.addEntry("Root", root, "", .folder);
    const Browser = struct {
        index: apps.Index = .init(t.allocator),
        path_buf: [4096]u8 = undefined,
        len: usize = 0,
        requests: usize = 0,
        asked: usize = 0,
        cancelled: bool = false,
        fn browse(ctx: *anyopaque, path: ?[]const u8) void {
            const b: *@This() = @ptrCast(@alignCast(ctx));
            if (path) |p| {
                @memcpy(b.path_buf[0..p.len], p);
                b.len = p.len;
                b.requests += 1;
            } else b.cancelled = true;
        }
        fn ask(ctx: *anyopaque, _: []const u8) void {
            @as(*@This(), @ptrCast(@alignCast(ctx))).asked += 1;
        }
        fn open(_: *anyopaque, _: []const u8) void {}
        fn hide(_: *anyopaque) void {}
        fn answer(b: *@This(), s: *view.Nanolight) void {
            b.index.deinit();
            b.index = .init(t.allocator);
            var roots: folders.Folders = .{};
            _ = roots.put(b.path_buf[0..b.len]);
            var scan: folders.Scan = .{ .depth = 1 };
            scan.run(&b.index, t.io, &roots);
            b.index.sort();
            s.browsed(b.path_buf[0..b.len], &b.index, "");
            s.rebuild();
        }
    };
    var browser: Browser = .{};
    defer browser.index.deinit();
    var book: aliases.Book = .{ .gpa = t.allocator };
    defer book.deinit();
    var s: view.Nanolight = .{ .index = &ix, .book = &book };
    defer s.query.deinit();
    s.host = .{ .ctx = &browser, .open = Browser.open, .hide = Browser.hide, .browse = Browser.browse, .suggest = Browser.ask };
    s.query.set("Root/One/Two/Three/de");
    s.rebuild();
    try t.expect(s.nav.loading);
    try t.expectEqual(@as(usize, 0), s.res.n);
    browser.answer(&s);
    try t.expect(browser.index.find("One") != null);
    try t.expect(browser.index.find("Two") == null);
    try t.expect(browser.index.find(".hidden") == null);
    try t.expect(browser.index.find("loop") == null);
    try t.expect(browser.index.find("Contents") == null);
    for (0..3) |_| browser.answer(&s);
    try t.expectEqual(@as(usize, 4), browser.requests);
    try t.expect(!s.nav.loading);
    try t.expectEqual(@as(usize, 1), s.res.n);
    var expected: [4096]u8 = undefined;
    try t.expectEqualStrings(try std.fmt.bufPrint(&expected, "{s}/One/Two/Three/deep.txt", .{root}), s.activeIndex().apps.items[s.res.rows[0].app].path);
    try t.expectEqual(@as(usize, 0), book.entries.items.len);
    try t.expectEqual(@as(usize, 0), browser.asked);
    const deep = s.activeIndex().apps.items[s.res.rows[0].app];
    try book.assign("deep", deep);
    book.addTargets(&ix, t.io);
    try t.expect(ix.findPath(deep.path) != null);
    // A late reply from the previous scope cannot replace a new request.
    var previous: [4096]u8 = undefined;
    const previous_len = s.nav.path().len;
    @memcpy(previous[0..previous_len], s.nav.path());
    s.query.set("Root/One/");
    s.rebuild();
    s.browsed(previous[0..previous_len], &browser.index, "");
    try t.expect(s.nav.loading and s.nav.index == null);
    // Leaving browsing also makes a late answer harmless.
    s.query.clear();
    s.rebuild();
    try t.expect(browser.cancelled and !s.nav.active);
    s.browsed(previous[0..previous_len], &browser.index, "");
    try t.expect(!s.nav.active);
}

test "learned choices are scoped, bounded and do not evict pinned assignments" {
    var book: aliases.Book = .{ .gpa = t.allocator };
    defer book.deinit();
    const pinned: apps.App = .{ .name = "Pinned", .path = "/Pinned", .folder = "/", .kind = .folder };
    try book.assign("app", pinned);
    for (0..20) |i| {
        var path: [100]u8 = undefined;
        const target = try std.fmt.bufPrint(&path, "/Elsewhere/{d}", .{i});
        book.learn("", "app", .{ .name = "Other", .path = target, .folder = "Elsewhere", .kind = .folder });
    }
    try t.expectEqual(@as(usize, 8), book.matches("", "app").n);
    try t.expect(book.matches("", "app").preference(pinned.path).manual);
    book.learn("/Work", "app", pinned);
    try t.expectEqual(@as(usize, 1), book.matches("/Work", "app").n);
    try t.expectEqual(@as(usize, 0), book.matches("/Home", "app").n);
    for (0..aliases.max_entries + 10) |i| {
        var query: [100]u8 = undefined;
        book.learn("", try std.fmt.bufPrint(&query, "query{d}", .{i}), pinned);
    }
    try t.expectEqual(@as(usize, aliases.max_entries), book.entries.items.len);
    try t.expect(book.matches("", "app").preference(pinned.path).manual);
    try t.expectError(error.InvalidAbbreviation, book.assign("one/two", pinned));
}

test "URLs and incremental arithmetic are not mistaken for similarly named folders" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    try f.ix.addEntry("HTTPS", "/HTTPS", "/", .folder);
    try f.ix.addEntry("8", "/8", "/", .folder);
    f.typeQuery("https://example.com/a");
    try t.expect(!f.s.nav.active);
    f.typeQuery("8");
    tests.press(&f.tester, &.{.{ .insert = "/" }});
    try t.expect(!f.s.nav.active);
    tests.press(&f.tester, &.{.{ .insert = "2" }});
    try t.expectEqualStrings("4", f.s.res.answer);
    const helium = f.ix.apps.items[f.ix.findApp("Helium").?];
    try f.book.assign("123", helium);
    f.typeQuery("123");
    try t.expectEqualStrings(helium.path, f.topPath());
}

test "an explicit alias can select a second app copy without splitting its shared count" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(t.io, "A/Helium.app");
    try tmp.dir.createDirPath(t.io, "B/Helium.app");
    var buf: [4096]u8 = undefined;
    const len = try tmp.dir.realPath(t.io, &buf);
    var a_buf: [4096]u8 = undefined;
    var b_buf: [4096]u8 = undefined;
    const first = try std.fmt.bufPrint(&a_buf, "{s}/A/Helium.app", .{buf[0..len]});
    const second = try std.fmt.bufPrint(&b_buf, "{s}/B/Helium.app", .{buf[0..len]});
    var mem: nanoui.kv.Memory = .{ .gpa = t.allocator };
    defer mem.deinit();
    var book: aliases.Book = .{ .gpa = t.allocator };
    defer book.deinit();
    try book.assign("helium-work", .{ .name = "Helium", .path = second, .folder = "B", .kind = .app });
    var ix: apps.Index = .init(t.allocator);
    defer ix.deinit();
    try ix.add("Helium", first);
    book.addTargets(&ix, t.io);
    try t.expectEqual(@as(usize, 2), ix.apps.items.len);
    ix.opened(ix.findPath(second).?, mem.store());
    try t.expectEqual(@as(u16, 1), ix.launches.items[ix.findPath(first).?]);
    try t.expectEqual(@as(u16, 1), ix.launches.items[ix.findPath(second).?]);
    const shared = (try mem.store().get(t.allocator, @import("prefs.zig").launches)).?;
    defer t.allocator.free(shared);
    try t.expectEqualStrings("Helium\t1\n", shared);
    ix.launches.items[0] = 0;
    ix.launches.items[1] = 0;
    ix.load(mem.store());
    try t.expectEqual(@as(u16, 1), ix.launches.items[0]);
    try t.expectEqual(@as(u16, 1), ix.launches.items[1]);
}
