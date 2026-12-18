//! Configured web links and the keywords they share with app aliases.
const std = @import("std");

pub const max_url_len = 2048;
const placeholder = "{query}";

/// Keep numbers available to the calculator, not aliases.
pub fn validKeyword(keyword: []const u8) bool {
    if (keyword.len == 0 or keyword.len > 32) return false;
    var has_letter = false;
    for (keyword) |c| switch (c) {
        'a'...'z', 'A'...'Z' => has_letter = true,
        '0'...'9', '-', '_' => {},
        else => return false,
    };
    return has_letter;
}

/// The scheme and authority are fixed by the link, never by what was typed.
pub fn valid(template: []const u8) bool {
    const rest = if (std.mem.startsWith(u8, template, "https://"))
        template["https://".len..]
    else if (std.mem.startsWith(u8, template, "http://"))
        template["http://".len..]
    else
        return false;
    const end = std.mem.findAny(u8, rest, "/?#") orelse rest.len;
    if (!validAuthority(rest[0..end])) return false;

    var tail = rest[end..];
    while (tail.len != 0) {
        switch (tail[0]) {
            '{' => {
                if (!std.mem.startsWith(u8, tail, placeholder)) return false;
                tail = tail[placeholder.len..];
            },
            '%' => {
                if (tail.len < 3 or !std.ascii.isHex(tail[1]) or !std.ascii.isHex(tail[2])) return false;
                tail = tail[3..];
            },
            '}', '\\', '"', '<', '>', '`', '|', '^' => return false,
            else => {
                if (!std.ascii.isGraphical(tail[0])) return false;
                tail = tail[1..];
            },
        }
    }
    return true;
}

/// Only a hostname or IP literal, optionally followed by a decimal port.
fn validAuthority(authority: []const u8) bool {
    if (authority.len == 0) return false;
    const end = if (authority[0] == '[') blk: {
        const close = std.mem.findScalar(u8, authority, ']') orelse return false;
        _ = std.Io.net.Ip6Address.parse(authority[1..close], 0) catch return false;
        break :blk close + 1;
    } else blk: {
        const colon = std.mem.findScalar(u8, authority, ':') orelse authority.len;
        const host = authority[0..colon];
        std.Io.net.HostName.validate(host) catch return false;
        // A browser treats a numeric last label as an IPv4 address, not DNS.
        const name = std.mem.trimEnd(u8, host, ".");
        const last = if (std.mem.cutScalarLast(u8, name, '.')) |parts| parts[1] else name;
        if (std.mem.findNone(u8, last, "0123456789") == null) {
            _ = std.Io.net.Ip4Address.parse(name, 0) catch return false;
        }
        break :blk colon;
    };
    if (end == authority.len) return true;
    if (authority[end] != ':') return false;
    const port = authority[end + 1 ..];
    for (port) |c| if (!std.ascii.isDigit(c)) return false;
    return (std.fmt.parseInt(u16, port, 10) catch return false) != 0;
}

/// Returns a complete URL in `buf` or null. Plain links take no arguments;
/// an empty query leaves the fixed path, query string and fragment intact.
pub fn expand(buf: []u8, template: []const u8, terms: []const u8) ?[]const u8 {
    if (!valid(template)) return null;
    const query: std.Uri.Component = .{ .raw = std.mem.trim(u8, terms, &std.ascii.whitespace) };
    var parts = std.mem.splitSequence(u8, template, placeholder);
    const first = parts.next().?;
    if (first.len == template.len and !query.isEmpty()) return null;

    var w: std.Io.Writer = .fixed(buf);
    w.writeAll(first) catch return null;
    while (parts.next()) |part| {
        query.formatEscaped(&w) catch return null;
        w.writeAll(part) catch return null;
    }
    return w.buffered();
}

test "alias and link keywords are short ASCII words" {
    const t = std.testing;
    try t.expect(validKeyword("2_Do-now"));
    const long: [33]u8 = @splat('a');
    try t.expect(validKeyword(long[0..32]));
    for ([_][]const u8{ "", &long, "123", "-", "two words", "a.b", "café" }) |keyword|
        try t.expect(!validKeyword(keyword));
}

test "the authority is fixed and contains no credentials" {
    const t = std.testing;
    for ([_][]const u8{
        "https://example.org", "http://localhost:8000/{query}", "http://127.0.0.1?x={query}", "https://[::1]:443#{query}",
    }) |link| try t.expect(valid(link));
    for ([_][]const u8{
        "file:///etc/hosts",   "javascript:alert(1)", "{query}://example.org", "https:///x",       "https://?q=x",
        "https://{query}.org", "https://x:{query}",   "https://user:pass@x/",  "https://@x/",      "https://x\\@y/",
        "http://-bad.org",     "https://a..b",        "http://256.0.0.1",      "https://[bad]/",   "https://[::1]x/",
        "https://x:",          "https://x:+1",        "https://x:8_0",         "https://x:65536",  "https://x:80:90",
        "https://x/a b",       "https://x/\n",        "https://x/\x00",        "https://x/{text}", "https://x/{query",
        "https://x/%s",
    }) |link| try t.expect(!valid(link));
}

test "each query is a single escaped component, never a partial URL" {
    const t = std.testing;
    const link = "https://x/a%20b/{query}?v={query}#here";
    const encoded = "a%20%C3%A9%2F%3F%26%23%2B%25-_.~";
    const expected = "https://x/a%20b/" ++ encoded ++ "?v=" ++ encoded ++ "#here";
    const terms = " \ta é/?&#+%-_.~\r\n";
    var buf: [expected.len]u8 = undefined;
    try t.expectEqualStrings(expected, expand(&buf, link, terms).?);
    try t.expect(expand(buf[0 .. buf.len - 1], link, terms) == null);
    try t.expect(expand(buf[0..20], link, terms) == null);
    try t.expect(expand(&buf, "https://{query}/", "x") == null);
}

test "empty arguments and plain links" {
    const t = std.testing;
    var buf: [64]u8 = undefined;
    const plain = "https://example.org/docs";
    try t.expectEqualStrings(plain, expand(&buf, plain, " \t").?);
    try t.expect(expand(&buf, plain, "extra") == null);
    try t.expectEqualStrings("https://x/?q=", expand(&buf, "https://x/?q={query}", "").?);
}
