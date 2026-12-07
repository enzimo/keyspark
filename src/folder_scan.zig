//! Folder I/O runs off the UI thread. A job owns a snapshot of the paths;
//! the main thread adopts its index only if those paths are still current.
const std = @import("std");
const nanoui = @import("nanoui");
const apps = @import("apps.zig");
const folders = @import("folders.zig");
const abbreviations = @import("abbreviations.zig");
const mem = std.heap.smp_allocator;

const Delivery = struct {
    owner: ?*Scanner,
    job: ?*Job,
};

const Job = struct {
    delivery: *Delivery,
    io: std.Io,
    folders: folders.Folders,
    generation: u64,
    thread: ?std.Thread = null,
    cancel: std.atomic.Value(bool) = .init(false),
    index: apps.Index = .init(mem),
    scan: folders.Scan = .{},
    targets: []const apps.App = &.{},

    fn run(j: *Job) void {
        j.work();
        _ = nanoui.App.onMain(j.delivery, delivered);
    }

    fn work(j: *Job) void {
        j.scan.cancel = &j.cancel;
        j.scan.run(&j.index, j.io, &j.folders);
        for (j.targets) |item| {
            if (j.cancel.load(.acquire)) break;
            abbreviations.addTarget(&j.index, j.io, item);
        }
        j.index.sort();
    }

    fn destroy(j: *Job) void {
        j.index.deinit();
        mem.destroy(j);
    }
};

pub const Scanner = struct {
    depth: u8 = 2,
    targets: ?*const abbreviations.Book = null,
    io: std.Io = undefined,
    folders: ?*const folders.Folders = null,
    ctx: ?*anyopaque = null,
    changed: ?*const fn (*anyopaque) void = null,
    index: ?apps.Index = null,
    job: ?*Job = null,
    generation: u64 = 0,
    requested: bool = false,
    last_scan: ?i64 = null,
    limited: bool = false,
    unavailable: usize = 0,
    failed: bool = false,

    pub fn init(s: *Scanner, io: std.Io, paths: *const folders.Folders, ctx: *anyopaque, changed: *const fn (*anyopaque) void) void {
        s.io = io;
        s.folders = paths;
        s.ctx = ctx;
        s.changed = changed;
    }

    pub fn deinit(s: *Scanner) void {
        if (s.job) |j| {
            j.cancel.store(true, .release);
            if (j.thread) |t| t.join();
            // Its queued main-thread delivery can outlive the app. It
            // keeps only this small token, never a pointer into Live.
            j.delivery.owner = null;
            j.delivery.job = null;
            j.destroy();
            s.job = null;
        }
        if (s.index) |*ix| ix.deinit();
        s.index = null;
        s.folders = null;
    }

    pub fn note(s: *const Scanner) []const u8 {
        if (s.failed) return "Folder scanning could not start. Try reopening Nanolight.";
        if (s.job != null) return "Scanning folders…";
        if (s.limited) return "Search is limited to the first 20,000 entries. Choose smaller folders to include more contents.";
        if (s.unavailable > 0) return "Some folders could not be read. Check their permissions or reconnect their volumes.";
        return "Folder paths and file usage stay on this computer.";
    }

    /// Opening the panel can refresh contents, at most once per 10 s.
    pub fn refresh(s: *Scanner) void {
        if (s.folders == null or s.job != null) return;
        const now = std.Io.Clock.awake.now(s.io).toMilliseconds();
        if (!s.requested) if (s.last_scan) |last| if (now - last < 10_000) return;
        s.start(now);
    }

    /// Removal is immediate; a job for old paths must not reintroduce it.
    pub fn invalidate(s: *Scanner) void {
        s.cancel();
        s.requested = true;
        s.refresh();
    }

    /// Preference changes may keep the current catalog visible while a
    /// replacement validates their individual targets in the background.
    pub fn restart(s: *Scanner) void {
        s.generation +%= 1;
        s.requested = true;
        if (s.job) |j| j.cancel.store(true, .release);
        s.refresh();
    }

    pub fn cancel(s: *Scanner) void {
        s.generation +%= 1;
        s.requested = false;
        if (s.job) |j| j.cancel.store(true, .release);
        if (s.index) |*ix| ix.deinit();
        s.index = null;
    }

    pub fn append(s: *const Scanner, ix: *apps.Index) void {
        if (s.index) |*have| for (have.apps.items) |a| {
            const exact = a.kind == .app and s.targets != null and s.targets.?.hasManualTarget(a.path);
            if (exact) ix.addExact(a.name, a.path, a.folder, a.kind) catch return else ix.addEntry(a.name, a.path, a.folder, a.kind) catch return;
        };
    }

    fn start(s: *Scanner, now: i64) void {
        const paths = s.folders orelse return;
        const delivery = mem.create(Delivery) catch {
            s.failed = true;
            return;
        };
        const j = mem.create(Job) catch {
            mem.destroy(delivery);
            s.failed = true;
            return;
        };
        delivery.* = .{ .owner = s, .job = j };
        j.* = .{ .delivery = delivery, .io = s.io, .folders = paths.*, .generation = s.generation };
        j.scan.depth = s.depth;
        if (s.targets) |book| j.targets = book.snapshotTargets(j.index.arena.allocator()) catch {
            j.destroy();
            mem.destroy(delivery);
            s.failed = true;
            return;
        };
        j.thread = std.Thread.spawn(.{}, Job.run, .{j}) catch {
            j.destroy();
            mem.destroy(delivery);
            s.failed = true;
            return;
        };
        s.failed = false;
        s.requested = false;
        s.last_scan = now;
        s.job = j;
    }
};

