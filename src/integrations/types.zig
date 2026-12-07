const std = @import("std");
pub const Provider = enum {
    github,
    notes,
    reminders,
    gifs,
    music,
    bitwarden,
    messages,
    pub fn title(p: Provider) []const u8 {
        return switch (p) {
            .github => "GitHub",
            .notes => "Notes",
            .reminders => "Reminders",
            .gifs => "GIF Search",
            .music => "Music",
            .bitwarden => "Bitwarden Vault",
            .messages => "Messages",
        };
    }
};
pub const Operation = enum { search, detail, create, append, complete, repos, issues, pull_requests, notifications, send, play_pause, next, previous, volume, unlock, generate, download };
pub const Input = struct {
    provider: Provider,
    operation: Operation = .search,
    query: []const u8 = "",
    id: []const u8 = "",
    fields: [8][]const u8 = @splat(""),
    home: []const u8 = "",
    allow_credentials: bool = true,
    cancel: ?*const std.atomic.Value(bool) = null,
    pub fn check(i: Input) !void {
        if (i.cancel) |c| if (c.load(.acquire)) return error.Cancelled;
    }
};
pub const Item = struct {
    id: []const u8 = "",
    title: []const u8 = "",
    subtitle: []const u8 = "",
    body: []const u8 = "",
    url: []const u8 = "",
    image: []const u8 = "",
    username: []const u8 = "",
    password: []const u8 = "",
    done: bool = false,
};
pub const Output = struct { items: []const Item = &.{}, text: []const u8 = "", message: []const u8 = "", file: []const u8 = "" };
pub const Command = struct { provider: Provider, operation: Operation, title: []const u8 };
pub const commands = [_]Command{
    .{ .provider = .github, .operation = .repos, .title = "GitHub: Search Repositories" },
    .{ .provider = .github, .operation = .pull_requests, .title = "GitHub: My Pull Requests" },
    .{ .provider = .github, .operation = .issues, .title = "GitHub: Issues" },
    .{ .provider = .github, .operation = .notifications, .title = "GitHub: Notifications" },
    .{ .provider = .github, .operation = .create, .title = "GitHub: Create Issue" },
    .{ .provider = .notes, .operation = .search, .title = "Notes: Search Notes" },
    .{ .provider = .notes, .operation = .create, .title = "Notes: Create Note" },
    .{ .provider = .reminders, .operation = .search, .title = "Reminders: Search Reminders" },
    .{ .provider = .reminders, .operation = .create, .title = "Reminders: Create Reminder" },
    .{ .provider = .gifs, .operation = .search, .title = "GIF Search" },
    .{ .provider = .music, .operation = .search, .title = "Music: Search Library" },
    .{ .provider = .music, .operation = .play_pause, .title = "Music: Play or Pause" },
    .{ .provider = .music, .operation = .next, .title = "Music: Next Track" },
    .{ .provider = .music, .operation = .previous, .title = "Music: Previous Track" },
    .{ .provider = .music, .operation = .volume, .title = "Music: Set Volume" },
    .{ .provider = .bitwarden, .operation = .unlock, .title = "Bitwarden: Search Vault" },
    .{ .provider = .bitwarden, .operation = .generate, .title = "Bitwarden: Generate Password" },
    .{ .provider = .messages, .operation = .search, .title = "Messages: Search Messages" },
    .{ .provider = .messages, .operation = .send, .title = "Messages: Send Message" },
};

// Arena backing allocations are erased on release, including parser copies
// of tokens, master passwords, and decrypted vault fields.
const mem = std.heap.smp_allocator;
pub const secure_allocator: std.mem.Allocator = .{ .ptr = undefined, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
fn alloc(_: *anyopaque, n: usize, alignment: std.mem.Alignment, address: usize) ?[*]u8 {
    return mem.rawAlloc(n, alignment, address);
}
fn resize(_: *anyopaque, b: []u8, alignment: std.mem.Alignment, n: usize, address: usize) bool {
    if (n < b.len) return false;
    return mem.rawResize(b, alignment, n, address);
}
fn remap(_: *anyopaque, _: []u8, _: std.mem.Alignment, _: usize, _: usize) ?[*]u8 {
    return null;
}
fn free(_: *anyopaque, b: []u8, alignment: std.mem.Alignment, address: usize) void {
    std.crypto.secureZero(u8, b);
    mem.rawFree(b, alignment, address);
}
