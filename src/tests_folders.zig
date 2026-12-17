const std = @import("std");
const builtin = @import("builtin");
const nanoui = @import("nanoui");
const apps = @import("apps.zig");
const folders = @import("folders.zig");
const system_settings = @import("system_settings.zig");
const view = @import("view.zig");
const tests = @import("tests.zig");
const t = std.testing;

fn write(dir: std.Io.Dir, path: []const u8) !void {
    try dir.writeFile(t.io, .{ .sub_path = path, .data = "fixture" });
}

test "selected roots include children and grandchildren, never links or package contents" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(t.io, "One/Two/Three");
    try tmp.dir.createDirPath(t.io, "Helper.app/Contents");
    try tmp.dir.createDirPath(t.io, "Report.pages/Contents");
    try write(tmp.dir, "direct.txt");
    try write(tmp.dir, "One/grandchild.txt");
    try write(tmp.dir, "One/Two/too-deep.txt");
    try write(tmp.dir, "Helper.app/Contents/private.txt");
    try write(tmp.dir, "Report.pages/Contents/document.xml");
    try write(tmp.dir, ".hidden");
    // Windows may require developer mode to create these links.
    if (builtin.os.tag != .windows) {
        try tmp.dir.symLink(t.io, ".", "loop", .{ .is_directory = true });
        try tmp.dir.symLink(t.io, "Helper.app", "Linked.app", .{ .is_directory = true });
        try tmp.dir.symLink(t.io, "direct.txt", "linked.txt", .{});
    }
    var buf: [folders.max_path]u8 = undefined;
    const n = try tmp.dir.realPath(t.io, &buf);
    var paths: folders.Folders = .{};
    try t.expectEqual(folders.Added.added, paths.add(t.io, buf[0..n]));
    var ix: apps.Index = .init(t.allocator);
    defer ix.deinit();
    var scan: folders.Scan = .{};
    scan.run(&ix, t.io, &paths);
    try t.expect(ix.findPath(paths.items[0].path()) != null);
    try t.expect(ix.find("direct.txt") != null);
    try t.expect(ix.find("grandchild.txt") != null);
    try t.expect(ix.find("Two") != null);
    try t.expect(ix.find("Three") == null);
    try t.expect(ix.find("too-deep.txt") == null);
    try t.expect(ix.find("private.txt") == null);
    try t.expect(ix.find("Contents") == null);
    try t.expect(ix.find("document.xml") == null);
    try t.expect(ix.find(".hidden") == null);
    try t.expect(ix.find("loop") == null and ix.find("Linked") == null and ix.find("linked.txt") == null);
    try t.expectEqual(apps.Kind.app, ix.apps.items[ix.find("Helper").?].kind);
    try t.expect(!scan.limited);
    if (builtin.os.tag != .windows) {
        var linked: [folders.max_path]u8 = undefined;
        try t.expectEqual(folders.Added.unavailable, paths.add(t.io, try std.fmt.bufPrint(&linked, "{s}/loop", .{paths.items[0].path()})));
    }
}

test "overlapping roots deduplicate paths while same-named files remain distinct" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(t.io, "First");
    try tmp.dir.createDirPath(t.io, "Second");
    try write(tmp.dir, "First/Report.txt");
    try write(tmp.dir, "Second/Report.txt");
    var buf: [folders.max_path]u8 = undefined;
    const n = try tmp.dir.realPath(t.io, &buf);
    var paths: folders.Folders = .{};
    _ = paths.put(buf[0..n]);
    var sub: [folders.max_path]u8 = undefined;
    _ = paths.put(try std.fmt.bufPrint(&sub, "{s}/First", .{buf[0..n]}));
    var ix: apps.Index = .init(t.allocator);
    defer ix.deinit();
    var scan: folders.Scan = .{};
    scan.run(&ix, t.io, &paths);
    ix.sort();
    var reports: usize = 0;
    for (ix.apps.items) |a| if (std.mem.eql(u8, a.name, "Report.txt")) {
        reports += 1;
    };
    try t.expectEqual(@as(usize, 2), reports);
    try t.expectEqual(@as(usize, 5), ix.apps.items.len);
    try t.expectEqual(@as(usize, 5), ix.paths.count());
}

