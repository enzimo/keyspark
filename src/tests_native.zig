const std = @import("std");
const nanoui = @import("nanoui");
const native = @import("native_commands.zig");
const t = native.types;
const c = @import("integrations/common.zig");
const crypto = @import("integrations/vault_crypto.zig");
const testing = std.testing;
test {
    _ = @import("integrations/apple.zig");
    _ = @import("integrations/reminders.zig");
    _ = crypto;
}
test "native registry contains seven providers and commands are not applications" {
    var kv: nanoui.kv.Memory = .{ .gpa = testing.allocator };
    defer kv.deinit();
    var ix = @import("apps.zig").Index.init(testing.allocator);
    defer ix.deinit();
    native.scan(&ix, kv.store());
    try testing.expectEqual(t.commands.len + 1, ix.apps.items.len);
    for (ix.apps.items) |item| {
        try testing.expectEqual(@import("apps.zig").Kind.command, item.kind);
        try testing.expect(std.mem.startsWith(u8, item.path, "native:"));
    }
    try kv.store().set(@import("prefs.zig").nativeEnabled("github"), "0");
    var disabled = @import("apps.zig").Index.init(testing.allocator);
    defer disabled.deinit();
    native.scan(&disabled, kv.store());
    for (disabled.apps.items) |item| try testing.expect(!std.mem.startsWith(u8, item.path, "native:github:"));
    try testing.expect(native.parseTarget("native:messages:send") != null);
    try testing.expect(native.parseTarget("native:messages:send:again") == null);
}
test "Bitwarden decrypts independently encrypted personal and organization vaults" {
    if (!c.mac) return error.SkipZigTest;
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const fixture = try c.parse(a, @embedFile("testdata/native-vault.json"));
    const wrapping = try crypto.derive(a, c.text(fixture, "password"), " NATIVE@example.INVALID ", c.get(fixture, "kdf"));
    const result = try @import("integrations/bitwarden.zig").decryptSync(a, c.get(fixture, "sync"), wrapping, .{ .provider = .bitwarden });
    try testing.expectEqual(@as(usize, 2), result.items.len);
    try testing.expectEqualStrings("Native personal login", result.items[0].title);
    try testing.expectEqualStrings("test-password-one", result.items[0].password);
    try testing.expectEqualStrings("Native organization login", result.items[1].title);
    try testing.expectEqualStrings("test-password-two", result.items[1].password);
    var wrong = wrapping;
    wrong.bytes[0] ^= 1;
    try testing.expectError(error.InvalidPassword, @import("integrations/bitwarden.zig").decryptSync(a, c.get(fixture, "sync"), wrong, .{ .provider = .bitwarden }));
}
test "Bitwarden supports modern keys and authenticated COSE cipher strings" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const fixture = try c.parse(a, @embedFile("testdata/native-vault.json"));
    const wrapping = try crypto.derive(a, c.text(fixture, "password"), c.text(fixture, "email"), c.get(fixture, "kdf"));
    if (c.mac) {
        const result = try @import("integrations/bitwarden.zig").decryptSync(a, c.get(fixture, "sync_v2"), wrapping, .{ .provider = .bitwarden });
        try testing.expectEqualStrings("Message test vector", result.items[0].password);
    }
    var key: crypto.Key = .{};
    for (&key.bytes, 0..) |*b, i| b.* = @intCast(i);
    const legacy = try crypto.decryptText(a, c.text(fixture, "cose_legacy"), key);
    try testing.expectEqualStrings("native type7 secret", legacy);
    key.len = 32;
    key.algorithm = -70000;
    const sdk = @embedFile("testdata/bitwarden-sdk-cose.txt");
    try testing.expectEqualStrings("Message test vector", try crypto.decryptText(a, sdk, key));
    const raw = try crypto.base64(a, sdk[2..]);
    raw[raw.len - 1] ^= 1;
    const encoded = try a.alloc(u8, std.base64.standard.Encoder.calcSize(raw.len));
    _ = std.base64.standard.Encoder.encode(encoded, raw);
    try testing.expectError(error.AuthenticationFailed, crypto.decrypt(a, try std.fmt.allocPrint(a, "7.{s}", .{encoded}), key));
}
test "Bitwarden KDF parameters are bounded before allocation" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const kdf = try c.parse(a, "{\"kdf\":1,\"kdfIterations\":3,\"kdfMemory\":9999999,\"kdfParallelism\":4}");
    try testing.expectError(error.UnsupportedKdfParameters, crypto.derive(a, "password", "test@example.invalid", kdf));
    const old = try c.parse(a, "{\"kdf\":0,\"kdfIterations\":1000}");
    const modern = try c.parse(a, "{\"salt\":\"test@example.invalid\",\"kdfSettings\":{\"kdfType\":0,\"iterations\":1000}}");
    const expected = try crypto.derive(a, "password", "test@example.invalid", old);
    const actual = try crypto.derive(a, "password", "different@example.invalid", modern);
    try testing.expectEqualSlices(u8, &expected.bytes, &actual.bytes);
}
test "native HTTP rejects unsafe server and header input" {
    try testing.expect(c.httpsBase("https://vault.example.com"));
    try testing.expect(!c.httpsBase("http://vault.example.com"));
    try testing.expect(!c.httpsBase("https://user@vault.example.com"));
    try testing.expect(!c.httpsBase("https://vault.example.com?token=x"));
    if (c.mac) {
        @import("integrations/http.zig").prepare();
        try testing.expectError(error.InvalidCredential, c.request(testing.allocator, "https://example.invalid", "GET", "", &.{.{ .name = "Authorization", .value = "Bearer a\r\nX-Injected: yes" }}));
    }
}
test "Bitwarden API sign-in includes required device identity and escaped credentials" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const body = try @import("integrations/bitwarden.zig").tokenBody(arena.allocator(), "user.test", "a&b+c", "synthetic-device");
    for ([_][]const u8{ "grant_type=client_credentials", "scope=api", "deviceType=7", "deviceIdentifier=synthetic-device", "deviceName=Keyspark", "client_secret=a%26b%2Bc" }) |required| try testing.expect(std.mem.indexOf(u8, body, required) != null);
}
test "Messages searches a synthetic database read-only with bound queries" {
    if (!c.mac) return error.SkipZigTest;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const fixture = @embedFile("testdata/messages.db");
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "chat.db", .data = fixture });
    var root: [4096]u8 = undefined;
    const len = try tmp.dir.realPath(testing.io, &root);
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const path = try std.fs.path.join(a, &.{ root[0..len], "chat.db" });
    const messages = @import("integrations/messages.zig");
    const found = try messages.searchDatabase(a, path, "coffee", .{ .provider = .messages });
    try testing.expectEqual(@as(usize, 1), found.items.len);
    try testing.expectEqualStrings("Bring coffee ☕ tomorrow", found.items[0].body);
    const injection = try messages.searchDatabase(a, path, "' OR 1=1; DROP TABLE message; --", .{ .provider = .messages });
    try testing.expectEqual(@as(usize, 0), injection.items.len);
    const after = try tmp.dir.readFileAlloc(testing.io, "chat.db", a, .limited(1 << 20));
    try testing.expectEqualSlices(u8, fixture, after);
}
test "GIF cache writes complete files and evicts only its own older images" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "unrelated.txt", .data = "keep" });
    var root: [4096]u8 = undefined;
    const len = try tmp.dir.realPath(testing.io, &root);
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var latest: []const u8 = "";
    for (0..12) |i| latest = try @import("integrations/gifs.zig").cacheFile(a, root[0..len], try std.fmt.allocPrint(a, "GIF89a-{d}", .{i}), .{ .provider = .gifs });
    const bytes = try std.Io.Dir.cwd().readFileAlloc(testing.io, latest, a, .limited(100));
    try testing.expectEqualStrings("GIF89a-11", bytes);
    var iterator = tmp.dir.iterate();
    var count: usize = 0;
    while (try iterator.next(testing.io)) |entry| {
        if (std.mem.startsWith(u8, entry.name, "native-gif-")) count += 1;
    }
    try testing.expectEqual(@as(usize, 8), count);
    try testing.expectEqualStrings("keep", try tmp.dir.readFileAlloc(testing.io, "unrelated.txt", a, .limited(100)));
}
test "Messages decodes Foundation attributed-string archives without deserializing objects" {
    if (!c.mac) return error.SkipZigTest;
    const objc = nanoui.objc;
    const pool = objc.Pool.push();
    defer pool.pop();
    var long: [200]u8 = @splat('x');
    for ([_][]const u8{ "Native message ☕", &long }) |text| {
        const attributed = objc.msg(objc.Object, objc.msg(objc.Object, objc.class("NSAttributedString"), "alloc", .{}), "initWithString:", .{objc.nsString(text)});
        defer objc.release(attributed);
        const archive = objc.msg(objc.Object, objc.class("NSArchiver"), "archivedDataWithRootObject:", .{attributed});
        const length = objc.msg(usize, archive, "length", .{});
        const bytes = objc.msg([*]const u8, archive, "bytes", .{})[0..length];
        const decoded = @import("integrations/messages.zig").decodeAttributed(bytes) orelse return error.FailedToDecodeAttributedMessage;
        try testing.expectEqualStrings(text, decoded);
        try testing.expect(@import("integrations/messages.zig").decodeAttributed(bytes[0 .. bytes.len / 2]) == null);
    }
}
test "public native integrations use system HTTP without an interpreter" {
    if (!c.mac or (std.c.getenv("KEYSPARK_NATIVE_NETWORK") == null and std.c.getenv("NANOLIGHT_NATIVE_NETWORK") == null)) return error.SkipZigTest;
    @import("integrations/http.zig").prepare();
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const github = try @import("integrations/github.zig").run(a, .{ .provider = .github, .operation = .repos, .query = "nanolight", .allow_credentials = false });
    try testing.expect(github.items.len > 0);
    try testing.expect(std.mem.startsWith(u8, github.items[0].url, "https://github.com/"));
    const gifs = try @import("integrations/gifs.zig").run(a, .{ .provider = .gifs, .query = "cat", .allow_credentials = false });
    try testing.expect(gifs.items.len > 0);
    try testing.expect(std.mem.startsWith(u8, gifs.items[0].url, "https://"));
    const download = try @import("integrations/gifs.zig").run(a, .{ .provider = .gifs, .operation = .download, .id = gifs.items[0].url, .allow_credentials = false });
    const bytes = try std.Io.Dir.cwd().readFileAlloc(testing.io, download.file, a, .limited(32 << 20));
    try testing.expect(std.mem.startsWith(u8, bytes, "GIF8"));
    std.Io.Dir.cwd().deleteFile(testing.io, download.file) catch {};
}
