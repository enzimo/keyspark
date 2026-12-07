const std = @import("std");
const c = @import("common.zig");
const t = c.types;
pub fn run(a: std.mem.Allocator, input: t.Input) !t.Output {
    const token = if (input.allow_credentials) c.secret(a, .github, "token") else "";
    var headers: std.ArrayList(@import("nanoui").http.Header) = .empty;
    try headers.append(a, .{ .name = "Accept", .value = "application/vnd.github+json" });
    try headers.append(a, .{ .name = "X-GitHub-Api-Version", .value = "2022-11-28" });
    if (token.len > 0) try headers.append(a, .{ .name = "Authorization", .value = try std.fmt.allocPrint(a, "Bearer {s}", .{token}) });
    try input.check();
    var endpoint: []const u8 = "";
    var method: []const u8 = "GET";
    var body: []const u8 = "";
    switch (input.operation) {
        .repos => {
            const q = if (input.query.len > 0) input.query else "stars:>10000";
            endpoint = try std.fmt.allocPrint(a, "/search/repositories?per_page=50&q={s}", .{try c.escaped(a, q)});
        },
        .issues => {
            if (input.query.len == 0) {
                if (token.len == 0) return error.AuthenticationRequired;
                endpoint = "/issues?filter=all&state=open&per_page=50";
            } else endpoint = try std.fmt.allocPrint(a, "/search/issues?per_page=50&q={s}", .{try c.escaped(a, try std.fmt.allocPrint(a, "is:issue {s}", .{input.query}))});
        },
        .pull_requests => {
            if (token.len == 0) return error.AuthenticationRequired;
            const me = try c.checked(a, "https://api.github.com/user", "GET", "", headers.items);
            const q = try std.fmt.allocPrint(a, "is:pr is:open author:{s} {s}", .{ c.text(me, "login"), input.query });
            endpoint = try std.fmt.allocPrint(a, "/search/issues?per_page=50&q={s}", .{try c.escaped(a, q)});
        },
        .notifications => {
            if (token.len == 0) return error.AuthenticationRequired;
            endpoint = "/notifications?per_page=50";
        },
        .create => {
            if (token.len == 0) return error.AuthenticationRequired;
            var parts = std.mem.splitScalar(u8, input.fields[0], '/');
            const owner = parts.next() orelse return error.InvalidRepository;
            const repo = parts.next() orelse return error.InvalidRepository;
            if (owner.len == 0 or repo.len == 0 or parts.next() != null or !validSegment(owner) or !validSegment(repo) or input.fields[1].len == 0) return error.InvalidRepository;
            endpoint = try std.fmt.allocPrint(a, "/repos/{s}/{s}/issues", .{ owner, repo });
            method = "POST";
            body = try c.json(a, .{ .title = input.fields[1], .body = input.fields[2] });
            try headers.append(a, .{ .name = "Content-Type", .value = "application/json" });
        },
        else => return error.UnsupportedCommand,
    }
    const v = try c.checked(a, try std.fmt.allocPrint(a, "https://api.github.com{s}", .{endpoint}), method, body, headers.items);
    if (input.operation == .create) return .{ .items = try a.dupe(t.Item, &.{try item(a, v)}), .message = "Issue created" };
    const rows = if (v == .array) c.array(v) else c.array(c.get(v, "items"));
    var items: std.ArrayList(t.Item) = .empty;
    for (rows) |r| {
        try input.check();
        if (input.operation == .notifications) {
            const subject = c.get(r, "subject");
            const repository = c.get(r, "repository");
            if (!c.matches(input.query, c.text(subject, "title"))) continue;
            const api = c.text(subject, "url");
            // Notifications expose an API URL. Only known GitHub resource
            // paths are converted; the API host itself is never opened as UI.
            var url: []const u8 = c.text(repository, "html_url");
            const prefix = "https://api.github.com/repos/";
            if (std.mem.startsWith(u8, api, prefix)) {
                const path = api[prefix.len..];
                if (std.mem.indexOf(u8, path, "/pulls/")) |at| url = try std.fmt.allocPrint(a, "https://github.com/{s}/pull/{s}", .{ path[0..at], path[at + 7 ..] }) else url = try std.fmt.allocPrint(a, "https://github.com/{s}", .{path});
            }
            try items.append(a, .{ .id = c.text(r, "id"), .title = c.text(subject, "title"), .subtitle = c.text(repository, "full_name"), .url = url, .body = c.text(r, "reason") });
        } else try items.append(a, try item(a, r));
    }
    return .{ .items = items.items };
}
fn validSegment(s: []const u8) bool {
    if (std.mem.eql(u8, s, ".") or std.mem.eql(u8, s, "..")) return false;
    for (s) |ch| if (!std.ascii.isAlphanumeric(ch) and ch != '-' and ch != '_' and ch != '.') return false;
    return true;
}
fn item(a: std.mem.Allocator, v: c.Value) !t.Item {
    const repository = c.text(v, "full_name");
    const title = if (repository.len > 0) repository else c.text(v, "title");
    return .{ .id = try std.fmt.allocPrint(a, "{d}", .{c.num(c.get(v, "id"))}), .title = title, .subtitle = if (repository.len > 0) c.text(v, "description") else c.text(c.get(v, "user"), "login"), .body = c.text(v, "body"), .url = c.text(v, "html_url") };
}
