//! Syncing settings (settings.zig) between a person's computers through a
//! sync server of their own (server/keyspark_sync.py). Optional: nothing
//! leaves the computer until a server's address is typed in Settings and
//! the sign-in is approved there; signing out stops it.
//!
//! Sign-in is a device flow: the server gives a code and an approval page
//! on itself, the browser opens it, the server's password lets this
//! computer in, and the key it gives is kept in the Keychain (keychain.zig).
//! The record is one, `settings`, in the server's `nanolight` collection.
//! It is pulled at launch, after signing in, and when the panel opens if
//! the last pull is five minutes old. A change here is never sent blind:
//! two seconds after it, the record is pulled, merged with this computer's
//! and written back only if it is still the version that was merged
//! (`base_version`); if another computer wrote in between, the server says
//! so (409) and it is pulled and merged again.
const std = @import("std");
const nanoui = @import("nanoui");
const settings = @import("settings.zig");
const keychain = @import("keychain.zig");
const prefs = @import("prefs.zig");
const Settings = settings.Settings;

const service = "com.enzimo.keyspark";
const key_account = "sync";
/// Where versions before the sync server kept their Codegraff key: taken
/// out of the Keychain at launch.
const legacy_key_account = "codegraff";
const legacy_email_key = prefs.legacy_account_email;
/// The server's address, as typed in Settings ("https://sync.example.com").
pub const server_key = prefs.sync_server;
const name_key = prefs.account_name;
/// Set once this computer has synced with the server: from then on its own
/// later choices win.
const synced_key = prefs.account_synced;
const records_path = "/v1/sync/nanolight";
const pull_every_s = 5 * 60;
const push_after_ms = 2000;
/// Times a write is retried after another computer wrote first.
const max_conflicts = 3;

pub const Hooks = struct {
    ctx: *anyopaque,
    /// This computer's settings now (allocated with `arena`).
    snapshot: *const fn (ctx: *anyopaque, arena: std.mem.Allocator) Settings,
    /// The server's settings merged with this computer's: take them.
    apply: *const fn (ctx: *anyopaque, s: Settings) void,
    /// Signed in or out, waiting on the browser, or a problem: Settings
    /// and the menu change.
    changed: *const fn (ctx: *anyopaque) void,
};

pub const State = enum { signed_out, starting, waiting, signed_in };

/// A server's address as typed, made plain: "sync.example.com" is taken as
/// https, a trailing slash is dropped. Null when it isn't an address.
pub fn normalize(buf: []u8, typed: []const u8) ?[]const u8 {
    var t = std.mem.trim(u8, typed, " \t\r\n");
    const scheme: []const u8 = if (std.mem.startsWith(u8, t, "https://")) "https://" else if (std.mem.startsWith(u8, t, "http://")) "http://" else "";
    if (scheme.len == 0 and std.mem.indexOf(u8, t, "://") != null) return null;
    var host = t[scheme.len..];
    while (host.len > 0 and host[host.len - 1] == '/') host = host[0 .. host.len - 1];
    if (host.len == 0 or host[0] == '/' or host[0] == ':') return null;
    const out = std.fmt.bufPrint(buf, "{s}{s}", .{ if (scheme.len > 0) scheme else "https://", host }) catch return null;
    for (host) |ch| if (ch <= ' ' or ch == '"' or ch == '\\' or ch == '?' or ch == '#' or ch >= 0x7f) return null;
    return out;
}

