//! Bitwarden's documented cipher strings and key derivation. Crypto
//! primitives come from Zig's standard library; MACs are checked first.
const std = @import("std");
const c = @import("common.zig");
const H = std.crypto.auth.hmac.sha2.HmacSha256;
pub const Key = struct { bytes: [64]u8 = @splat(0), len: usize = 64, algorithm: i64 = -70011, id: []const u8 = "" };
pub fn derive(a: std.mem.Allocator, password: []const u8, email: []const u8, kdf: c.Value) !Key {
    const configured_salt = c.text(kdf, "salt");
    const salt = if (configured_salt.len > 0) configured_salt else try std.ascii.allocLowerString(a, std.mem.trim(u8, email, " \t\r\n"));
    const settings = c.get(kdf, "kdfSettings");
    const modern = settings == .object;
    const iterations = c.num(c.get(if (modern) settings else kdf, if (modern) "iterations" else "kdfIterations"));
    const kind = c.num(c.get(if (modern) settings else kdf, if (modern) "kdfType" else "kdf"));
    if (iterations < 1 or iterations > 10_000_000) return error.UnsupportedKdfParameters;
    var master: [32]u8 = undefined;
    defer std.crypto.secureZero(u8, &master);
    if (kind == 0) try std.crypto.pwhash.pbkdf2(&master, password, salt, @intCast(iterations), H) else if (kind == 1) {
        const memory = c.num(c.get(if (modern) settings else kdf, if (modern) "memory" else "kdfMemory"));
        const parallel = c.num(c.get(if (modern) settings else kdf, if (modern) "parallelism" else "kdfParallelism"));
        if (memory < 8 or memory > 256 or parallel < 1 or parallel > 16 or iterations > 20) return error.UnsupportedKdfParameters;
        var hashed: [32]u8 = undefined;
        std.crypto.hash.sha2.Sha256.hash(salt, &hashed, .{});
        try std.crypto.pwhash.argon2.kdf(a, &master, password, &hashed, .{ .t = @intCast(iterations), .m = @intCast(memory * 1024), .p = @intCast(parallel) }, .argon2id, std.Io.Threaded.global_single_threaded.io());
    } else return error.UnsupportedKdfParameters;
    return stretch(master);
}
pub fn stretch(master: [32]u8) Key {
    var key: Key = .{};
    std.crypto.kdf.hkdf.HkdfSha256.expand(key.bytes[0..32], "enc", master);
    std.crypto.kdf.hkdf.HkdfSha256.expand(key.bytes[32..64], "mac", master);
    return key;
}
pub fn base64(a: std.mem.Allocator, s: []const u8) ![]u8 {
    const d = std.base64.standard.Decoder;
    const out = try a.alloc(u8, try d.calcSizeForSlice(s));
    try d.decode(out, s);
    return out;
}
fn unpad(bytes: []u8, max: usize) ![]u8 {
    if (bytes.len == 0) return error.InvalidPassword;
    const n = bytes[bytes.len - 1];
    if (n == 0 or n > max or n > bytes.len) return error.InvalidPassword;
    var diff: u8 = 0;
    for (bytes[bytes.len - n ..]) |ch| diff |= ch ^ n;
    if (diff != 0) return error.InvalidPassword;
    return bytes[0 .. bytes.len - n];
}
pub fn decodeKey(a: std.mem.Allocator, bytes: []u8) !Key {
    var key: Key = .{};
    if (bytes.len == 64 or bytes.len == 32) {
        key.len = bytes.len;
        @memcpy(key.bytes[0..bytes.len], bytes);
        return key;
    }
    var raw: []const u8 = bytes;
    if (bytes.len > 64 and bytes[0] >> 5 != 5) raw = try unpad(bytes, 255);
    var decoder = Cbor{ .bytes = raw, .a = a };
    const v = try decoder.read(0);
    const material = v.get(-1).bytes;
    const algorithm = v.get(3).integer;
    if (material.len != 32 and material.len != 64) return error.UnsupportedEncryption;
    if (algorithm != 3 and algorithm != -70000 and algorithm != -70010 and algorithm != -70011) return error.UnsupportedEncryption;
    key.len = material.len;
    @memcpy(key.bytes[0..material.len], material);
    key.algorithm = algorithm;
    key.id = v.get(2).bytes;
    return key;
}
pub fn decrypt(a: std.mem.Allocator, value: []const u8, key: Key) ![]u8 {
    if (value.len == 0) return try a.dupe(u8, "");
    if (std.mem.startsWith(u8, value, "7.")) return cose(a, try base64(a, value[2..]), key);
    if (!std.mem.startsWith(u8, value, "2.")) return error.UnsupportedEncryption;
    var parts = std.mem.splitScalar(u8, value[2..], '|');
    const iv = try base64(a, parts.next() orelse return error.InvalidCipher);
    const ct = try base64(a, parts.next() orelse return error.InvalidCipher);
    const tag = try base64(a, parts.next() orelse return error.InvalidCipher);
    if (parts.next() != null or iv.len != 16 or tag.len != 32 or ct.len == 0 or ct.len % 16 != 0 or key.len != 64) return error.InvalidCipher;
    var expected: [32]u8 = undefined;
    var mac = H.init(key.bytes[32..64]);
    mac.update(iv);
    mac.update(ct);
    mac.final(&expected);
    if (!std.crypto.timing_safe.eql([32]u8, expected, tag[0..32].*)) return error.InvalidPassword;
    const result = try a.alloc(u8, ct.len);
    var ctx = std.crypto.core.aes.Aes256.initDec(key.bytes[0..32].*);
    var previous: [16]u8 = iv[0..16].*;
    var i: usize = 0;
    while (i < ct.len) : (i += 16) {
        ctx.decrypt(result[i..][0..16], ct[i..][0..16]);
        for (0..16) |j| result[i + j] ^= previous[j];
        @memcpy(&previous, ct[i..][0..16]);
    }
    return unpad(result, 16);
}
pub fn decryptText(a: std.mem.Allocator, value: []const u8, key: Key) ![]const u8 {
    const raw = try decrypt(a, value, key);
    if (!std.unicode.utf8ValidateSlice(raw)) return error.InvalidCipher;
    return raw;
}
const Node = struct {
    kind: u3 = 0,
    integer: i64 = 0,
    bytes: []const u8 = "",
    children: []Node = &.{},
    fn get(n: Node, key: i64) Node {
        if (n.kind != 5) return .{};
        var i: usize = 0;
        while (i + 1 < n.children.len) : (i += 2) if (n.children[i].integer == key and n.children[i].kind <= 1) return n.children[i + 1];
        return .{};
    }
};
const Cbor = struct {
    bytes: []const u8,
    at: usize = 0,
    a: std.mem.Allocator,
    fn integer(d: *Cbor, small: u5) !u64 {
        if (small < 24) return small;
        const n: usize = switch (small) {
            24 => 1,
            25 => 2,
            26 => 4,
            27 => 8,
            else => return error.InvalidCipher,
        };
        if (d.at + n > d.bytes.len) return error.InvalidCipher;
        var v: u64 = 0;
        for (d.bytes[d.at..][0..n]) |b| v = (v << 8) | b;
        d.at += n;
        return v;
    }
    fn read(d: *Cbor, depth: u8) anyerror!Node {
        if (depth > 16 or d.at >= d.bytes.len) return error.InvalidCipher;
        const tag = d.bytes[d.at];
        d.at += 1;
        const kind: u3 = @intCast(tag >> 5);
        const n = try d.integer(@intCast(tag & 31));
        if (kind == 6) return d.read(depth + 1);
        if (kind == 0 or kind == 1) {
            if (n > std.math.maxInt(i64)) return error.InvalidCipher;
            return .{ .kind = kind, .integer = if (kind == 0) @intCast(n) else -1 - @as(i64, @intCast(n)) };
        }
        if (kind == 2 or kind == 3) {
            if (n > d.bytes.len - d.at) return error.InvalidCipher;
            const bytes = d.bytes[d.at..][0..@intCast(n)];
            d.at += @intCast(n);
            return .{ .kind = kind, .bytes = bytes };
        }
        if (kind == 4 or kind == 5) {
            if (n > 128) return error.InvalidCipher;
            const children = try d.a.alloc(Node, @intCast(if (kind == 5) n * 2 else n));
            for (children) |*child| child.* = try d.read(depth + 1);
            return .{ .kind = kind, .children = children };
        }
        return error.InvalidCipher;
    }
};
fn cborBytes(w: *std.Io.Writer, bytes: []const u8) !void {
    if (bytes.len < 24) try w.writeByte(0x40 + @as(u8, @intCast(bytes.len))) else if (bytes.len <= 255) {
        try w.writeAll(&.{ 0x58, @intCast(bytes.len) });
    } else if (bytes.len <= 65535) {
        try w.writeByte(0x59);
        try w.writeInt(u16, @intCast(bytes.len), .big);
    } else return error.InvalidCipher;
    try w.writeAll(bytes);
}
fn cose(a: std.mem.Allocator, bytes: []const u8, key: Key) ![]u8 {
    var decoder = Cbor{ .bytes = bytes, .a = a };
    const v = try decoder.read(0);
    if (v.kind != 4 or v.children.len != 3) return error.InvalidCipher;
    const protected = v.children[0].bytes;
    var pd = Cbor{ .bytes = protected, .a = a };
    const header = try pd.read(0);
    const algorithm = header.get(1).integer;
    const kid = header.get(4).bytes;
    if (algorithm != key.algorithm or (key.id.len > 0 and !std.mem.eql(u8, key.id, kid))) return error.InvalidCipher;
    const nonce = v.children[1].get(5).bytes;
    const encrypted = v.children[2].bytes;
    if (algorithm == -70011) {
        if (key.len != 64 or nonce.len != 16 or encrypted.len < 48) return error.InvalidCipher;
        const ciphertext = encrypted[0 .. encrypted.len - 32];
        if (ciphertext.len % 16 != 0) return error.InvalidCipher;
        var associated: std.Io.Writer.Allocating = .init(a);
        try associated.writer.writeAll("\x83\x68Encrypt0");
        try cborBytes(&associated.writer, protected);
        try associated.writer.writeByte(0x40);
        var expected: [32]u8 = undefined;
        var mac = H.init(key.bytes[32..64]);
        mac.update("bitwarden.aes256-cbc-hmac-sha256-aead.v1");
        mac.update(nonce);
        var length: [8]u8 = undefined;
        std.mem.writeInt(u64, &length, ciphertext.len, .big);
        mac.update(&length);
        mac.update(ciphertext);
        std.mem.writeInt(u64, &length, associated.written().len, .big);
        mac.update(&length);
        mac.update(associated.written());
        mac.final(&expected);
        if (!std.crypto.timing_safe.eql([32]u8, expected, encrypted[encrypted.len - 32 ..][0..32].*)) return error.InvalidPassword;
        const out = try a.alloc(u8, ciphertext.len);
        var aes = std.crypto.core.aes.Aes256.initDec(key.bytes[0..32].*);
        var previous: [16]u8 = nonce[0..16].*;
        var i: usize = 0;
        while (i < ciphertext.len) : (i += 16) {
            aes.decrypt(out[i..][0..16], ciphertext[i..][0..16]);
            for (0..16) |j| out[i + j] ^= previous[j];
            @memcpy(&previous, ciphertext[i..][0..16]);
        }
        const plain = try unpad(out, 16);
        return if (std.mem.eql(u8, header.get(3).bytes, "application/x.bitwarden.utf8-padded")) unpad(plain, 255) else plain;
    }
    if (encrypted.len < 16) return error.InvalidCipher;
    const ct = encrypted[0 .. encrypted.len - 16];
    const tag = encrypted[encrypted.len - 16 ..][0..16].*;
    var aad: std.Io.Writer.Allocating = .init(a);
    try aad.writer.writeAll("\x83\x68Encrypt0");
    try cborBytes(&aad.writer, protected);
    try aad.writer.writeByte(0x40);
    const out = try a.alloc(u8, ct.len);
    if (algorithm == -70010) {
        if (nonce.len != 24 or key.len != 32) return error.InvalidCipher;
        var sub = xaesKey(key.bytes[0..32].*, nonce[0..24].*);
        defer std.crypto.secureZero(u8, &sub);
        try std.crypto.aead.aes_gcm.Aes256Gcm.decrypt(out, ct, tag, aad.written(), nonce[12..24].*, sub);
    } else if (algorithm == 3) {
        if (nonce.len != 12 or key.len != 32) return error.InvalidCipher;
        try std.crypto.aead.aes_gcm.Aes256Gcm.decrypt(out, ct, tag, aad.written(), nonce[0..12].*, key.bytes[0..32].*);
    } else if (algorithm == -70000) {
        if (nonce.len != 24 or key.len != 32) return error.InvalidCipher;
        try std.crypto.aead.chacha_poly.XChaCha20Poly1305.decrypt(out, ct, tag, aad.written(), nonce[0..24].*, key.bytes[0..32].*);
    } else return error.UnsupportedEncryption;
    if (std.mem.eql(u8, header.get(3).bytes, "application/x.bitwarden.utf8-padded")) return unpad(out, 255);
    return out;
}
pub fn xaesKey(key: [32]u8, nonce: [24]u8) [32]u8 {
    var aes = std.crypto.core.aes.Aes256.initEnc(key);
    var l: [16]u8 = undefined;
    aes.encrypt(&l, &@as([16]u8, @splat(0)));
    const high = l[0] >> 7;
    for (0..15) |i| l[i] = (l[i] << 1) | (l[i + 1] >> 7);
    l[15] = (l[15] << 1) ^ (if (high == 1) @as(u8, 0x87) else 0);
    var out: [32]u8 = undefined;
    for (1..3) |counter| {
        var m: [16]u8 = undefined;
        m[0] = 0;
        m[1] = @intCast(counter);
        m[2] = 'X';
        m[3] = 0;
        @memcpy(m[4..16], nonce[0..12]);
        for (0..16) |i| m[i] ^= l[i];
        aes.encrypt(out[(counter - 1) * 16 ..][0..16], &m);
    }
    return out;
}
test "XAES derives the published C2SP subkey" {
    const got = xaesKey(@splat(1), "ABCDEFGHIJKLMNOPQRSTUVWX".*);
    var expected: [32]u8 = undefined;
    _ = try std.fmt.hexToBytes(&expected, "c8612c9ed53fe43e8e005b828a1631a0bbcb6ab2f46514ec4f439fcfd0fa969b");
    try std.testing.expectEqualSlices(u8, &expected, &got);
}
test "Bitwarden HKDF matches its published SDK vector" {
    const master = [_]u8{ 31, 79, 104, 226, 150, 71, 177, 90, 194, 80, 172, 209, 17, 129, 132, 81, 138, 167, 69, 167, 254, 149, 2, 27, 39, 197, 64, 42, 22, 195, 86, 75 };
    const key = stretch(master);
    try std.testing.expectEqualSlices(u8, &.{ 111, 31, 178, 45, 238, 152, 37, 114, 143, 215, 124, 83, 135, 173, 195, 23, 142, 134, 120, 249, 61, 132, 163, 182, 113, 197, 189, 204, 188, 21, 237, 96 }, key.bytes[0..32]);
}
