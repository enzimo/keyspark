//! Runs a Raycast script command (script_commands.zig) from its row, in
//! Zig: its arguments asked for first (a form in the panel, ⌘↩ runs), then
//! the script started with them, what it prints read as it comes (nothing
//! polls) and shown by its mode: `silent` hides the panel and says the last
//! line in the footer, `compact` and `inline` show the last line,
//! `fullOutput` everything, live. The panel's screen is command_view.zig's.
const std = @import("std");
const builtin = @import("builtin");
const nanoui = @import("nanoui");
const sc = @import("script_commands.zig");
const model = @import("command_model.zig");
const Ext = @import("command_view.zig").Ext;
const reap = @import("reap.zig");
const windows = builtin.os.tag == .windows;

pub const Hooks = struct {
    ctx: *anyopaque,
    hide: *const fn (ctx: *anyopaque) void,
    redraw: *const fn (ctx: *anyopaque) void,
    copy: *const fn (ctx: *anyopaque, text: []const u8) void,
    /// Said in the search's footer (a silent script's last line).
    footer: *const fn (ctx: *anyopaque, text: []const u8) void,
};

const max_out = 256 * 1024;

fn io() std.Io {
    return std.Io.Threaded.global_single_threaded.io();
}

pub const Runner = struct {
    gpa: std.mem.Allocator,
    /// The app's (processes need a real one: the global single-threaded
    /// Io can't start them).
    io: std.Io,
    ext: *Ext,
    hooks: Hooks,
    /// The script: its path, its bytes and its header (in `arena`).
    arena: ?std.heap.ArenaAllocator = null,
    file: []const u8 = "",
    bytes: []const u8 = "",
    meta: sc.Meta = .{},
    title: []const u8 = "",
    args: [3]std.ArrayList(u8) = .{ .empty, .empty, .empty },
    child: ?std.process.Child = null,
    watch: ?nanoui.fdwatch.Watch = null,
    /// The script after its output ended, until it has exited.
    waiting: ?*reap.Exit = null,
    out: std.ArrayList(u8) = .empty,
    /// The command's screen is up (not a silent run).
    shown: bool = false,
    footer_buf: [160]u8 = undefined,

    pub fn deinit(r: *Runner) void {
        r.stop();
        r.drop();
        for (&r.args) |*a| a.deinit(r.gpa);
        r.out.deinit(r.gpa);
    }

    fn drop(r: *Runner) void {
        if (r.arena) |*a| a.deinit();
        r.arena = null;
    }

    /// Opens a row's script (`script:<file>`).
    pub fn start(r: *Runner, path: []const u8, title: []const u8, icon: ?[]const u8) void {
        r.stop();
        r.drop();
        r.arena = .init(r.gpa);
        const a = r.arena.?.allocator();
        r.file = a.dupe(u8, path[sc.prefix.len..]) catch return;
        r.title = a.dupe(u8, title) catch return;
        r.bytes = std.Io.Dir.cwd().readFileAlloc(io(), r.file, a, .limited(1 << 20)) catch "";
        r.meta = sc.parse(a, r.bytes) orelse .{ .title = r.title };
        for (&r.args) |*x| x.clearRetainingCapacity();
        r.ext.start(r.title, icon, .{ .ctx = r, .func = Runner.said });
        r.shown = true;
        if (r.meta.argCount() > 0 or r.meta.confirm) return r.ask();
        r.run();
    }

    /// The arguments' form (or, with none, \"Run X?\"), Run on ⌘↩.
    fn ask(r: *Runner) void {
        var arena: std.heap.ArenaAllocator = .init(r.gpa);
        const a = arena.allocator();
        var fields: std.ArrayList(model.Field) = .empty;
        for (r.meta.args, 0..) |maybe, i| {
            const arg = maybe orelse continue;
            var opts: std.ArrayList(model.Option) = .empty;
            for (arg.data) |d| opts.append(a, .{ .value = d.value, .title = d.title }) catch {};
            const dropdown = std.mem.eql(u8, arg.type, "dropdown");
            if (dropdown and arg.data.len > 0 and r.args[i].items.len == 0) r.args[i].appendSlice(r.gpa, arg.data[0].value) catch {};
            const first: std.json.Value = .{ .string = a.dupe(u8, r.args[i].items) catch "" };
            fields.append(a, .{
                .id = a.dupe(u8, &.{ 'a', 'r', 'g', @intCast('1' + i) }) catch continue,
                .type = if (dropdown) "dropdown" else "text",
                .title = if (arg.placeholder.len > 0) arg.placeholder else "Argument",
                .placeholder = if (arg.optional) "Optional" else "",
                .value = first,
                .options = opts.items,
            }) catch {};
        }
        const run_action = a.dupe(model.Action, &.{.{ .id = "run", .title = "Run" }}) catch &.{};
        const v: model.View = if (fields.items.len > 0)
            .{ .kind = "form", .title = r.title, .fields = fields.items, .actions = run_action }
        else
            .{ .kind = "detail", .title = r.title, .markdown = std.fmt.allocPrint(a, "# Run {s}?\n{s}", .{ r.title, r.meta.description }) catch "", .actions = run_action };
        r.ext.show(arena, v);
        r.hooks.redraw(r.hooks.ctx);
    }

    /// Starts the script with its arguments.
    fn run(r: *Runner) void {
        r.stop();
        r.out.clearRetainingCapacity();
        const a = r.arena.?.allocator();
        var cmd_buf: [8][]const u8 = undefined;
        const cmd = sc.command(r.bytes, r.file, &cmd_buf);
        var argv: std.ArrayList([]const u8) = .empty;
        // Its errors with its output: through sh, where there is one.
        if (!windows) argv.appendSlice(a, &.{ "/bin/sh", "-c", "exec \"$@\" 2>&1", "sh" }) catch return;
        argv.appendSlice(a, cmd) catch return;
        for (r.meta.args, 0..) |maybe, i| {
            const arg = maybe orelse continue;
            const v = r.args[i].items;
            if (v.len == 0 and !arg.optional) return r.fail("Fill in every argument that isn't optional.");
            var enc: [2048]u8 = undefined;
            const value = if (arg.percentEncoded) sc.encode(&enc, v) else v;
            if (sc.argProblem(r.file, value)) |problem| return r.fail(problem);
            argv.append(a, a.dupe(u8, value) catch return) catch return;
        }
        const dir = r.workDir(a);
        const child = std.process.spawn(r.io, .{ .argv = argv.items, .cwd = .{ .path = dir }, .stdin = .ignore, .stdout = .pipe, .stderr = if (windows) .ignore else .inherit, .create_no_window = windows }) catch
            return r.fail("The script couldn't be started (is its interpreter installed?).");
        r.child = child;
        const out = child.stdout.?;
        r.watch = if (windows)
            nanoui.fdwatch.reader(out.handle, r, bytesIn, ended) catch null
        else
            nanoui.fdwatch.readable(out.handle, r, readable) catch null;
        if (r.meta.mode == .silent) {
            r.shown = false;
            r.ext.stop();
            r.hooks.hide(r.hooks.ctx);
        } else r.showOutput(false);
    }

    /// Its directory: `currentDirectoryPath` (with ~), else the script's.
    fn workDir(r: *Runner, a: std.mem.Allocator) []const u8 {
        const d = r.meta.cwd;
        if (d.len > 0) {
            if (d[0] != '~') return d;
            const home = std.c.getenv(if (windows) "USERPROFILE" else "HOME") orelse return d;
            return std.fs.path.join(a, &.{ std.mem.span(home), d[1..] }) catch d;
        }
        return std.fs.path.dirname(r.file) orelse ".";
    }

    fn fail(r: *Runner, why: []const u8) void {
        // Said in the panel (and the footer), not left at "Starting…".
        if (r.ext.view == null) {
            var arena: std.heap.ArenaAllocator = .init(r.gpa);
            const md = std.fmt.allocPrint(arena.allocator(), "# {s}\n{s}", .{ r.title, why }) catch "";
            r.ext.show(arena, .{ .kind = "detail", .title = r.title, .markdown = md });
        }
        r.ext.note(why, true);
        r.hooks.redraw(r.hooks.ctx);
    }

    /// What it printed so far, as its mode shows it.
    fn showOutput(r: *Runner, done: bool) void {
        if (!r.shown) return;
        var arena: std.heap.ArenaAllocator = .init(r.gpa);
        const a = arena.allocator();
        const text = std.mem.trimEnd(u8, r.out.items, " \r\n");
        const acts = a.dupe(model.Action, &.{ .{ .id = "copy", .title = "Copy Output" }, .{ .id = "again", .title = "Run Again" } }) catch &.{};
        var v: model.View = .{ .kind = "detail", .title = r.title, .loading = !done, .actions = if (done) acts else &.{} };
        if (r.meta.mode == .full_output) {
            v.output = a.dupe(u8, if (text.len == 0 and done) "(no output)" else text) catch "";
        } else {
            const last = if (std.mem.lastIndexOfScalar(u8, text, '\n')) |nl| text[nl + 1 ..] else text;
            v.markdown = std.fmt.allocPrint(a, "# {s}", .{if (last.len > 0) last else if (done) "Done" else "Running…"}) catch "";
        }
        r.ext.show(arena, v);
        r.hooks.redraw(r.hooks.ctx);
    }

    fn said(ctx: *anyopaque, line: []const u8) void {
        const r: *Runner = @ptrCast(@alignCast(ctx));
        var arena: std.heap.ArenaAllocator = .init(r.gpa);
        defer arena.deinit();
        const m = model.parse(arena.allocator(), line) catch return;
        const id = if (m.id) |v| (if (v == .string) v.string else "") else "";
        if (std.mem.eql(u8, m.type, "field")) {
            if (id.len == 4 and id[3] >= '1' and id[3] <= '3') {
                const slot = &r.args[id[3] - '1'];
                slot.clearRetainingCapacity();
                if (m.value == .string) slot.appendSlice(r.gpa, m.value.string) catch {};
                // A dropdown shows what was picked (text fields keep their own).
                if (r.meta.args[id[3] - '1']) |arg| if (std.mem.eql(u8, arg.type, "dropdown")) r.ask();
            }
        } else if (std.mem.eql(u8, m.type, "action")) {
            if (std.mem.eql(u8, id, "run") or std.mem.eql(u8, id, "again")) {
                if (std.mem.eql(u8, id, "again") and (r.meta.argCount() > 0 or r.meta.confirm)) return r.ask();
                r.run();
            } else if (std.mem.eql(u8, id, "copy")) {
                r.hooks.copy(r.hooks.ctx, std.mem.trimEnd(u8, r.out.items, "\n"));
                r.ext.note("Copied to the clipboard", false);
            }
        } else if (std.mem.eql(u8, m.type, "pop")) {
            r.stop();
            r.shown = false;
            r.ext.stop();
            r.hooks.redraw(r.hooks.ctx);
        }
    }

    /// Ends a script still running (nothing waits on it here).
    pub fn stop(r: *Runner) void {
        if (r.watch) |w| w.cancel();
        r.watch = null;
        if (r.child) |c| reap.stop(r.io, c);
        r.child = null;
        if (r.waiting) |x| x.stop();
        r.waiting = null;
    }

    fn readable(ctx: ?*anyopaque) callconv(.c) void {
        const r: *Runner = @ptrCast(@alignCast(ctx));
        const c = r.child orelse return;
        var buf: [16 * 1024]u8 = undefined;
        const n = std.c.read(c.stdout.?.handle, &buf, buf.len);
        if (n < 0) switch (std.c.errno(n)) {
            // Not the end: there is more to come.
            .INTR, .AGAIN => return,
            else => return ended(ctx),
        };
        if (n == 0) return ended(ctx);
        r.feed(buf[0..@intCast(n)]);
    }

    fn bytesIn(ctx: ?*anyopaque, bytes: []const u8) void {
        const r: *Runner = @ptrCast(@alignCast(ctx));
        r.feed(bytes);
    }

    fn feed(r: *Runner, bytes: []const u8) void {
        const room = max_out -| r.out.items.len;
        r.out.appendSlice(r.gpa, bytes[0..@min(bytes.len, room)]) catch {};
        if (r.meta.mode == .full_output) r.showOutput(false);
    }

    /// Its output ended: how it exits is waited for, not here.
    fn ended(ctx: ?*anyopaque) callconv(.c) void {
        const r: *Runner = @ptrCast(@alignCast(ctx));
        if (r.watch) |w| w.cancel();
        r.watch = null;
        const c = r.child orelse return;
        r.child = null;
        r.waiting = reap.wait(r.io, c, .{ .ctx = r, .func = exited });
    }

    fn exited(ctx: *anyopaque, term: ?reap.Term) void {
        const r: *Runner = @ptrCast(@alignCast(ctx));
        r.waiting = null;
        r.finished(term);
    }

    /// It exited: its output as its mode shows it, and how, if not cleanly.
    fn finished(r: *Runner, term: ?reap.Term) void {
        const ok = if (term) |t| t.success() else false;
        const text = std.mem.trimEnd(u8, r.out.items, " \r\n");
        const last = if (std.mem.lastIndexOfScalar(u8, text, '\n')) |nl| text[nl + 1 ..] else text;
        if (!r.shown) {
            // Silent: the last line, said in the footer of the search.
            const said_text = if (last.len > 0) last else if (ok) r.title else "Failed";
            const n = @min(said_text.len, r.footer_buf.len);
            @memcpy(r.footer_buf[0..n], said_text[0..n]);
            r.hooks.footer(r.hooks.ctx, r.footer_buf[0..n]);
            return;
        }
        r.showOutput(true);
        if (!ok) {
            var buf: [64]u8 = undefined;
            r.ext.note(how(&buf, term), true);
        }
    }
};

