const std = @import("std");
const c = @import("common.zig");
const crypto = @import("vault_crypto.zig");
const objc = @import("nanoui").objc;
const Ref = *anyopaque;
extern const kSecAttrKeyType: Ref;
extern const kSecAttrKeyTypeRSA: Ref;
extern const kSecAttrKeyClass: Ref;
extern const kSecAttrKeyClassPrivate: Ref;
extern const kSecKeyAlgorithmRSAEncryptionOAEPSHA1: Ref;
extern const kSecKeyAlgorithmRSAEncryptionOAEPSHA256: Ref;
extern fn SecKeyCreateWithData(Ref, Ref, *?Ref) ?Ref;
extern fn SecKeyCreateDecryptedData(Ref, Ref, Ref, *?Ref) ?Ref;
extern fn CFRelease(Ref) void;
fn object(r: Ref) objc.Object {
    return @ptrCast(r);
}
pub fn decrypt(a: std.mem.Allocator, private_key: []const u8, encrypted: []const u8) ![]u8 {
    if (!c.mac) return error.PlatformNotSupported;
    if (encrypted.len < 3 or encrypted[1] != '.' or (encrypted[0] != '3' and encrypted[0] != '4')) return error.UnsupportedEncryption;
    const pool = objc.Pool.push();
    defer pool.pop();
    const raw = try pkcs1(private_key);
    const data = objc.msg(objc.Object, objc.class("NSData"), "dataWithBytes:length:", .{ raw.ptr, @as(objc.NSUInteger, raw.len) });
    const attrs = c.dict(&.{ object(kSecAttrKeyType), object(kSecAttrKeyClass) }, &.{ object(kSecAttrKeyTypeRSA), object(kSecAttrKeyClassPrivate) });
    var err: ?Ref = null;
    const key = SecKeyCreateWithData(@ptrCast(data), @ptrCast(attrs), &err) orelse {
        if (err) |e| CFRelease(e);
        return error.InvalidCipher;
    };
    defer CFRelease(key);
    const bytes = try crypto.base64(a, encrypted[2..]);
    const ct = objc.msg(objc.Object, objc.class("NSData"), "dataWithBytes:length:", .{ bytes.ptr, @as(objc.NSUInteger, bytes.len) });
    const result = SecKeyCreateDecryptedData(key, if (encrypted[0] == '4') kSecKeyAlgorithmRSAEncryptionOAEPSHA1 else kSecKeyAlgorithmRSAEncryptionOAEPSHA256, @ptrCast(ct), &err) orelse {
        if (err) |e| CFRelease(e);
        return error.InvalidCipher;
    };
    defer CFRelease(result);
    const n = objc.msg(objc.NSUInteger, object(result), "length", .{});
    const ptr = objc.msg(?[*]const u8, object(result), "bytes", .{}) orelse return error.InvalidCipher;
    return a.dupe(u8, ptr[0..n]);
}
fn element(bytes: []const u8, at: *usize) !struct { tag: u8, body: []const u8 } {
    if (at.* + 2 > bytes.len) return error.InvalidCipher;
    const tag = bytes[at.*];
    at.* += 1;
    var n: usize = bytes[at.*];
    at.* += 1;
    if (n & 128 != 0) {
        const count = n & 127;
        if (count == 0 or count > 4 or at.* + count > bytes.len) return error.InvalidCipher;
        n = 0;
        for (bytes[at.*..][0..count]) |b| n = (n << 8) | b;
        at.* += count;
    }
    if (n > bytes.len - at.*) return error.InvalidCipher;
    const body = bytes[at.*..][0..n];
    at.* += n;
    return .{ .tag = tag, .body = body };
}
fn pkcs1(bytes: []const u8) ![]const u8 {
    var at: usize = 0;
    const sequence = try element(bytes, &at);
    if (sequence.tag != 0x30) return error.InvalidCipher;
    at = 0;
    _ = try element(sequence.body, &at);
    const second = try element(sequence.body, &at);
    if (second.tag != 0x30) return bytes;
    const key = try element(sequence.body, &at);
    if (key.tag != 4) return error.InvalidCipher;
    return key.body;
}
