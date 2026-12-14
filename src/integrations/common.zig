const std = @import("std");
const nanoui = @import("nanoui");
const objc = nanoui.objc;
pub const types = @import("types.zig");
pub const Value = std.json.Value;
pub const mac = @import("builtin").os.tag == .macos;
pub fn get(v: Value, key: []const u8) Value {
    return if (v == .object) v.object.get(key) orelse .null else .null;
}
pub fn str(v: Value) []const u8 {
    return if (v == .string) v.string else "";
}
pub fn text(v: Value, key: []const u8) []const u8 {
    return str(get(v, key));
}
pub fn num(v: Value) i64 {
    return switch (v) {
        .integer => v.integer,
        .float => if (std.math.isFinite(v.float) and v.float >= -9223372036854775808.0 and v.float < 9223372036854775808.0) @intFromFloat(v.float) else 0,
        else => 0,
    };
}
pub fn array(v: Value) []const Value {
    return if (v == .array) v.array.items else &.{};
}
pub fn parse(a: std.mem.Allocator, bytes: []const u8) !Value {
    return std.json.parseFromSliceLeaky(Value, a, bytes, .{ .allocate = .alloc_always });
}
pub fn json(a: std.mem.Allocator, value: anytype) ![]const u8 {
    return std.json.Stringify.valueAlloc(a, value, .{});
}
pub fn escaped(a: std.mem.Allocator, value: []const u8) ![]const u8 {
    var w: std.Io.Writer.Allocating = .init(a);
    @import("../results.zig").escape(&w.writer, value);
    return try w.toOwnedSlice();
}
pub fn matches(query: []const u8, value: []const u8) bool {
    return query.len == 0 or @import("../search.zig").score(query, value) != null;
}
pub fn secret(a: std.mem.Allocator, provider: types.Provider, key: []const u8) []const u8 {
    // Keep the legacy service prefix so existing Keychain credentials stay readable across the rename.
    const service = std.fmt.allocPrint(a, "nanolight.native.{s}", .{@tagName(provider)}) catch return "";
    return @import("../keychain.zig").get(a, service, key) orelse "";
}
pub fn save(provider: types.Provider, key: []const u8, value: []const u8) bool {
    var buf: [96]u8 = undefined;
    const service = std.fmt.bufPrint(&buf, "nanolight.native.{s}", .{@tagName(provider)}) catch return false;
    if (value.len == 0) {
        return @import("../keychain.zig").removeChecked(service, key);
    }
    return @import("../keychain.zig").set(service, key, value);
}
pub fn string(a: std.mem.Allocator, o: ?objc.Object) ![]const u8 {
    return a.dupe(u8, objc.fromNSString(o));
}
pub fn dict(keys: []const objc.Object, values: []const objc.Object) objc.Object {
    return objc.msg(objc.Object, objc.class("NSDictionary"), "dictionaryWithObjects:forKeys:count:", .{ values.ptr, keys.ptr, @as(objc.NSUInteger, keys.len) });
}
pub fn httpsBase(value: []const u8) bool {
    if (!std.mem.startsWith(u8, value, "https://") or value.len < 9) return false;
    for (value[8..]) |ch| if (ch <= 0x20 or ch == '@' or ch == '?' or ch == '#' or ch == '\\') return false;
    const uri = std.Uri.parse(value) catch return false;
    const host = uri.host orelse return false;
    if (host.isEmpty()) return false;
    return true;
}
pub const request = @import("http.zig").request;
pub const Response = @import("http.zig").Response;
pub fn checked(a: std.mem.Allocator, url: []const u8, method: []const u8, body: []const u8, headers: []const nanoui.http.Header) !Value {
    const r = try request(a, url, method, body, headers);
    if (r.status == 401) return error.AuthenticationRequired;
    if (r.status == 403) return error.PermissionOrRateLimit;
    if (r.status == 429) return error.RateLimited;
    if (r.status < 200 or r.status >= 300) return error.ServiceRejectedRequest;
    if (r.bytes.len == 0) return .null;
    return parse(a, r.bytes);
}
pub fn problem(err: anyerror) []const u8 {
    return switch (err) {
        error.AuthenticationRequired => "Open Configure and enter your account credentials.",
        error.PermissionOrRateLimit => "The service denied access or its rate limit was reached. Check token permissions and try later.",
        error.RateLimited => "The service is rate limited. Try again later.",
        error.AutomationDenied => "Allow Keyspark in System Settings > Privacy & Security > Automation, then try again.",
        error.RemindersDenied => "Allow Keyspark in System Settings > Privacy & Security > Reminders, then try again.",
        error.MessagesAccessDenied => "Allow Keyspark Full Disk Access in System Settings > Privacy & Security, then reopen Keyspark.",
        error.PlatformNotSupported => "This integration uses macOS APIs and is available on a Mac.",
        error.NetworkUnavailable => "The service could not be reached. Check your connection and server address.",
        error.InvalidServer => "Enter an HTTPS server address without a query or embedded credentials.",
        error.InvalidPassword, error.AuthenticationFailed => "The vault could not be unlocked. Check the master password and account details.",
        error.UnsupportedEncryption => "This vault uses an encryption format that this build cannot decrypt.",
        else => @errorName(err),
    };
}