pub const Account = struct {
    gpa: std.mem.Allocator,
    kv: nanoui.kv.Store,
    hooks: Hooks,
    state: State = .signed_out,
    key: ?[]u8 = null,
    base_buf: [256]u8 = undefined,
    base_len: usize = 0,
    name_buf: [128]u8 = undefined,
    name_len: usize = 0,
    /// What went wrong last, for Settings to say ("" when all is well).
    note_buf: [160]u8 = undefined,
    note_len: usize = 0,
    device_code: [64]u8 = undefined,
    /// The code the approval page shows, for Settings to show beside it.
    user_code_buf: [16]u8 = undefined,
    user_code_len: usize = 0,
    interval_ms: u64 = 3000,
    deadline: i64 = 0,
    last_pull: i64 = 0,
    pulling: bool = false,
    /// A change came while a pull was on its way: pull again after it.
    again: bool = false,
    conflicts: u8 = 0,
    pushes_waiting: u32 = 0,
    /// Each sign-in and sign-out starts a new session: answers and timers
    /// from an older one are dropped, not applied to this one.
    session: u32 = 0,

    pub fn base(a: *const Account) []const u8 {
        return a.base_buf[0..a.base_len];
    }

    /// What the server calls itself, else its address.
    pub fn name(a: *const Account) []const u8 {
        return if (a.name_len > 0) a.name_buf[0..a.name_len] else a.base();
    }

    pub fn note(a: *const Account) []const u8 {
        return a.note_buf[0..a.note_len];
    }

    pub fn userCode(a: *const Account) []const u8 {
        return a.user_code_buf[0..a.user_code_len];
    }

    /// At launch: the server's address, and signed in already if a key is
    /// kept, and then synced.
    pub fn load(a: *Account) void {
        // The key versions before this one kept for Codegraff goes; so does
        // "synced", so the first sync with a server takes its choices.
        if (keychain.get(a.gpa, service, legacy_key_account)) |old| {
            a.gpa.free(old);
            keychain.remove(service, legacy_key_account);
            a.kv.remove(synced_key);
        }
        a.kv.remove(legacy_email_key);
        if (a.kv.get(a.gpa, server_key) catch null) |s| {
            defer a.gpa.free(s);
            a.setBase(s);
        }
        if (a.base_len == 0) return;
        a.key = keychain.get(a.gpa, service, key_account) orelse return;
        if (a.kv.get(a.gpa, name_key) catch null) |n| {
            defer a.gpa.free(n);
            a.setName(n);
        }
        a.state = .signed_in;
        a.pull();
    }

    fn setBase(a: *Account, typed: []const u8) void {
        var buf: [256]u8 = undefined;
        const b = normalize(&buf, typed) orelse "";
        a.base_len = @min(b.len, a.base_buf.len);
        @memcpy(a.base_buf[0..a.base_len], b[0..a.base_len]);
    }

    fn setName(a: *Account, n: []const u8) void {
        a.name_len = @min(n.len, a.name_buf.len);
        @memcpy(a.name_buf[0..a.name_len], n[0..a.name_len]);
    }

    fn say(a: *Account, comptime fmt: []const u8, args: anytype) void {
        const s = std.fmt.bufPrint(&a.note_buf, fmt, args) catch a.note_buf[0..];
        a.note_len = s.len;
        std.log.warn("keyspark sync: {s}", .{s});
        a.hooks.changed(a.hooks.ctx);
    }

    fn clearNote(a: *Account) void {
        if (a.note_len == 0) return;
        a.note_len = 0;
        a.hooks.changed(a.hooks.ctx);
    }

    /// The server's address changed in Settings: kept, and any sign-in to
    /// the old one ended. False when it isn't an address.
    pub fn setServer(a: *Account, typed: []const u8) bool {
        var buf: [256]u8 = undefined;
        const b = normalize(&buf, typed) orelse {
            a.say("“{s}” isn't a server address", .{typed[0..@min(typed.len, 60)]});
            return false;
        };
        if (std.mem.eql(u8, b, a.base())) return true;
        if (a.state != .signed_out) a.signOut();
        a.setBase(b);
        a.kv.set(server_key, b) catch {};
        a.clearNote();
        return true;
    }

    fn url(a: *const Account, buf: []u8, path: []const u8) []const u8 {
        return std.fmt.bufPrint(buf, "{s}{s}", .{ a.base(), path }) catch "";
    }

    fn bearer(a: *const Account, buf: []u8) []const u8 {
        return std.fmt.bufPrint(buf, "Bearer {s}", .{a.key orelse ""}) catch "";
    }

    /// An answer for the session that asked, else dropped.
    const Call = struct {
        a: *Account,
        session: u32,
        then: *const fn (a: *Account, r: nanoui.http.Response) void,

        fn done(c: *Call, r: nanoui.http.Response) void {
            const a = c.a;
            const then = c.then;
            const current = c.session == a.session;
            a.gpa.destroy(c);
            if (current) then(a, r);
        }
    };

    fn request(a: *Account, req: nanoui.http.Request, then: *const fn (a: *Account, r: nanoui.http.Response) void) void {
        const c = a.gpa.create(Call) catch return then(a, .{ .status = 0, .body = "", .err = "out of memory" });
        c.* = .{ .a = a, .session = a.session, .then = then };
        nanoui.http.fetch(a.gpa, req, c, Call.done);
    }

    /// A timer for the session that set it, else dropped.
    const Tick = struct {
        a: *Account,
        session: u32,

        fn fire(ctx: ?*anyopaque) callconv(.c) void {
            const t: *Tick = @ptrCast(@alignCast(ctx.?));
            const a = t.a;
            const current = t.session == a.session;
            a.gpa.destroy(t);
            if (current) a.poll();
        }
    };

    // ----- signing in -----

    pub fn signIn(a: *Account) void {
        if (a.state != .signed_out) return;
        if (a.base_len == 0) return a.say("Type your sync server's address first", .{});
        a.session +%= 1;
        a.state = .starting;
        a.note_len = 0;
        a.hooks.changed(a.hooks.ctx);
        var u: [320]u8 = undefined;
        a.request(.{
            .url = a.url(&u, "/v1/device/start"),
            .method = "POST",
            .headers = &.{.{ .name = "Content-Type", .value = "application/json" }},
            .body = "{\"device_label\":\"Keyspark\"}",
            .timeout = 15,
        }, started);
    }

    fn started(a: *Account, r: nanoui.http.Response) void {
        if (a.state != .starting) return;
        if (r.status != 200) return a.failed("sign-in", r);
        var arena: std.heap.ArenaAllocator = .init(a.gpa);
        defer arena.deinit();
        const Start = struct { device_code: []const u8, user_code: []const u8 = "", verification_uri_complete: []const u8, interval: u32 = 3, expires_in: u32 = 600 };
        const st = std.json.parseFromSliceLeaky(Start, arena.allocator(), r.body, .{ .ignore_unknown_fields = true }) catch
            return a.fail("The server's answer wasn't a sign-in; is that Keyspark's sync server?");
        // The approval page must be the server's own: a link elsewhere
        // isn't opened.
        var page_prefix: [320]u8 = undefined;
        const own = std.fmt.bufPrint(&page_prefix, "{s}/", .{a.base()}) catch return a.fail("The server's address is too long");
        if (st.device_code.len != a.device_code.len or !std.mem.startsWith(u8, st.verification_uri_complete, own))
            return a.fail("The server's sign-in link isn't on the server; check its --public-url");
        @memcpy(&a.device_code, st.device_code);
        a.user_code_len = @min(st.user_code.len, a.user_code_buf.len);
        @memcpy(a.user_code_buf[0..a.user_code_len], st.user_code[0..a.user_code_len]);
        a.interval_ms = @as(u64, std.math.clamp(st.interval, 2, 30)) * 1000;
        a.deadline = now() + st.expires_in;
        a.state = .waiting;
        _ = nanoui.shell.openUrl(st.verification_uri_complete);
        a.hooks.changed(a.hooks.ctx);
        a.pollLater();
    }

    fn pollLater(a: *Account) void {
        const t = a.gpa.create(Tick) catch return a.fail("Out of memory");
        t.* = .{ .a = a, .session = a.session };
        nanoui.App.after(a.interval_ms, t, Tick.fire);
    }

    fn fail(a: *Account, why: []const u8) void {
        a.state = .signed_out;
        a.session +%= 1;
        a.say("{s}", .{why});
    }

    /// No answer, or one that isn't a success: said, with what the server said.
    fn failed(a: *Account, what: []const u8, r: nanoui.http.Response) void {
        var buf: [160]u8 = undefined;
        const why = if (r.status == 0)
            std.fmt.bufPrint(&buf, "Couldn't reach the server for {s} ({s})", .{ what, r.err }) catch "Couldn't reach the server"
        else
            std.fmt.bufPrint(&buf, "The server refused {s} (HTTP {d})", .{ what, r.status }) catch "The server refused";
        if (a.state == .signed_in) a.say("{s}", .{why}) else a.fail(why);
    }

    fn poll(a: *Account) void {
        if (a.state != .waiting) return;
        if (now() > a.deadline) return a.fail("The sign-in wasn't approved in time");
        var u: [320]u8 = undefined;
        var body: [128]u8 = undefined;
        a.request(.{
            .url = a.url(&u, "/v1/device/poll"),
            .method = "POST",
            .headers = &.{.{ .name = "Content-Type", .value = "application/json" }},
            .body = std.fmt.bufPrint(&body, "{{\"device_code\":\"{s}\"}}", .{a.device_code}) catch return a.fail("Sign-in failed"),
            .timeout = 15,
        }, polled);
    }

    fn polled(a: *Account, r: nanoui.http.Response) void {
        if (a.state != .waiting) return;
        // Offline for a moment, or the server busy: ask again.
        if (r.status == 0 or r.status == 429 or r.status >= 500) return a.pollLater();
        if (r.status != 200) return a.failed("sign-in", r);
        var arena: std.heap.ArenaAllocator = .init(a.gpa);
        defer arena.deinit();
        const Poll = struct { status: []const u8 = "", api_key: ?[]const u8 = null, name: ?[]const u8 = null };
        const p = std.json.parseFromSliceLeaky(Poll, arena.allocator(), r.body, .{ .ignore_unknown_fields = true }) catch Poll{};
        if (std.mem.eql(u8, p.status, "pending")) return a.pollLater();
        if (std.mem.eql(u8, p.status, "denied")) return a.fail("The sign-in was denied on the server");
        if (std.mem.eql(u8, p.status, "expired")) return a.fail("The sign-in expired; choose Connect again");
        const key = p.api_key orelse return a.fail("The server's answer had no key");
        if (!std.mem.eql(u8, p.status, "ok")) return a.fail("The server's answer had no key");
        if (!keychain.set(service, key_account, key)) return a.fail("The key couldn't be kept in the Keychain");
        a.key = a.gpa.dupe(u8, key) catch return a.fail("Out of memory");
        if (p.name) |n| {
            a.setName(n);
            a.kv.set(name_key, n) catch {};
        }
        // A server of one's own is a new account: its record comes first.
        a.kv.remove(synced_key);
        a.state = .signed_in;
        a.note_len = 0;
        a.hooks.changed(a.hooks.ctx);
        a.pull();
    }

    /// Signs out: the key is revoked and forgotten; this computer's
    /// settings stay. While waiting on the browser, stops waiting.
    pub fn signOut(a: *Account) void {
        if (a.key) |k| {
            var u: [320]u8 = undefined;
            var auth: [256]u8 = undefined;
            // Fire and forget: the answer belongs to no session.
            nanoui.http.fetch(a.gpa, .{
                .url = a.url(&u, "/v1/keys/revoke"),
                .method = "POST",
                .headers = &.{.{ .name = "Authorization", .value = a.bearer(&auth) }},
                .timeout = 15,
            }, a, revoked);
            a.gpa.free(k);
            a.key = null;
        }
        a.note_len = 0;
        a.forget();
    }

    fn revoked(_: *Account, _: nanoui.http.Response) void {}

    fn forget(a: *Account) void {
        if (a.key) |k| a.gpa.free(k);
        a.key = null;
        a.session +%= 1;
        keychain.remove(service, key_account);
        a.kv.remove(name_key);
        a.kv.remove(synced_key);
        a.name_len = 0;
        a.user_code_len = 0;
        a.pulling = false;
        a.again = false;
        a.state = .signed_out;
        a.hooks.changed(a.hooks.ctx);
    }

    // ----- syncing -----

    /// When the panel opens: the server's record, if the last look is old.
    pub fn maybePull(a: *Account) void {
        if (a.state == .signed_in and now() - a.last_pull > pull_every_s) a.pull();
    }

    pub fn pull(a: *Account) void {
        if (a.state != .signed_in) return;
        if (a.pulling) {
            a.again = true;
            return;
        }
        a.pulling = true;
        a.last_pull = now();
        var u: [320]u8 = undefined;
        var auth: [256]u8 = undefined;
        a.request(.{
            .url = a.url(&u, records_path),
            .headers = &.{.{ .name = "Authorization", .value = a.bearer(&auth) }},
            .timeout = 15,
        }, pulled);
    }

    fn pulled(a: *Account, r: nanoui.http.Response) void {
        a.pulling = false;
        if (a.state != .signed_in) return;
        defer if (a.again and a.state == .signed_in) {
            a.again = false;
            a.pull();
        };
        // The key was revoked (signed out elsewhere, or on the server).
        if (r.status == 401 or r.status == 403) {
            a.forget();
            return a.say("The server signed this computer out", .{});
        }
        if (r.status != 200) return a.failed("syncing", r);
        var arena: std.heap.ArenaAllocator = .init(a.gpa);
        defer arena.deinit();
        const al = arena.allocator();
        const here = a.hooks.snapshot(a.hooks.ctx, al);
        const p = plan(al, r.body, here, !a.kv.has(synced_key), now());
        if (p.problem) |why| return a.say("{s}", .{why});
        if (p.apply) |merged| {
            a.hooks.apply(a.hooks.ctx, merged);
            a.kv.set(synced_key, "1") catch {};
        }
        if (p.send) |out| return a.send(out, p.version);
        a.conflicts = 0;
        a.clearNote();
    }

    /// This computer's settings changed: once changes pause, the record is
    /// pulled and merged, then written back (never sent blind).
    pub fn changed(a: *Account) void {
        if (a.state != .signed_in) return;
        a.pushes_waiting += 1;
        nanoui.App.after(push_after_ms, a, struct {
            fn f(ctx: ?*anyopaque) callconv(.c) void {
                const acc: *Account = @ptrCast(@alignCast(ctx.?));
                acc.pushes_waiting -= 1;
                if (acc.pushes_waiting > 0) return;
                acc.pull();
            }
        }.f);
    }

    /// Writes `s` over the record at `version` (0: there is none yet).
    fn send(a: *Account, s: Settings, version: u64) void {
        var arena: std.heap.ArenaAllocator = .init(a.gpa);
        defer arena.deinit();
        const al = arena.allocator();
        const rec = settings.encode(al, s) catch return;
        const Push = struct { records: []const struct { id: []const u8, body: []const u8, base_version: u64 } };
        const body = std.json.Stringify.valueAlloc(al, Push{ .records = &.{.{ .id = "settings", .body = rec, .base_version = version }} }, .{}) catch return;
        var u: [320]u8 = undefined;
        var auth: [256]u8 = undefined;
        a.pulling = true;
        a.request(.{
            .url = a.url(&u, records_path),
            .method = "POST",
            .headers = &.{ .{ .name = "Authorization", .value = a.bearer(&auth) }, .{ .name = "Content-Type", .value = "application/json" } },
            .body = body,
            .timeout = 15,
        }, sent);
    }

    fn sent(a: *Account, r: nanoui.http.Response) void {
        a.pulling = false;
        if (a.state != .signed_in) return;
        switch (r.status) {
            200 => {
                a.kv.set(synced_key, "1") catch {};
                a.conflicts = 0;
                a.clearNote();
                if (a.again) {
                    a.again = false;
                    a.pull();
                }
            },
            // Another computer wrote first: theirs merged with this one's.
            409 => {
                a.conflicts += 1;
                if (a.conflicts > max_conflicts) {
                    a.conflicts = 0;
                    return a.say("Other computers keep changing the settings; will try again later", .{});
                }
                a.again = false;
                a.pull();
            },
            401, 403 => {
                a.forget();
                a.say("The server signed this computer out", .{});
            },
            else => a.failed("syncing", r),
        }
    }
};

