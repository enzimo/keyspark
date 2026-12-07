const std = @import("std");
const c = @import("common.zig");
const t = c.types;
const objc = @import("nanoui").objc;
const mem = std.heap.smp_allocator;
fn io() std.Io {
    return std.Io.Threaded.global_single_threaded.io();
}
const Pending = struct {
    refs: std.atomic.Value(u8) = .init(2),
    event: std.Io.Event = .unset,
    allowed: bool = false,
    rows: ?objc.Object = null,
    fn release(p: *Pending) void {
        if (p.refs.fetchSub(1, .acq_rel) == 1) {
            if (p.rows) |r| objc.release(r);
            mem.destroy(p);
        }
    }
    fn authorized(p: *Pending, allowed: objc.BOOL, _: ?objc.Object) void {
        p.allowed = allowed != objc.NO;
        p.event.set(io());
        p.release();
    }
    fn fetched(p: *Pending, rows: ?objc.Object) void {
        if (rows) |r| {
            p.rows = objc.msg(objc.Object, r, "retain", .{});
        }
        p.event.set(io());
        p.release();
    }
    fn wait(p: *Pending, input: t.Input) !void {
        var ticks: usize = 0;
        while (!p.event.isSet()) : (ticks += 1) {
            try input.check();
            if (ticks > 600) return error.ServiceTimedOut;
            p.event.waitTimeout(io(), .{ .duration = .{ .raw = .fromMilliseconds(200), .clock = .awake } }) catch |err| if (err != error.Timeout) return err;
        }
    }
};
pub fn run(a: std.mem.Allocator, input: t.Input) !t.Output {
    if (!c.mac) return error.PlatformNotSupported;
    const pool = objc.Pool.push();
    defer pool.pop();
    const store = objc.msg(objc.Object, objc.class("EKEventStore"), "new", .{});
    defer objc.release(store);
    const status = objc.msg(objc.NSInteger, objc.class("EKEventStore"), "authorizationStatusForEntityType:", .{@as(objc.NSInteger, 1)});
    if (status == 0) {
        const p = try mem.create(Pending);
        p.* = .{};
        defer p.release();
        var block = objc.Block(Pending, &.{ objc.BOOL, ?objc.Object }).init(p, Pending.authorized);
        objc.msg(void, store, "requestFullAccessToRemindersWithCompletion:", .{@as(*anyopaque, @ptrCast(&block))});
        try p.wait(input);
        if (!p.allowed) return error.RemindersDenied;
    } else if (status != 3) return error.RemindersDenied;
    try input.check();
    if (input.operation == .complete) {
        const reminder = objc.msg(?objc.Object, store, "calendarItemWithIdentifier:", .{objc.nsString(input.id)}) orelse return error.ReminderNotFound;
        objc.msg(void, reminder, "setCompleted:", .{objc.YES});
        try input.check();
        var err: ?objc.Object = null;
        if (!objc.msg(objc.BOOL, store, "saveReminder:commit:error:", .{ reminder, objc.YES, &err })) return error.CouldNotSaveReminder;
        return .{ .message = "Reminder completed" };
    }
    if (input.operation == .create) {
        if (input.fields[0].len == 0) return error.TitleRequired;
        const reminder = objc.msg(objc.Object, objc.class("EKReminder"), "reminderWithEventStore:", .{store});
        const calendar = objc.msg(?objc.Object, store, "defaultCalendarForNewReminders", .{}) orelse return error.NoReminderList;
        objc.msg(void, reminder, "setCalendar:", .{calendar});
        objc.msg(void, reminder, "setTitle:", .{objc.nsString(input.fields[0])});
        objc.msg(void, reminder, "setNotes:", .{objc.nsString(input.fields[1])});
        if (input.fields[2].len > 0) {
            const date = try dueDate(input.fields[2]);
            const components = objc.msg(objc.Object, objc.class("NSDateComponents"), "new", .{});
            defer objc.release(components);
            objc.msg(void, components, "setYear:", .{@as(objc.NSInteger, date[0])});
            objc.msg(void, components, "setMonth:", .{@as(objc.NSInteger, date[1])});
            objc.msg(void, components, "setDay:", .{@as(objc.NSInteger, date[2])});
            objc.msg(void, reminder, "setDueDateComponents:", .{components});
        }
        try input.check();
        var err: ?objc.Object = null;
        if (!objc.msg(objc.BOOL, store, "saveReminder:commit:error:", .{ reminder, objc.YES, &err })) return error.CouldNotSaveReminder;
        return .{ .message = "Reminder created" };
    }
    const predicate = objc.msg(objc.Object, store, "predicateForRemindersInCalendars:", .{@as(?objc.Object, null)});
    const p = try mem.create(Pending);
    p.* = .{};
    defer p.release();
    var block = objc.Block(Pending, &.{?objc.Object}).init(p, Pending.fetched);
    _ = objc.msg(?objc.Object, store, "fetchRemindersMatchingPredicate:completion:", .{ predicate, @as(*anyopaque, @ptrCast(&block)) });
    try p.wait(input);
    const rows = p.rows orelse return error.CouldNotReadReminders;
    var items: std.ArrayList(t.Item) = .empty;
    const n = objc.msg(objc.NSUInteger, rows, "count", .{});
    for (0..n) |i| {
        try input.check();
        if (items.items.len == 200) break;
        const r = objc.msg(objc.Object, rows, "objectAtIndex:", .{@as(objc.NSUInteger, i)});
        if (objc.msg(objc.BOOL, r, "isCompleted", .{}) != objc.NO) continue;
        const title = try c.string(a, objc.msg(?objc.Object, r, "title", .{}));
        if (!c.matches(input.query, title)) continue;
        const calendar = objc.msg(?objc.Object, r, "calendar", .{});
        try items.append(a, .{ .id = try c.string(a, objc.msg(?objc.Object, r, "calendarItemIdentifier", .{})), .title = title, .body = try c.string(a, objc.msg(?objc.Object, r, "notes", .{})), .subtitle = if (calendar) |cal| try c.string(a, objc.msg(?objc.Object, cal, "title", .{})) else "" });
    }
    return .{ .items = items.items };
}
pub fn dueDate(text: []const u8) ![3]u16 {
    if (text.len != 10 or text[4] != '-' or text[7] != '-') return error.InvalidDate;
    const year = std.fmt.parseInt(u16, text[0..4], 10) catch return error.InvalidDate;
    const month = std.fmt.parseInt(u16, text[5..7], 10) catch return error.InvalidDate;
    const day = std.fmt.parseInt(u16, text[8..10], 10) catch return error.InvalidDate;
    if (year < 1900 or month < 1 or month > 12 or day < 1) return error.InvalidDate;
    const leap = year % 4 == 0 and (year % 100 != 0 or year % 400 == 0);
    const days = [_]u16{ 31, if (leap) 29 else 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31 };
    if (day > days[month - 1]) return error.InvalidDate;
    return .{ year, month, day };
}
test "reminder dates reject impossible dates" {
    try std.testing.expectEqual([3]u16{ 2024, 2, 29 }, try dueDate("2024-02-29"));
    try std.testing.expectError(error.InvalidDate, dueDate("2025-02-29"));
    try std.testing.expectError(error.InvalidDate, dueDate("2026-00-10"));
}
