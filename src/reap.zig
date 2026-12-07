//! A child process waited for or ended without the panel's thread
//! blocking on it: its pipes closed, then a look every 50 ms (waitpid with
//! WNOHANG; on Windows its handle, not waited on) until it has exited. One
//! being stopped gets SIGTERM, and SIGKILL if it is still there 2 s later;
//! on Windows it is terminated at once.
const std = @import("std");
const builtin = @import("builtin");
const nanoui = @import("nanoui");
const windows = builtin.os.tag == .windows;

pub const Term = std.process.Child.Term;

/// Told how the child ended (null when that couldn't be learned).
pub const Done = struct {
    ctx: *anyopaque,
    func: *const fn (ctx: *anyopaque, term: ?Term) void,
};

const every_ms = 50;
/// Looks before SIGKILL: 2 s.
const kill_after = 2000 / every_ms;

/// Its own memory: it outlives whoever handed the child over.
const mem = std.heap.smp_allocator;

pub const Exit = struct {
    child: std.process.Child,
    io: std.Io,
    done: ?Done,
    stopping: bool = false,
    looks: u32 = 0,

    /// Ends it after all; its `done` is not told.
    pub fn stop(x: *Exit) void {
        x.done = null;
        if (!x.stopping) x.terminate();
    }

    fn terminate(x: *Exit) void {
        x.stopping = true;
        x.looks = 0;
        const id = x.child.id orelse return;
        // TerminateProcess is immediate.
        if (windows) x.child.kill(x.io) else _ = std.c.kill(id, .TERM);
    }

    /// How it ended, if it has (null inside when that isn't known).
    fn ended(x: *Exit) ?(?Term) {
        const id = x.child.id orelse return @as(?Term, null);
        if (windows) {
            if (WaitForSingleObject(id, 0) != 0) return null;
            // Signaled: this wait returns at once (and closes its handle).
            return x.child.wait(x.io) catch @as(?Term, null);
        } else {
            var status: c_int = 0;
            const rc = std.c.waitpid(id, &status, std.c.W.NOHANG);
            if (rc == 0) return null;
            if (rc < 0 and std.c.errno(rc) == .INTR) return null;
            x.child.id = null;
            if (rc < 0) return @as(?Term, null);
            return std.Io.Threaded.statusToTerm(@bitCast(status));
        }
    }
};

extern "kernel32" fn WaitForSingleObject(h: std.os.windows.HANDLE, ms: u32) callconv(.winapi) u32;

fn closePipes(c: *std.process.Child, io: std.Io) void {
    if (c.stdin) |f| f.close(io);
    if (c.stdout) |f| f.close(io);
    if (c.stderr) |f| f.close(io);
    c.stdin = null;
    c.stdout = null;
    c.stderr = null;
}

/// Waits for `child` to exit (its pipes closed now) and tells `done` how
/// it ended. The returned `Exit` is the caller's to `stop` until then.
pub fn wait(io: std.Io, child: std.process.Child, done: Done) ?*Exit {
    var c = child;
    closePipes(&c, io);
    const x = mem.create(Exit) catch {
        // No room to wait off the thread: it is ended instead.
        c.kill(io);
        done.func(done.ctx, null);
        return null;
    };
    x.* = .{ .child = c, .io = io, .done = done };
    nanoui.App.after(every_ms, x, look);
    return x;
}

/// Ends `child`: its pipes closed, SIGTERM, SIGKILL if it is still there
/// 2 s later. Nothing waits on it here.
pub fn stop(io: std.Io, child: std.process.Child) void {
    var c = child;
    closePipes(&c, io);
    if (windows) return c.kill(io);
    const x = mem.create(Exit) catch {
        if (c.id) |id| _ = std.c.kill(id, .KILL);
        return;
    };
    x.* = .{ .child = c, .io = io, .done = null };
    x.terminate();
    nanoui.App.after(every_ms, x, look);
}

fn look(ctx: ?*anyopaque) callconv(.c) void {
    const x: *Exit = @ptrCast(@alignCast(ctx));
    if (x.ended()) |term| {
        if (x.done) |d| d.func(d.ctx, term);
        return mem.destroy(x);
    }
    x.looks +|= 1;
    if (!windows and x.stopping and x.looks == kill_after) if (x.child.id) |id| {
        _ = std.c.kill(id, .KILL);
    };
    // One left running a long while (its output closed) is looked at less.
    nanoui.App.after(if (x.looks > 40) 250 else every_ms, x, look);
}