fn delivered(ctx: ?*anyopaque) callconv(.c) void {
    const d: *Delivery = @ptrCast(@alignCast(ctx));
    defer mem.destroy(d);
    const s = d.owner orelse return;
    const j = d.job orelse return;
    if (j.thread) |t| t.join();
    defer j.destroy();
    s.job = null;
    if (j.generation == s.generation) {
        // Throttle from completion, including when a slow volume took
        // longer than the refresh interval. Adoption itself rescans the
        // combined index and must not start another folder job.
        s.last_scan = std.Io.Clock.awake.now(s.io).toMilliseconds();
        if (s.index) |*old| old.deinit();
        s.index = j.index;
        j.index = .init(mem);
        s.limited = j.scan.limited;
        s.unavailable = j.scan.unavailable;
        if (s.changed) |f| f(s.ctx.?);
    }
    if (s.requested) s.refresh();
}

/// Exercises real worker threads without a platform event loop. Delivery
/// is invoked explicitly after the same work used by the running app.
fn testJob(s: *Scanner, paths: folders.Folders) !*Delivery {
    const d = try mem.create(Delivery);
    errdefer mem.destroy(d);
    const j = try mem.create(Job);
    errdefer mem.destroy(j);
    d.* = .{ .owner = s, .job = j };
    j.* = .{ .delivery = d, .io = s.io, .folders = paths, .generation = s.generation };
    j.thread = try std.Thread.spawn(.{}, Job.work, .{j});
    s.job = j;
    return d;
}

test "folder workers adopt current results and discard a removed root's in-flight result" {
    const t = std.testing;
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(t.io, .{ .sub_path = "report.txt", .data = "test" });
    var buf: [folders.max_path]u8 = undefined;
    const n = try tmp.dir.realPath(t.io, &buf);
    var paths: folders.Folders = .{};
    _ = paths.put(buf[0..n]);
    const Counter = struct {
        n: usize = 0,
        fn changed(ctx: *anyopaque) void {
            const c: *@This() = @ptrCast(@alignCast(ctx));
            c.n += 1;
        }
    };
    var counter: Counter = .{};
    var s: Scanner = .{};
    s.init(t.io, &paths, &counter, Counter.changed);
    defer s.deinit();
    delivered(try testJob(&s, paths));
    try t.expectEqual(@as(usize, 1), counter.n);
    try t.expect(s.index.?.find("report.txt") != null);
    const d = try testJob(&s, paths);
    // A configuration change cancels the old job and removes cached
    // entries at once. No new event-loop job is needed in this test.
    s.invalidate();
    s.folders = null;
    delivered(d);
    try t.expect(s.index == null);
    try t.expectEqual(@as(usize, 1), counter.n);
}

test "closing the scanner joins its worker and makes queued delivery harmless" {
    const t = std.testing;
    var paths: folders.Folders = .{};
    var s: Scanner = .{ .io = t.io, .folders = &paths };
    const d = try testJob(&s, paths);
    s.deinit();
    try t.expect(d.owner == null and d.job == null);
    delivered(d);
}

test "a real macOS folder job delivers through the main queue without a window" {
    if (@import("builtin").os.tag != .macos) return error.SkipZigTest;
    const t = std.testing;
    const objc = nanoui.objc;
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(t.io, .{ .sub_path = "delivered.txt", .data = "test" });
    try tmp.dir.createDirPath(t.io, "Child");
    try tmp.dir.writeFile(t.io, .{ .sub_path = "Child/not-browsed.txt", .data = "test" });
    try tmp.dir.createDirPath(t.io, "Child/Pinned.app");
    var buf: [folders.max_path]u8 = undefined;
    const n = try tmp.dir.realPath(t.io, &buf);
    var paths: folders.Folders = .{};
    _ = paths.put(buf[0..n]);
    var pin_buf: [folders.max_path]u8 = undefined;
    const pin_path = try std.fmt.bufPrint(&pin_buf, "{s}/Child/Pinned.app", .{buf[0..n]});
    var book: abbreviations.Book = .{ .gpa = t.allocator };
    defer book.deinit();
    try book.assign("pinned", .{ .name = "Pinned App", .path = pin_path, .folder = "Child", .kind = .app });
    var s: Scanner = .{ .io = t.io, .folders = &paths, .depth = 1, .targets = &book };
    defer s.deinit();
    s.refresh();
    try t.expect(s.job != null);
    const deadline = std.Io.Clock.awake.now(t.io).toMilliseconds() + 2000;
    const pool = objc.Pool.push();
    defer pool.pop();
    const loop = objc.msg(objc.Object, objc.class("NSRunLoop"), "currentRunLoop", .{});
    while (s.job != null and std.Io.Clock.awake.now(t.io).toMilliseconds() < deadline) {
        const until = objc.msg(objc.Object, objc.class("NSDate"), "dateWithTimeIntervalSinceNow:", .{@as(f64, 0.01)});
        objc.msg(void, loop, "runUntilDate:", .{until});
    }
    try t.expect(s.job == null);
    try t.expect(s.index.?.find("delivered.txt") != null);
    try t.expect(s.index.?.find("Child") != null);
    try t.expect(s.index.?.find("not-browsed.txt") == null);
    try t.expect(s.index.?.findPath(pin_path) != null);
    var combined: apps.Index = .init(t.allocator);
    defer combined.deinit();
    try combined.add("Pinned App", "/Different/Pinned.app");
    s.append(&combined);
    try t.expect(combined.findPath(pin_path) != null);
    // Finishing a scan does not recursively schedule another one.
    s.refresh();
    try t.expect(s.job == null);
}
