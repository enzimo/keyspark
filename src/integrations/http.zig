//! Ephemeral, bounded system HTTP. Credentials are never redirected and
//! response bodies are accumulated under a hard limit, off the UI thread.
const std = @import("std");
const nanoui = @import("nanoui");
const objc = nanoui.objc;
const mem = std.heap.smp_allocator;
const secure = @import("types.zig").secure_allocator;
pub threadlocal var cancellation: ?*const std.atomic.Value(bool) = null;
extern "c" fn objc_setAssociatedObject(objc.Object, *const u8, ?objc.Object, usize) void;
extern "c" fn objc_getAssociatedObject(objc.Object, *const u8) ?objc.Object;
var association: u8 = 0;
pub fn prepare() void {
    if (@import("builtin").os.tag != .macos) return;
    _ = objc.defineClass(.{ .name = "NanolightNativeHTTP", .methods = &.{
        .{ .name = "URLSession:dataTask:didReceiveData:", .imp = &received, .types = "v@:@@@" },
        .{ .name = "URLSession:task:didCompleteWithError:", .imp = &completed, .types = "v@:@@@" },
        .{ .name = "URLSession:task:willPerformHTTPRedirection:newRequest:completionHandler:", .imp = &redirect, .types = "v@:@@@@@" },
    } });
}
const Pending = struct {
    refs: std.atomic.Value(u8) = .init(2),
    event: std.Io.Event = .unset,
    bytes: std.ArrayList(u8) = .empty,
    status: u16 = 0,
    too_large: bool = false,
    failed: bool = false,
    fn release(p: *Pending) void {
        if (p.refs.fetchSub(1, .acq_rel) == 1) {
            p.bytes.deinit(secure);
            mem.destroy(p);
        }
    }
};
fn io() std.Io {
    return std.Io.Threaded.global_single_threaded.io();
}
fn state(delegate: objc.Object) *Pending {
    const n = objc_getAssociatedObject(delegate, &association).?;
    return @ptrFromInt(objc.msg(usize, n, "unsignedLongLongValue", .{}));
}
fn received(delegate: objc.Object, _: objc.SEL, _: objc.Object, task: objc.Object, data: objc.Object) callconv(.c) void {
    const p = state(delegate);
    if (p.too_large) return;
    const n = objc.msg(objc.NSUInteger, data, "length", .{});
    if (n > 32 * 1024 * 1024 - p.bytes.items.len) {
        p.too_large = true;
        objc.msg(void, task, "cancel", .{});
        return;
    }
    const bytes = objc.msg(?[*]const u8, data, "bytes", .{}) orelse return;
    p.bytes.appendSlice(secure, bytes[0..n]) catch {
        p.failed = true;
        objc.msg(void, task, "cancel", .{});
    };
}
fn completed(delegate: objc.Object, _: objc.SEL, _: objc.Object, task: objc.Object, err: ?objc.Object) callconv(.c) void {
    const p = state(delegate);
    p.failed = p.failed or err != null;
    if (objc.msg(?objc.Object, task, "response", .{})) |response| p.status = @intCast(std.math.clamp(objc.msg(objc.NSInteger, response, "statusCode", .{}), 0, 999));
    p.event.set(io());
    p.release();
}
fn redirect(_: objc.Object, _: objc.SEL, _: objc.Object, _: objc.Object, _: objc.Object, _: objc.Object, block: *anyopaque) callconv(.c) void {
    // APIs use canonical URLs. Reject every redirect rather than forward
    // an Authorization header or a POST containing account credentials.
    const B = extern struct { isa: *anyopaque, flags: i32, reserved: i32, invoke: *const fn (*anyopaque, ?objc.Object) callconv(.c) void };
    const b: *B = @ptrCast(@alignCast(block));
    b.invoke(block, null);
}
pub const Response = struct { status: u16, bytes: []const u8 };
pub fn request(a: std.mem.Allocator, url: []const u8, method: []const u8, body: []const u8, headers: []const nanoui.http.Header) !Response {
    if (@import("builtin").os.tag != .macos) return error.PlatformNotSupported;
    if (!std.mem.startsWith(u8, url, "https://")) return error.InvalidServer;
    const pool = objc.Pool.push();
    defer pool.pop();
    const u = objc.msg(?objc.Object, objc.class("NSURL"), "URLWithString:", .{objc.nsString(url)}) orelse return error.InvalidServer;
    const req = objc.msg(objc.Object, objc.class("NSMutableURLRequest"), "requestWithURL:", .{u});
    objc.msg(void, req, "setHTTPMethod:", .{objc.nsString(method)});
    objc.msg(void, req, "setTimeoutInterval:", .{@as(f64, 15)});
    objc.msg(void, req, "setValue:forHTTPHeaderField:", .{ objc.nsString("Nanolight/native (https://github.com/justrach/nanolight)"), objc.nsString("User-Agent") });
    for (headers) |h| {
        if (std.mem.indexOfAny(u8, h.value, "\r\n") != null) return error.InvalidCredential;
        objc.msg(void, req, "setValue:forHTTPHeaderField:", .{ objc.nsString(h.value), objc.nsString(h.name) });
    }
    if (body.len > 0) objc.msg(void, req, "setHTTPBody:", .{objc.msg(objc.Object, objc.class("NSData"), "dataWithBytes:length:", .{ body.ptr, @as(objc.NSUInteger, body.len) })});
    const p = try mem.create(Pending);
    p.* = .{};
    defer p.release();
    const delegate = objc.msg(objc.Object, objc.class("NanolightNativeHTTP"), "new", .{});
    defer objc.release(delegate);
    const pointer = objc.msg(objc.Object, objc.class("NSNumber"), "numberWithUnsignedLongLong:", .{@intFromPtr(p)});
    objc_setAssociatedObject(delegate, &association, pointer, 1);
    const config = objc.msg(objc.Object, objc.class("NSURLSessionConfiguration"), "ephemeralSessionConfiguration", .{});
    objc.msg(void, config, "setURLCache:", .{@as(?objc.Object, null)});
    objc.msg(void, config, "setHTTPCookieStorage:", .{@as(?objc.Object, null)});
    objc.msg(void, config, "setTimeoutIntervalForResource:", .{@as(f64, 20)});
    const session = objc.msg(objc.Object, objc.class("NSURLSession"), "sessionWithConfiguration:delegate:delegateQueue:", .{ config, delegate, @as(?objc.Object, null) });
    defer objc.msg(void, session, "finishTasksAndInvalidate", .{});
    const task = objc.msg(objc.Object, session, "dataTaskWithRequest:", .{req});
    objc.msg(void, task, "resume", .{});
    var waited: usize = 0;
    while (!p.event.isSet()) : (waited += 1) {
        if (cancellation) |cancel| if (cancel.load(.acquire)) {
            objc.msg(void, task, "cancel", .{});
            return error.Cancelled;
        };
        if (waited > 110) {
            objc.msg(void, task, "cancel", .{});
            return error.ServiceTimedOut;
        }
        p.event.waitTimeout(io(), .{ .duration = .{ .raw = .fromMilliseconds(200), .clock = .awake } }) catch |err| if (err != error.Timeout) return err;
    }
    if (p.too_large) return error.ResponseTooLarge;
    if (p.failed) return error.NetworkUnavailable;
    return .{ .status = p.status, .bytes = try a.dupe(u8, p.bytes.items) };
}