test "missing roots, scan budgets and cancellation bound discovery" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    for ([_][]const u8{ "one", "two", "three" }) |p| try write(tmp.dir, p);
    var buf: [folders.max_path]u8 = undefined;
    const n = try tmp.dir.realPath(t.io, &buf);
    var paths: folders.Folders = .{};
    var missing: [folders.max_path]u8 = undefined;
    _ = paths.put(try std.fmt.bufPrint(&missing, "{s}/missing", .{buf[0..n]}));
    _ = paths.put(buf[0..n]);
    var ix: apps.Index = .init(t.allocator);
    defer ix.deinit();
    var scan: folders.Scan = .{ .remaining = 2 };
    scan.run(&ix, t.io, &paths);
    try t.expectEqual(@as(usize, 1), scan.unavailable);
    try t.expect(scan.limited);
    try t.expectEqual(@as(usize, 3), ix.apps.items.len);
    var flag: std.atomic.Value(bool) = .init(true);
    var stopped: folders.Scan = .{ .cancel = &flag };
    var empty: apps.Index = .init(t.allocator);
    defer empty.deinit();
    stopped.run(&empty, t.io, &paths);
    try t.expectEqual(@as(usize, 0), empty.apps.items.len);
}

test "folder preferences round-trip arbitrary names, removals and an explicitly empty list" {
    var mem: nanoui.kv.Memory = .{ .gpa = t.allocator };
    defer mem.deinit();
    var paths: folders.Folders = .{};
    const weird = if (builtin.os.tag == .windows) "C:\\Projects\\One\tTwo\nThree" else "/Projects/One\tTwo\nThree";
    try t.expectEqual(folders.Added.added, paths.put(weird));
    try t.expectEqual(folders.Added.duplicate, paths.put(weird));
    try t.expectEqual(folders.Added.invalid, paths.put("relative/path"));
    try paths.save(mem.store(), t.allocator);
    var read: folders.Folders = .{};
    read.load(mem.store(), t.allocator, null);
    try t.expectEqualStrings(weird, read.items[0].path());
    read.remove(0);
    try read.save(mem.store(), t.allocator);
    read.load(mem.store(), t.allocator, null);
    try t.expectEqual(@as(usize, 0), read.n);
    mem.store().remove(folders.store_key);
    read.load(mem.store(), t.allocator, null);
    if (builtin.os.tag == .macos) {
        try t.expectEqualStrings("/Applications", read.items[0].path());
        try t.expect(read.n >= 3);
    }
}

test "file counts use paths and never overwrite or enter shared app counts" {
    var mem: nanoui.kv.Memory = .{ .gpa = t.allocator };
    defer mem.deinit();
    var ix: apps.Index = .init(t.allocator);
    defer ix.deinit();
    try ix.addEntry("Safari", "/Private/Safari", "/Private", .file);
    try ix.addEntry("Safari", "/Other/Safari", "/Other", .file);
    try ix.add("Safari", "/Applications/Safari.app");
    ix.opened(ix.findPath("/Private/Safari").?, mem.store());
    ix.opened(ix.findPath("/Other/Safari").?, mem.store());
    ix.opened(ix.findPath("/Other/Safari").?, mem.store());
    ix.opened(ix.findApp("Safari").?, mem.store());
    const shared = (try mem.store().get(t.allocator, @import("prefs.zig").launches)).?;
    defer t.allocator.free(shared);
    try t.expectEqualStrings("Safari\t1\n", shared);
    var loaded: apps.Index = .init(t.allocator);
    defer loaded.deinit();
    try loaded.add("Safari", "/Applications/Safari.app");
    try loaded.addEntry("Safari", "/Other/Safari", "/Other", .file);
    try loaded.addEntry("Safari", "/Private/Safari", "/Private", .file);
    loaded.sort();
    loaded.load(mem.store());
    try t.expectEqual(@as(u16, 1), loaded.launches.items[loaded.findApp("Safari").?]);
    try t.expectEqual(@as(u16, 1), loaded.launches.items[loaded.findPath("/Private/Safari").?]);
    try t.expectEqual(@as(u16, 2), loaded.launches.items[loaded.findPath("/Other/Safari").?]);
}