/// How a script that didn't succeed ended, for the footer.
fn how(buf: []u8, term: ?reap.Term) []const u8 {
    const t = term orelse return "Failed";
    return switch (t) {
        .exited => |code| std.fmt.bufPrint(buf, "Exited with code {d}", .{code}) catch "Failed",
        else => "Stopped",
    };
}

const Heard = struct {
    buf: [160]u8 = undefined,
    len: usize = 0,

    fn footer(ctx: *anyopaque, text: []const u8) void {
        const h: *Heard = @ptrCast(@alignCast(ctx));
        h.len = @min(text.len, h.buf.len);
        @memcpy(h.buf[0..h.len], text[0..h.len]);
    }
};

fn nop(_: *anyopaque) void {}
fn nopText(_: *anyopaque, _: []const u8) void {}

fn testRunner(ext: *Ext, heard: *Heard, mode: sc.Mode) Runner {
    var r: Runner = .{ .gpa = ext.gpa, .io = std.testing.io, .ext = ext, .hooks = .{ .ctx = heard, .hide = nop, .redraw = nop, .copy = nopText, .footer = Heard.footer } };
    r.arena = .init(ext.gpa);
    r.title = "Greet";
    r.file = "/s/greet.sh";
    r.meta = .{ .title = "Greet", .mode = mode };
    r.shown = true;
    return r;
}