/// What a pull leads to: settings to take, a record to write back (at
/// `version`, the one merged), or a problem to say and nothing else.
pub const Plan = struct {
    apply: ?Settings = null,
    send: ?Settings = null,
    version: u64 = 0,
    problem: ?[]const u8 = null,
};

/// The server's answer to a pull (`body`), with this computer's settings
/// (`here`): `first` when it hasn't synced with this server yet, `now_s`
/// the time.
pub fn plan(al: std.mem.Allocator, body: []const u8, here: Settings, first: bool, now_s: i64) Plan {
    const Rec = struct { id: []const u8, body: ?[]const u8 = null, version: u64 = 0, deleted: bool = false };
    const Page = struct { records: []const Rec = &.{} };
    const page = std.json.parseFromSliceLeaky(Page, al, body, .{ .ignore_unknown_fields = true }) catch
        return .{ .problem = "The server's answer wasn't records; is that Keyspark's sync server?" };
    var version: u64 = 0;
    var remote: ?Settings = null;
    for (page.records) |rec| if (std.mem.eql(u8, rec.id, "settings")) {
        version = rec.version;
        if (rec.deleted) continue;
        const text = rec.body orelse continue;
        // One this version can't read (a newer Nanolight's) is left as it
        // is: never overwritten with less than it holds.
        remote = settings.decode(al, text) orelse
            return .{ .problem = "The server's settings are from a newer Keyspark; update this one to sync" };
    };
    const stored = remote orelse return .{ .send = here, .version = version };
    // A computer whose clock runs ahead can't pin its choices: no change
    // is later than a few minutes from now (and the record is mended).
    var theirs = stored;
    theirs.at = @min(theirs.at, now_s + 5 * 60);
    const merged = settings.merge(al, here, theirs, first) catch return .{ .problem = "Out of memory" };
    return .{ .apply = merged, .send = if (settings.same(merged, stored)) null else merged, .version = version };
}