test "files, folders and settings are searchable, show their actions, and open their actual targets" {
    const ui = nanoui.ui;
    var ix: apps.Index = .init(t.allocator);
    defer ix.deinit();
    try ix.addEntry("Design", "/Projects/Design", "/Projects", .folder);
    try ix.addEntry("Budget.txt", "/Projects/Budget.txt", "/Projects", .file);
    try ix.addEntry("Keyboard", system_settings.prefix ++ "com.apple.Keyboard-Settings.extension", "System Settings", .setting);
    ix.sort();
    // Bypass native icon extraction: these are invented paths.
    for (0..ix.apps.items.len) |i| try ix.icons.put(t.allocator, @intCast(i), null);
    var prefs: tests.Prefs = .{};
    prefs.init();
    var s: view.Nanolight = .{ .index = &ix, .suggest_on = false };
    defer s.query.deinit();
    s.host = prefs.host();
    s.reveal();
    var tester: ui.Tester = undefined;
    try tester.init(t.allocator, .init(&s, view.Nanolight.view), .{ .width = view.width, .height = view.max_height, .dark = true });
    defer tester.deinit();
    for ([_][]const u8{ "Design", "Budget.txt", "Keyboard" }) |name| {
        s.query.set(name);
        s.rebuild();
        tester.settle(1);
        const i = ix.find(name).?;
        try t.expect(tester.hasText(ix.apps.items[i].kind.action()));
        try t.expect(tester.hasText("Matches"));
        try t.expect(!s.pickable(s.res.rows[0]));
        tests.press(&tester, &.{.{ .command = .insert_newline }});
        try t.expectEqualStrings(ix.apps.items[i].path, prefs.probe.opened[0..prefs.probe.opened_len]);
        try t.expect(s.height() <= view.max_height);
    }
}

test "macOS settings discovery reads installed panes and excludes unrelated extensions" {
    if (builtin.os.tag != .macos) return error.SkipZigTest;
    var ix: apps.Index = .init(t.allocator);
    defer ix.deinit();
    system_settings.scan(&ix, t.io, null);
    try t.expect(ix.findPath(system_settings.prefix ++ "com.apple.Keyboard-Settings.extension") != null);
    try t.expect(ix.findPath(system_settings.prefix ++ "com.apple.Network-Settings.extension") != null);
    const before = ix.apps.items.len;
    system_settings.addBundle(&ix, "/System/Library/ExtensionKit/Extensions/AppearanceIntentsExtension.appex", true);
    try t.expectEqual(before, ix.apps.items.len);
    for (ix.apps.items) |a| try t.expectEqual(apps.Kind.setting, a.kind);
    // Resolve a real pane link through LaunchServices without opening it.
    const objc = nanoui.objc;
    const pool = objc.Pool.push();
    defer pool.pop();
    const url = objc.msg(objc.Object, objc.class("NSURL"), "URLWithString:", .{objc.nsString(system_settings.prefix ++ "com.apple.Keyboard-Settings.extension")});
    const workspace = objc.msg(objc.Object, objc.class("NSWorkspace"), "sharedWorkspace", .{});
    try t.expect(objc.msg(?objc.Object, workspace, "URLForApplicationToOpenURL:", .{url}) != null);
}

test "background index replacement keeps the selected file when result positions change" {
    var ix: apps.Index = .init(t.allocator);
    defer ix.deinit();
    try ix.addEntry("Report.txt", "/B/Report.txt", "/B", .file);
    try ix.addEntry("Report.txt", "/C/Report.txt", "/C", .file);
    ix.sort();
    var s: view.Nanolight = .{ .index = &ix };
    defer s.query.deinit();
    s.query.set("Report");
    s.rebuild();
    s.sel = 1;
    var fresh: apps.Index = .init(t.allocator);
    errdefer fresh.deinit();
    try fresh.addEntry("Report.txt", "/A/Report.txt", "/A", .file);
    try fresh.addEntry("Report.txt", "/B/Report.txt", "/B", .file);
    try fresh.addEntry("Report.txt", "/C/Report.txt", "/C", .file);
    fresh.sort();
    s.reindex(fresh);
    fresh = .init(t.allocator);
    try t.expectEqualStrings("/C/Report.txt", ix.apps.items[s.res.rows[s.sel].app].path);
    try t.expectEqual(@as(usize, 2), s.sel);
}

test "Settings adds and removes folder roots, and scrolls a full list within the window" {
    const ui = nanoui.ui;
    var ix: apps.Index = .init(t.allocator);
    defer ix.deinit();
    var prefs: tests.Prefs = .{ .folder_controls = true };
    prefs.init();
    var s: view.Nanolight = .{ .index = &ix };
    defer s.query.deinit();
    defer s.settings_ui.server.deinit();
    s.host = prefs.host();
    s.openSettings();
    var tester: ui.Tester = undefined;
    try tester.init(t.allocator, .init(&s, view.Nanolight.view), .{ .width = view.width, .height = view.max_height, .dark = true });
    defer tester.deinit();
    tester.settle(1);
    try t.expect(tester.hasText("Folders to Search"));
    s.settings_ui.recording = true;
    prefs.recording = true;
    try tester.clickText("Add Folders…");
    tester.settle(1);
    try t.expect(!s.settings_ui.recording and !prefs.recording);
    try t.expectEqual(@as(usize, 1), prefs.folder_picks);
    try t.expectEqual(@as(usize, 1), prefs.folders.n);
    try tester.clickText("Remove");
    tester.settle(1);
    try t.expectEqual(@as(usize, 0), prefs.folders.n);
    for (0..folders.max) |i| {
        var path: [100]u8 = undefined;
        _ = prefs.folders.put(try std.fmt.bufPrint(&path, if (builtin.os.tag == .windows) "C:\\Projects\\Folder{d}" else "/Projects/Folder{d}", .{i}));
    }
    tester.settle(1);
    // Every row remains keyboard reachable, including the controls after
    // the folder list. Choosing the last row scrolls it into the window.
    var moved: usize = 0;
    while (moved < folders.max + 20) : (moved += 1) {
        _ = tester.shortcut(.{ .key = ui.Shortcut.down });
        tester.settle(0.05);
        if (tester.findText("Quit Keyspark")) |rect| {
            if (rect.y >= 0 and rect.y + rect.h <= view.max_height) break;
        }
    }
    try t.expect(moved < folders.max + 20);
    try t.expect(s.height() <= view.max_height);
}