fn noted(ext: *const Ext) []const u8 {
    return ext.note_buf[0..ext.note_len];
}

test "a script's output: compact's last line, fullOutput's every line, and how it ended" {
    const gpa = std.testing.allocator;
    var ext: Ext = .{ .gpa = gpa };
    defer ext.deinit();
    var heard: Heard = .{};
    var r = testRunner(&ext, &heard, .compact);
    defer r.deinit();
    ext.start("Greet", null, .{ .ctx = &r, .func = Runner.said });

    // Compact: the last line printed, as the heading, once it's done.
    r.feed("Starting\n");
    r.feed("Hello, Rach\n\n");
    r.finished(.{ .exited = 0 });
    try std.testing.expectEqualStrings("# Hello, Rach", ext.view.?.markdown.?);
    try std.testing.expect(!ext.view.?.loading);
    try std.testing.expectEqualStrings("Run Again", ext.view.?.actions[1].title);
    try std.testing.expectEqual(@as(usize, 0), ext.note_len);
    r.out.clearRetainingCapacity();
    r.finished(.{ .exited = 0 });
    try std.testing.expectEqualStrings("# Done", ext.view.?.markdown.?);

    // fullOutput: every line, live, then how it failed.
    r.out.clearRetainingCapacity();
    r.meta.mode = .full_output;
    r.feed("one\ntwo\n");
    try std.testing.expect(ext.view.?.loading);
    try std.testing.expectEqualStrings("one\ntwo", ext.view.?.output.?);
    r.finished(.{ .exited = 3 });
    try std.testing.expectEqualStrings("one\ntwo", ext.view.?.output.?);
    try std.testing.expectEqualStrings("Exited with code 3", noted(&ext));
    r.out.clearRetainingCapacity();
    r.finished(null);
    try std.testing.expectEqualStrings("(no output)", ext.view.?.output.?);
    try std.testing.expectEqualStrings("Failed", noted(&ext));

    // Silent: the last line in the search's footer.
    r.shown = false;
    r.out.clearRetainingCapacity();
    r.feed("Copied UUID\n");
    r.finished(.{ .exited = 0 });
    try std.testing.expectEqualStrings("Copied UUID", heard.buf[0..heard.len]);
}

test "a script's arguments are checked before it runs" {
    const gpa = std.testing.allocator;
    var ext: Ext = .{ .gpa = gpa };
    defer ext.deinit();
    var heard: Heard = .{};
    var r = testRunner(&ext, &heard, .compact);
    defer r.deinit();
    ext.start("Greet", null, .{ .ctx = &r, .func = Runner.said });
    r.meta.args[0] = .{ .placeholder = "Name" };
    r.run();
    try std.testing.expect(r.child == null);
    try std.testing.expectEqualStrings("Fill in every argument that isn't optional.", noted(&ext));
    // A batch file's argument with a line break is refused, not run.
    r.file = "C:\\s\\greet.bat";
    try r.args[0].appendSlice(gpa, "a\ncalc");
    r.run();
    try std.testing.expect(r.child == null);
    try std.testing.expectEqualStrings("A .bat or .cmd script's arguments can't have line breaks.", noted(&ext));
}