extern "c" fn time(t: ?*i64) i64;

/// Unix seconds.
pub fn now() i64 {
    return time(null);
}

test "a server's address, as typed" {
    const t = std.testing;
    var buf: [256]u8 = undefined;
    try t.expectEqualStrings("https://sync.example.com", normalize(&buf, " sync.example.com/ ").?);
    try t.expectEqualStrings("http://192.168.1.5:8787", normalize(&buf, "http://192.168.1.5:8787").?);
    try t.expectEqualStrings("https://h.example/sync", normalize(&buf, "https://h.example/sync/").?);
    try t.expect(normalize(&buf, "") == null);
    try t.expect(normalize(&buf, "https://") == null);
    try t.expect(normalize(&buf, "ftp://x") == null);
    try t.expect(normalize(&buf, "a b") == null);
    try t.expect(normalize(&buf, "x.com/?q=1") == null);
}

test "a pull: written when the server has none, merged, never overwriting what it can't read" {
    const t = std.testing;
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const al = arena.allocator();
    const here: Settings = .{ .hotkey = "cmd_space", .suggest = true, .at = 100, .launches = &.{.{ .name = "Safari", .count = 3 }} };
    // Nothing there yet: this computer's, from version 0.
    const empty = plan(al, "{\"records\":[]}", here, true, 1000);
    try t.expect(empty.apply == null and empty.problem == null);
    try t.expectEqual(@as(u64, 0), empty.version);
    try t.expect(settings.same(empty.send.?, here));
    // A deleted record: written over at its version.
    const gone = plan(al, "{\"records\":[{\"id\":\"settings\",\"version\":4,\"deleted\":true}]}", here, false, 1000);
    try t.expectEqual(@as(u64, 4), gone.version);
    try t.expect(gone.send != null);
    // A newer Nanolight's record: left alone, and said.
    const newer = plan(al, "{\"records\":[{\"id\":\"settings\",\"version\":2,\"body\":\"{\\\"v\\\":2}\"}]}", here, false, 1000);
    try t.expect(newer.send == null and newer.apply == null and newer.problem != null);
    // Not records at all.
    try t.expect(plan(al, "<html>", here, false, 1000).problem != null);

    const there: Settings = .{ .hotkey = "opt_space", .suggest = false, .at = 200, .launches = &.{.{ .name = "Mail", .count = 2 }} };
    const body = try std.json.Stringify.valueAlloc(al, .{ .records = &.{.{ .id = "settings", .version = 7, .body = try settings.encode(al, there) }} }, .{});
    // The server's later choice is taken; this computer's counts go back.
    const m = plan(al, body, here, false, 1000);
    try t.expectEqualStrings("opt_space", m.apply.?.hotkey);
    try t.expectEqual(@as(usize, 2), m.apply.?.launches.len);
    try t.expectEqual(@as(u64, 7), m.version);
    try t.expect(m.send != null);
    // Already the same: nothing to write.
    const same_body = try std.json.Stringify.valueAlloc(al, .{ .records = &.{.{ .id = "settings", .version = 8, .body = try settings.encode(al, m.apply.?) }} }, .{});
    const quiet = plan(al, same_body, m.apply.?, false, 1000);
    try t.expect(quiet.send == null and quiet.apply != null);
    // This computer changed last, but a first sync takes the server's.
    const later: Settings = .{ .hotkey = "ctrl_space", .suggest = true, .at = 300 };
    try t.expectEqualStrings("ctrl_space", plan(al, body, later, false, 1000).apply.?.hotkey);
    try t.expectEqualStrings("opt_space", plan(al, body, later, true, 1000).apply.?.hotkey);
    // A record from a clock far ahead can't pin its choice; it is mended.
    const ahead: Settings = .{ .hotkey = "opt_space", .suggest = true, .at = 9_000_000_000 };
    const ahead_body = try std.json.Stringify.valueAlloc(al, .{ .records = &.{.{ .id = "settings", .version = 3, .body = try settings.encode(al, ahead) }} }, .{});
    const clamped = plan(al, ahead_body, here, false, 1000);
    try t.expectEqual(@as(i64, 1300), clamped.apply.?.at);
    try t.expect(clamped.send != null);
}