test "adding a custom Downloads folder saves under keyspark.folders, scans two levels deep, and matches downlo" {
    const ui = nanoui.ui;
    const prefs_mod = @import("prefs.zig");
    try t.expectEqualStrings("keyspark.folders", folders.store_key);

    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(t.io, "Downloads/Receipts/2026");
    try write(tmp.dir, "Downloads/installer.dmg");
    try write(tmp.dir, "Downloads/Receipts/order.pdf");
    try write(tmp.dir, "Downloads/Receipts/2026/archive.zip");

    var root_buf: [folders.max_path]u8 = undefined;
    const root_len = try tmp.dir.realPath(t.io, &root_buf);
    var dl_buf: [folders.max_path]u8 = undefined;
    const dl_path = try std.fmt.bufPrint(&dl_buf, "{s}/Downloads", .{root_buf[0..root_len]});

    // Migrating a legacy nanolight.folders empty list preserves it instead of falling back to defaults.
    var mem: nanoui.kv.Memory = .{ .gpa = t.allocator };
    defer mem.deinit();
    try mem.store().set("nanolight.folders", "[]");
    prefs_mod.migrateStore(mem.store(), t.allocator);
    try t.expect(!mem.store().has("nanolight.folders"));
    try t.expect(mem.store().has(prefs_mod.folders));
    var paths: folders.Folders = .{};
    paths.load(mem.store(), t.allocator, null);
    try t.expectEqual(@as(usize, 0), paths.n);

    // Add Downloads, persist under keyspark.folders, reload, and scan two levels deep.
    try t.expectEqual(folders.Added.added, paths.add(t.io, dl_path));
    try paths.save(mem.store(), t.allocator);
    try t.expect(!mem.store().has("nanolight.folders"));
    const saved = (try mem.store().get(t.allocator, prefs_mod.folders)).?;
    defer t.allocator.free(saved);
    try t.expect(std.mem.indexOf(u8, saved, "Downloads") != null);

    var reloaded: folders.Folders = .{};
    reloaded.load(mem.store(), t.allocator, null);
    try t.expectEqual(@as(usize, 1), reloaded.n);
    try t.expectEqualStrings(dl_path, reloaded.items[0].path());

    var ix: apps.Index = .init(t.allocator);
    defer ix.deinit();
    var scan: folders.Scan = .{};
    scan.run(&ix, t.io, &reloaded);
    ix.sort();

    try t.expect(ix.findPath(dl_path) != null);
    try t.expect(ix.find("installer.dmg") != null);
    try t.expect(ix.find("Receipts") != null);
    try t.expect(ix.find("order.pdf") != null);
    try t.expect(ix.find("2026") != null);
    try t.expect(ix.find("archive.zip") == null);

    for (0..ix.apps.items.len) |i| try ix.icons.put(t.allocator, @intCast(i), null);
    var ui_prefs: tests.Prefs = .{};
    ui_prefs.init();
    var s: view.Nanolight = .{ .index = &ix, .suggest_on = false };
    defer s.query.deinit();
    s.host = ui_prefs.host();
    s.reveal();
    var tester: ui.Tester = undefined;
    try tester.init(t.allocator, .init(&s, view.Nanolight.view), .{ .width = view.width, .height = view.max_height, .dark = true });
    defer tester.deinit();

    s.query.set("downlo");
    s.rebuild();
    tester.settle(1);
    try t.expect(tester.hasText("Downloads"));
    try t.expect(tester.hasText("Open Folder"));
    tests.press(&tester, &.{.{ .command = .insert_newline }});
    try t.expectEqualStrings(dl_path, ui_prefs.probe.opened[0..ui_prefs.probe.opened_len]);
}
