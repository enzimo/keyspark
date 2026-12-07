//! ScriptingBridge talks to the installed apps' published Apple-event
//! interfaces. There are no script files, interpreters, or generated bindings.
const std = @import("std");
const c = @import("common.zig");
const t = c.types;
const objc = @import("nanoui").objc;
threadlocal var failed: bool = false;
pub fn prepare() void {
    if (!c.mac) return;
    _ = objc.defineClass(.{ .name = "NanolightNativeScriptErrors", .methods = &.{.{ .name = "eventDidFail:withError:", .imp = &eventFailed, .types = "@@:^v@" }} });
}
fn eventFailed(_: objc.Object, _: objc.SEL, _: ?*anyopaque, _: objc.Object) callconv(.c) ?objc.Object {
    failed = true;
    return null;
}
fn app(bundle: []const u8) !objc.Object {
    failed = false;
    const application = objc.msg(?objc.Object, objc.class("SBApplication"), "applicationWithBundleIdentifier:", .{objc.nsString(bundle)}) orelse return error.ApplicationNotInstalled;
    objc.msg(void, application, "setTimeout:", .{@as(c_long, 15 * 60)});
    const delegate = objc.msg(objc.Object, objc.class("NanolightNativeScriptErrors"), "new", .{});
    _ = objc.msg(objc.Object, delegate, "autorelease", .{});
    objc.msg(void, application, "setDelegate:", .{delegate});
    return application;
}
fn check() !void {
    if (failed) return error.AutomationDenied;
}
fn string(a: std.mem.Allocator, o: objc.Object, sel: [:0]const u8) ![]const u8 {
    const value = objc.msg(?objc.Object, o, sel, .{});
    try check();
    return c.string(a, value);
}
fn get(o: objc.Object, sel: [:0]const u8) !objc.Object {
    const value = objc.msg(?objc.Object, o, sel, .{}) orelse return error.AutomationDenied;
    try check();
    return value;
}
pub fn run(a: std.mem.Allocator, input: t.Input) !t.Output {
    if (!c.mac) return error.PlatformNotSupported;
    const pool = objc.Pool.push();
    defer pool.pop();
    return switch (input.provider) {
        .notes => notes(a, input),
        .music => music(a, input),
        .messages => send(input),
        else => error.UnsupportedCommand,
    };
}
fn notes(a: std.mem.Allocator, input: t.Input) !t.Output {
    const application = try app("com.apple.Notes");
    const all = try get(application, "notes");
    if (input.operation == .create) {
        if (input.fields[0].len == 0) return error.TitleRequired;
        const cls = objc.msg(?objc.Object, application, "classForScriptingClass:", .{objc.nsString("note")}) orelse return error.AutomationDenied;
        const html = try noteHTML(a, input.fields[0], input.fields[1]);
        const props = c.dict(&.{objc.nsString("body")}, &.{objc.nsString(html)});
        const note = objc.msg(objc.Object, objc.msg(objc.Object, cls, "alloc", .{}), "initWithProperties:", .{props});
        defer objc.release(note);
        try input.check();
        objc.msg(void, all, "addObject:", .{note});
        try check();
        return .{ .message = "Note created" };
    }
    if (input.operation == .detail or input.operation == .append) {
        const note = objc.msg(objc.Object, all, "objectWithID:", .{objc.nsString(input.id)});
        if (input.operation == .append) {
            const old = try string(a, note, "body");
            const html = try std.fmt.allocPrint(a, "{s}<div>{s}</div>", .{ old, try htmlEscape(a, input.fields[0]) });
            try input.check();
            objc.msg(void, note, "setBody:", .{objc.nsString(html)});
            try check();
            return .{ .message = "Text appended to note" };
        }
        return .{ .items = try a.dupe(t.Item, &.{.{ .id = input.id, .title = try string(a, note, "name"), .body = try string(a, note, "plaintext"), .url = try noteURL(a, input.id) }}) };
    }
    var items: std.ArrayList(t.Item) = .empty;
    // Fetch names in one event, then resolve only matching notes.
    const names = objc.msg(?objc.Object, all, "arrayByApplyingSelector:", .{objc.sel("name")}) orelse return error.AutomationDenied;
    try check();
    const n = objc.msg(objc.NSUInteger, names, "count", .{});
    for (0..@min(n, 20000)) |i| {
        try input.check();
        if (items.items.len == 100) break;
        const name = try c.string(a, objc.msg(?objc.Object, names, "objectAtIndex:", .{@as(objc.NSUInteger, i)}));
        if (!c.matches(input.query, name)) continue;
        const note = objc.msg(objc.Object, all, "objectAtIndex:", .{@as(objc.NSUInteger, i)});
        const id = try string(a, note, "id");
        try items.append(a, .{ .id = id, .title = name, .url = try noteURL(a, id), .subtitle = "Apple Notes" });
    }
    return .{ .items = items.items };
}
fn noteURL(a: std.mem.Allocator, id: []const u8) ![]const u8 {
    // Notes exposes its stable Core Data identifier. shownote accepts its p-ID.
    const at = std.mem.lastIndexOfScalar(u8, id, '/') orelse return "";
    return std.fmt.allocPrint(a, "notes://showNote?identifier={s}", .{id[at + 1 ..]});
}
pub fn htmlEscape(a: std.mem.Allocator, text: []const u8) ![]const u8 {
    var w: std.Io.Writer.Allocating = .init(a);
    for (text) |ch| try w.writer.writeAll(switch (ch) {
        '&' => "&amp;",
        '<' => "&lt;",
        '>' => "&gt;",
        '"' => "&quot;",
        '\n' => "<br>",
        else => &.{ch},
    });
    return w.toOwnedSlice();
}
pub fn noteHTML(a: std.mem.Allocator, title: []const u8, body: []const u8) ![]const u8 {
    const safe_title = try htmlEscape(a, title);
    defer a.free(safe_title);
    const safe_body = try htmlEscape(a, body);
    defer a.free(safe_body);
    return std.fmt.allocPrint(a, "<h1>{s}</h1><div>{s}</div>", .{ safe_title, safe_body });
}
fn music(a: std.mem.Allocator, input: t.Input) !t.Output {
    const application = try app("com.apple.Music");
    try input.check();
    switch (input.operation) {
        .play_pause => {
            objc.msg(void, application, "playpause", .{});
            try check();
            return .{ .message = "Playback toggled" };
        },
        .next => {
            objc.msg(void, application, "nextTrack", .{});
            try check();
            return .{ .message = "Next track" };
        },
        .previous => {
            objc.msg(void, application, "previousTrack", .{});
            try check();
            return .{ .message = "Previous track" };
        },
        .volume => {
            const v = std.fmt.parseInt(i32, input.fields[0], 10) catch return error.InvalidVolume;
            if (v < 0 or v > 100) return error.InvalidVolume;
            objc.msg(void, application, "setSoundVolume:", .{@as(objc.NSInteger, v)});
            try check();
            return .{ .message = "Volume changed" };
        },
        .detail => {
            const tracks = try get(application, "tracks");
            const track = objc.msg(objc.Object, tracks, "objectWithID:", .{objc.msg(objc.Object, objc.class("NSNumber"), "numberWithLongLong:", .{std.fmt.parseInt(i64, input.id, 10) catch return error.InvalidTrack})});
            try input.check();
            objc.msg(void, application, "play:once:", .{ track, objc.NO });
            try check();
            return .{ .message = "Playing track" };
        },
        else => {},
    }
    var items: std.ArrayList(t.Item) = .empty;
    const tracks = try get(application, "tracks");
    const names = objc.msg(?objc.Object, tracks, "arrayByApplyingSelector:", .{objc.sel("name")}) orelse return error.AutomationDenied;
    try check();
    const n = objc.msg(objc.NSUInteger, names, "count", .{});
    for (0..@min(n, 30000)) |i| {
        try input.check();
        if (items.items.len == 100) break;
        const name = try c.string(a, objc.msg(?objc.Object, names, "objectAtIndex:", .{@as(objc.NSUInteger, i)}));
        if (!c.matches(input.query, name)) continue;
        const track = objc.msg(objc.Object, tracks, "objectAtIndex:", .{@as(objc.NSUInteger, i)});
        const id = objc.msg(objc.NSInteger, track, "id", .{});
        try check();
        try items.append(a, .{ .id = try std.fmt.allocPrint(a, "{d}", .{id}), .title = name, .subtitle = try string(a, track, "artist") });
    }
    return .{ .items = items.items };
}
fn send(input: t.Input) !t.Output {
    if (input.fields[0].len == 0 or input.fields[1].len == 0) return error.RecipientAndMessageRequired;
    const application = try app("com.apple.MobileSMS");
    const recipient = input.fields[0];
    var target: objc.Object = undefined;
    if (std.mem.indexOfScalar(u8, recipient, ';') != null) {
        target = objc.msg(objc.Object, try get(application, "chats"), "objectWithID:", .{objc.nsString(recipient)});
    } else {
        const accounts = try get(application, "accounts");
        const n = objc.msg(objc.NSUInteger, accounts, "count", .{});
        var account: ?objc.Object = null;
        for (0..n) |i| {
            const candidate = objc.msg(objc.Object, accounts, "objectAtIndex:", .{@as(objc.NSUInteger, i)});
            if (objc.msg(objc.BOOL, candidate, "enabled", .{}) != objc.NO and objc.msg(u32, candidate, "serviceType", .{}) == 0x73696d73) {
                account = candidate;
                break;
            }
        }
        try check();
        const active = account orelse return error.MessagesAccountUnavailable;
        var arena = std.heap.ArenaAllocator.init(t.secure_allocator);
        defer arena.deinit();
        const a = arena.allocator();
        const id = try std.fmt.allocPrint(a, "{s}:{s}", .{ try string(a, active, "id"), recipient });
        target = objc.msg(objc.Object, try get(application, "participants"), "objectWithID:", .{objc.nsString(id)});
    }
    try input.check();
    objc.msg(void, application, "send:to:", .{ objc.nsString(input.fields[1]), target });
    try check();
    return .{ .message = "Message sent" };
}

test "native Notes content is escaped instead of interpreted" {
    const a = std.testing.allocator;
    const html = try noteHTML(a, "<title>", "a & b\nnext");
    defer a.free(html);
    try std.testing.expectEqualStrings("<h1>&lt;title&gt;</h1><div>a &amp; b<br>next</div>", html);
}
