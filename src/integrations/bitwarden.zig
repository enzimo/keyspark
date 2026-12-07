const std = @import("std");
const c = @import("common.zig");
const t = c.types;
const crypto = @import("vault_crypto.zig");
pub fn tokenBody(a: std.mem.Allocator, client: []const u8, client_secret: []const u8, device: []const u8) ![]const u8 {
    return std.fmt.allocPrint(a, "grant_type=client_credentials&scope=api&client_id={s}&client_secret={s}&deviceType=7&deviceIdentifier={s}&deviceName=Nanolight", .{ try c.escaped(a, client), try c.escaped(a, client_secret), try c.escaped(a, device) });
}
pub fn run(a: std.mem.Allocator, input: t.Input) !t.Output {
    if (input.operation == .generate) {
        const alphabet = "abcdefghijkmnopqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789!@#$%&*";
        const password = try a.alloc(u8, 24);
        for (password) |*ch| {
            var byte: [1]u8 = undefined;
            while (true) {
                try std.Io.Threaded.global_single_threaded.io().randomSecure(&byte);
                if (byte[0] < (256 / alphabet.len) * alphabet.len) break;
            }
            ch.* = alphabet[byte[0] % alphabet.len];
        }
        return .{ .items = try a.dupe(t.Item, &.{.{ .id = "generated", .title = "Generated 24-character password", .password = password }}), .message = "Copy Password keeps the value concealed on the clipboard." };
    }
    const email = c.secret(a, .bitwarden, "email");
    const client = c.secret(a, .bitwarden, "client_id");
    const client_secret = c.secret(a, .bitwarden, "client_secret");
    const configured = c.secret(a, .bitwarden, "server");
    if (email.len == 0 or client.len == 0 or client_secret.len == 0) return error.AuthenticationRequired;
    if (input.fields[0].len == 0) return error.MasterPasswordRequired;
    const base = if (configured.len == 0) "https://vault.bitwarden.com" else std.mem.trimEnd(u8, configured, "/");
    if (!c.httpsBase(base)) return error.InvalidServer;
    const hosted = std.mem.eql(u8, base, "https://vault.bitwarden.com") or std.mem.eql(u8, base, "https://vault.bitwarden.eu");
    const eu = std.mem.endsWith(u8, base, ".eu");
    const api = if (hosted) (if (eu) "https://api.bitwarden.eu" else "https://api.bitwarden.com") else try std.fmt.allocPrint(a, "{s}/api", .{base});
    const identity = if (hosted) (if (eu) "https://identity.bitwarden.eu" else "https://identity.bitwarden.com") else try std.fmt.allocPrint(a, "{s}/identity", .{base});
    var device = c.secret(a, .bitwarden, "device_id");
    if (device.len == 0) {
        if (!c.mac) return error.PlatformNotSupported;
        const objc = @import("nanoui").objc;
        const pool = objc.Pool.push();
        defer pool.pop();
        const uuid = objc.msg(objc.Object, objc.class("NSUUID"), "UUID", .{});
        device = try c.string(a, objc.msg(?objc.Object, uuid, "UUIDString", .{}));
        if (!c.save(.bitwarden, "device_id", device)) return error.CredentialStoreUnavailable;
    }
    try input.check();
    const token_body = try tokenBody(a, client, client_secret, device);
    const token_response = try c.checked(a, try std.fmt.allocPrint(a, "{s}/connect/token", .{identity}), "POST", token_body, &.{.{ .name = "Content-Type", .value = "application/x-www-form-urlencoded" }});
    try input.check();
    const token = c.text(token_response, "access_token");
    if (token.len == 0) return error.AuthenticationRequired;
    const prelogin = try c.checked(a, try std.fmt.allocPrint(a, "{s}/accounts/prelogin", .{identity}), "POST", try c.json(a, .{ .email = email }), &.{.{ .name = "Content-Type", .value = "application/json" }});
    try input.check();
    var wrapping = try crypto.derive(a, input.fields[0], email, prelogin);
    defer std.crypto.secureZero(u8, &wrapping.bytes);
    try input.check();
    const sync = try c.checked(a, try std.fmt.allocPrint(a, "{s}/sync?excludeDomains=true", .{api}), "GET", "", &.{.{ .name = "Authorization", .value = try std.fmt.allocPrint(a, "Bearer {s}", .{token}) }});
    try input.check();
    return decryptSync(a, sync, wrapping, input);
}
pub fn decryptSync(a: std.mem.Allocator, sync: c.Value, wrapping: crypto.Key, input: t.Input) !t.Output {
    const profile = c.get(sync, "profile");
    const protected = c.text(profile, "key");
    if (protected.len == 0) return error.UnsupportedEncryption;
    var user_key = try crypto.decodeKey(a, try crypto.decrypt(a, protected, wrapping));
    defer std.crypto.secureZero(u8, &user_key.bytes);
    var organizations: std.StringHashMapUnmanaged(crypto.Key) = .empty;
    defer {
        var it = organizations.valueIterator();
        while (it.next()) |key| std.crypto.secureZero(u8, &key.bytes);
    }
    const private = if (c.text(profile, "privateKey").len > 0) try crypto.decrypt(a, c.text(profile, "privateKey"), user_key) else "";
    for (c.array(c.get(profile, "organizations"))) |org| {
        try input.check();
        const encrypted = c.text(org, "key");
        if (private.len == 0 or encrypted.len == 0) continue;
        const raw = @import("vault_rsa.zig").decrypt(a, private, encrypted) catch continue;
        const key = crypto.decodeKey(a, raw) catch continue;
        try organizations.put(a, c.text(org, "id"), key);
    }
    var items: std.ArrayList(t.Item) = .empty;
    var skipped: usize = 0;
    for (c.array(c.get(sync, "ciphers"))) |cipher| {
        try input.check();
        if (c.get(cipher, "deletedDate") != .null) continue;
        if (c.num(c.get(cipher, "type")) != 1) continue;
        var item_key = user_key;
        defer std.crypto.secureZero(u8, &item_key.bytes);
        const org = c.text(cipher, "organizationId");
        if (org.len > 0) item_key = organizations.get(org) orelse {
            skipped += 1;
            continue;
        };
        const protected_item = c.text(cipher, "key");
        if (protected_item.len > 0) {
            const raw = crypto.decrypt(a, protected_item, item_key) catch {
                skipped += 1;
                continue;
            };
            item_key = crypto.decodeKey(a, raw) catch {
                skipped += 1;
                continue;
            };
        }
        const title = crypto.decryptText(a, c.text(cipher, "name"), item_key) catch {
            skipped += 1;
            continue;
        };
        const login = c.get(cipher, "login");
        const username = crypto.decryptText(a, c.text(login, "username"), item_key) catch {
            skipped += 1;
            continue;
        };
        const password = crypto.decryptText(a, c.text(login, "password"), item_key) catch {
            skipped += 1;
            continue;
        };
        const uris = c.array(c.get(login, "uris"));
        const url = if (uris.len > 0) crypto.decryptText(a, c.text(uris[0], "uri"), item_key) catch "" else "";
        try items.append(a, .{ .id = c.text(cipher, "id"), .title = title, .subtitle = username, .username = username, .password = password, .url = url });
    }
    if (items.items.len == 0 and skipped > 0) return error.UnsupportedEncryption;
    return .{ .items = items.items, .message = if (skipped > 0) try std.fmt.allocPrint(a, "{d} items could not be decrypted. This session locks when you leave the vault.", .{skipped}) else "Vault unlocked for this session. Leaving the vault clears its decrypted contents." };
}
