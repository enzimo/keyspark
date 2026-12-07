//! Messages history is queried read-only with bound parameters. Sending
//! uses the application's public Apple-event interface after confirmation.
const std = @import("std");
const c = @import("common.zig");
const t = c.types;
const Db = opaque {};
const Stmt = opaque {};
extern "sqlite3" fn sqlite3_open_v2([*:0]const u8, *?*Db, c_int, ?[*:0]const u8) c_int;
extern "sqlite3" fn sqlite3_close(*Db) c_int;
extern "sqlite3" fn sqlite3_prepare_v2(*Db, [*]const u8, c_int, *?*Stmt, ?*?[*]const u8) c_int;
extern "sqlite3" fn sqlite3_finalize(*Stmt) c_int;
extern "sqlite3" fn sqlite3_bind_text(*Stmt, c_int, [*]const u8, c_int, ?*const fn (?*anyopaque) callconv(.c) void) c_int;
extern "sqlite3" fn sqlite3_step(*Stmt) c_int;
extern "sqlite3" fn sqlite3_column_text(*Stmt, c_int) ?[*:0]const u8;
extern "sqlite3" fn sqlite3_column_bytes(*Stmt, c_int) c_int;
extern "sqlite3" fn sqlite3_column_blob(*Stmt, c_int) ?[*]const u8;
extern "sqlite3" fn sqlite3_busy_timeout(*Db, c_int) c_int;
fn column(a: std.mem.Allocator, s: *Stmt, i: c_int) ![]const u8 {
    const p = sqlite3_column_text(s, i) orelse return "";
    const n = sqlite3_column_bytes(s, i);
    return a.dupe(u8, p[0..@intCast(@max(0, n))]);
}
pub fn run(a: std.mem.Allocator, input: t.Input) !t.Output {
    if (!c.mac) return error.PlatformNotSupported;
    if (input.operation == .send) return @import("apple.zig").run(a, input);
    const path = try std.fs.path.join(a, &.{ input.home, "Library", "Messages", "chat.db" });
    return searchDatabase(a, path, input.query, input);
}
pub fn searchDatabase(a: std.mem.Allocator, path: []const u8, query: []const u8, input: t.Input) !t.Output {
    var maybe: ?*Db = null;
    const z = try a.dupeSentinel(u8, path, 0);
    if (sqlite3_open_v2(z, &maybe, 0x1 | 0x10000, null) != 0) {
        if (maybe) |db| {
            _ = sqlite3_close(db);
        }
        return error.MessagesAccessDenied;
    }
    const db = maybe orelse return error.MessagesAccessDenied;
    defer _ = sqlite3_close(db);
    _ = sqlite3_busy_timeout(db, 1500);
    const sql = "SELECT m.ROWID, COALESCE(m.text,''), COALESCE(h.id,'Me'), COALESCE(c.guid,''), COALESCE(c.display_name,''), CASE WHEN m.is_from_me=1 THEN 'Me' ELSE COALESCE(h.id,'Unknown') END, m.attributedBody FROM message m LEFT JOIN handle h ON h.ROWID=m.handle_id LEFT JOIN chat_message_join j ON j.message_id=m.ROWID LEFT JOIN chat c ON c.ROWID=j.chat_id WHERE (m.text IS NOT NULL OR m.attributedBody IS NOT NULL) AND (?1='' OR m.text IS NULL OR instr(lower(m.text),lower(?1))>0 OR instr(lower(COALESCE(h.id,'')),lower(?1))>0 OR instr(lower(COALESCE(c.display_name,'')),lower(?1))>0) ORDER BY m.date DESC LIMIT 5000";
    var prepared: ?*Stmt = null;
    if (sqlite3_prepare_v2(db, sql.ptr, @intCast(sql.len), &prepared, null) != 0) return error.MessagesSchemaNotSupported;
    const statement = prepared orelse return error.MessagesSchemaNotSupported;
    defer _ = sqlite3_finalize(statement);
    if (sqlite3_bind_text(statement, 1, query.ptr, @intCast(query.len), null) != 0) return error.CouldNotSearchMessages;
    var items: std.ArrayList(t.Item) = .empty;
    while (true) {
        try input.check();
        const status = sqlite3_step(statement);
        if (status == 101) break;
        if (status != 100) return error.CouldNotSearchMessages;
        var body = try column(a, statement, 1);
        if (body.len == 0) if (sqlite3_column_blob(statement, 6)) |ptr| {
            const len = sqlite3_column_bytes(statement, 6);
            if (len > 0) body = try a.dupe(u8, decodeAttributed(ptr[0..@intCast(len)]) orelse "");
        };
        const sender = try column(a, statement, 5);
        const chat = try column(a, statement, 3);
        const title = try column(a, statement, 4);
        if (!c.matches(query, body) and !c.matches(query, sender) and !c.matches(query, title)) continue;
        if (body.len == 0) continue;
        try items.append(a, .{ .id = chat, .title = if (title.len > 0) title else sender, .subtitle = body[0..previewLength(body)], .body = body, .username = try column(a, statement, 2), .url = try std.fmt.allocPrint(a, "sms:{s}", .{try c.escaped(a, try column(a, statement, 2))}) });
        if (items.items.len == 100) break;
    }
    return .{ .items = items.items, .message = "Searches text and supported attributed messages in recent history. Attachments are not searched." };
}

pub fn decodeAttributed(bytes: []const u8) ?[]const u8 {
    if (bytes.len > 1024 * 1024 or std.mem.indexOf(u8, bytes, "streamtyped") == null) return null;
    const name = std.mem.indexOf(u8, bytes, "NSString") orelse return null;
    const end = @min(bytes.len, name + 128);
    const marker = std.mem.indexOf(u8, bytes[name..end], "\x01+") orelse return null;
    var at = name + marker + 2;
    if (at >= bytes.len) return null;
    const tag = bytes[at];
    at += 1;
    var len: usize = tag;
    if (tag == 0x81) {
        if (at + 2 > bytes.len) return null;
        len = std.mem.readInt(u16, bytes[at..][0..2], .little);
        at += 2;
    } else if (tag == 0x82) {
        if (at + 4 > bytes.len) return null;
        len = std.mem.readInt(u32, bytes[at..][0..4], .little);
        at += 4;
    } else if (tag >= 128) return null;
    if (len > bytes.len - at) return null;
    const text = bytes[at..][0..len];
    if (!std.unicode.utf8ValidateSlice(text)) return null;
    return text;
}

fn previewLength(body: []const u8) usize {
    var end = @min(body.len, 180);
    while (end < body.len and end > 0 and body[end] & 0xc0 == 0x80) end -= 1;
    return end;
}
