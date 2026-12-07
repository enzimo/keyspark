const std = @import("std");
const c = @import("common.zig");
const t = c.types;
var cache_mutex: std.Io.Mutex = .init;
pub fn cacheFile(a: std.mem.Allocator, directory: []const u8, bytes: []const u8, input: t.Input) ![]const u8 {
    const io = std.Io.Threaded.global_single_threaded.io();
    cache_mutex.lockUncancelable(io);
    defer cache_mutex.unlock(io);
    try input.check();
    const name = try std.fmt.allocPrint(a, "native-gif-{x}.gif", .{std.hash.Wyhash.hash(0, bytes)});
    const path = try std.fs.path.join(a, &.{ directory, name });
    try std.Io.Dir.cwd().createDirPath(io, directory);
    var dir = try std.Io.Dir.cwd().openDir(io, directory, .{ .iterate = true });
    defer dir.close(io);
    var file = try dir.createFileAtomic(io, name, .{ .replace = true });
    defer file.deinit(io);
    var buffer: [4096]u8 = undefined;
    var writer = file.file.writer(io, &buffer);
    try writer.interface.writeAll(bytes);
    try writer.flush();
    try file.replace(io);
    // Only this provider's regular files are eligible for eviction. Keep
    // the current result and seven older files; never traverse links.
    var iterator = dir.iterate();
    var kept: usize = 0;
    while (try iterator.next(io)) |entry| {
        if (entry.kind != .file or !std.mem.startsWith(u8, entry.name, "native-gif-") or !std.mem.endsWith(u8, entry.name, ".gif") or std.mem.eql(u8, entry.name, name)) continue;
        if (kept < 7) kept += 1 else try dir.deleteFile(io, entry.name);
    }
    return path;
}
pub fn run(a: std.mem.Allocator, input: t.Input) !t.Output {
    if (input.operation == .download) {
        if (!std.mem.startsWith(u8, input.id, "https://")) return error.InvalidServer;
        const r = try c.request(a, input.id, "GET", "", &.{});
        if (r.status != 200) return error.ServiceRejectedRequest;
        if (r.bytes.len < 6 or (!std.mem.startsWith(u8, r.bytes, "GIF87a") and !std.mem.startsWith(u8, r.bytes, "GIF89a"))) return error.NotAGif;
        const cache = try @import("nanoui").path(a, .cache, "Nanolight");
        return .{ .file = try cacheFile(a, cache, r.bytes, input) };
    }
    const key = if (input.allow_credentials) c.secret(a, .gifs, "key") else "";
    const query = try c.escaped(a, input.query);
    var items: std.ArrayList(t.Item) = .empty;
    if (key.len > 0) {
        const endpoint = if (input.query.len == 0) "trending" else "search";
        const url = try std.fmt.allocPrint(a, "https://api.giphy.com/v1/gifs/{s}?api_key={s}&limit=30&rating=pg-13&q={s}", .{ endpoint, try c.escaped(a, key), query });
        const v = try c.checked(a, url, "GET", "", &.{});
        for (c.array(c.get(v, "data"))) |row| {
            const images = c.get(row, "images");
            try items.append(a, .{ .id = c.text(row, "id"), .title = c.text(row, "title"), .subtitle = "GIPHY", .url = c.text(c.get(images, "original"), "url"), .image = c.text(c.get(images, "fixed_height_small_still"), "url") });
        }
    } else {
        const q = try c.escaped(a, try std.fmt.allocPrint(a, "{s} filemime:image/gif", .{if (input.query.len > 0) input.query else "cat"}));
        const url = try std.fmt.allocPrint(a, "https://commons.wikimedia.org/w/api.php?action=query&format=json&generator=search&gsrnamespace=6&gsrlimit=30&gsrsearch={s}&prop=imageinfo&iiprop=url|mime|extmetadata&iiurlwidth=160", .{q});
        const v = try c.checked(a, url, "GET", "", &.{});
        const pages = c.get(c.get(v, "query"), "pages");
        if (pages == .object) {
            var it = pages.object.iterator();
            while (it.next()) |kv| {
                const row = kv.value_ptr.*;
                const info = c.array(c.get(row, "imageinfo"));
                if (info.len == 0) continue;
                if (!std.mem.eql(u8, c.text(info[0], "mime"), "image/gif")) continue;
                const meta = c.get(info[0], "extmetadata");
                const credit = c.text(c.get(meta, "LicenseShortName"), "value");
                try items.append(a, .{ .id = kv.key_ptr.*, .title = c.text(row, "title"), .subtitle = try std.fmt.allocPrint(a, "Wikimedia Commons · {s}", .{credit}), .url = c.text(info[0], "url"), .image = c.text(info[0], "thumburl"), .body = c.text(info[0], "descriptionurl") });
            }
        }
    }
    return .{ .items = items.items, .message = if (key.len == 0) "Wikimedia Commons GIFs. Configure a GIPHY API key to use GIPHY." else "" };
}
