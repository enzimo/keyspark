//! Preference keys kept in `nanoui.kv.Store` (`NSUserDefaults` on macOS,
//! `kv.json` on Windows and Linux), plus idempotent migration from legacy
//! `nanolight.*` keys so upgrades keep shortcuts, folders, abbreviations,
//! launch counts, and toggles intact.
const std = @import("std");
const nanoui = @import("nanoui");
const Provider = @import("integrations/types.zig").Provider;

pub const prefix = "keyspark.";
pub const legacy_prefix = "nanolight.";

pub const folders = prefix ++ "folders";
pub const hotkey = prefix ++ "hotkey";
pub const onboarded = prefix ++ "onboarded";
pub const launches = prefix ++ "launches";
pub const local_launches = prefix ++ "local-launches";
pub const suggest = prefix ++ "suggest";
pub const searches_out = prefix ++ "searches_out";
pub const menu_bar = prefix ++ "menu_bar";
pub const updated = prefix ++ "updated";
pub const sync_at = prefix ++ "sync.at";
pub const app_keys = prefix ++ "app_keys";
pub const system = prefix ++ "system";
pub const abbreviations = prefix ++ "abbreviations";
pub const favorites = prefix ++ "favorites.v1";
pub const panel_position = prefix ++ "panel_position";
pub const sync_server = prefix ++ "sync.server";
pub const account_name = prefix ++ "account.name";
pub const account_synced = prefix ++ "account.synced";
/// Retired key cleaned up on startup and Account.load.
pub const legacy_account_email = legacy_prefix ++ "account.email";

pub fn nativeEnabled(comptime provider_name: []const u8) []const u8 {
    return prefix ++ "native." ++ provider_name ++ ".enabled";
}

pub fn nativeEnabledBuf(buf: []u8, provider: Provider) ![]const u8 {
    return std.fmt.bufPrint(buf, prefix ++ "native.{s}.enabled", .{@tagName(provider)});
}

/// Maps a legacy `nanolight.<suffix>` key name to `keyspark.<suffix>`.
/// Returns null for non-legacy keys and retired keys.
pub fn mappedLegacyKey(buf: []u8, legacy_key: []const u8) ?[]const u8 {
    if (!std.mem.startsWith(u8, legacy_key, legacy_prefix)) return null;
    if (std.mem.eql(u8, legacy_key, legacy_account_email)) return null;
    const suffix = legacy_key[legacy_prefix.len..];
    if (suffix.len == 0) return null;
    return std.fmt.bufPrint(buf, "{s}{s}", .{ prefix, suffix }) catch null;
}

const suffixes = [_][]const u8{
    "folders",
    "hotkey",
    "onboarded",
    "launches",
    "local-launches",
    "suggest",
    "searches_out",
    "menu_bar",
    "updated",
    "sync.at",
    "app_keys",
    "system",
    "abbreviations",
    "favorites.v1",
    "panel_position",
    "sync.server",
    "account.name",
    "account.synced",
};

/// Migrates any legacy `nanolight.*` keys in `kv` to their `keyspark.*`
/// equivalents without overwriting existing `keyspark.*` values. Removes each
/// legacy key once the `keyspark.*` value is safely stored.
pub fn migrateStore(kv: nanoui.kv.Store, gpa: std.mem.Allocator) void {
    inline for (suffixes) |suffix| {
        migrateKey(kv, gpa, legacy_prefix ++ suffix, prefix ++ suffix);
    }
    inline for (@typeInfo(Provider).@"enum".field_names) |p| {
        migrateKey(kv, gpa, legacy_prefix ++ "native." ++ p ++ ".enabled", prefix ++ "native." ++ p ++ ".enabled");
    }
    if (kv.has(legacy_account_email)) kv.remove(legacy_account_email);
}

fn migrateKey(kv: nanoui.kv.Store, gpa: std.mem.Allocator, old_key: []const u8, new_key: []const u8) void {
    if (!kv.has(old_key)) return;
    if (kv.has(new_key)) {
        kv.remove(old_key);
        return;
    }
    const val = (kv.get(gpa, old_key) catch return) orelse return;
    defer gpa.free(val);
    kv.set(new_key, val) catch return;
    kv.remove(old_key);
}

test "migrateStore moves legacy nanolight.* keys to keyspark.* without clobbering newer values" {
    const t = std.testing;
    var mem: nanoui.kv.Memory = .{ .gpa = t.allocator };
    defer mem.deinit();
    const kv = mem.store();

    try kv.set("nanolight.folders", "[\"/Applications\",\"/Users/example/Downloads\"]");
    try kv.set("nanolight.hotkey", "opt_space");
    try kv.set("nanolight.onboarded", "1");
    try kv.set("nanolight.launches", "Safari\t4\n");
    try kv.set("nanolight.local-launches", "{\"/Users/example/Downloads\":2}");
    try kv.set("nanolight.suggest", "0");
    try kv.set("nanolight.searches_out", "1");
    try kv.set("nanolight.menu_bar", "0");
    try kv.set("nanolight.updated", "0.3.0");
    try kv.set("nanolight.sync.at", "12345");
    try kv.set("nanolight.app_keys", "[]");
    try kv.set("nanolight.system", "sleep\t1\n");
    try kv.set("nanolight.abbreviations", "{\"v\":1,\"entries\":[]}");
    try kv.set("nanolight.favorites.v1", "[]");
    try kv.set("nanolight.panel_position", "1 120 200");
    try kv.set("nanolight.sync.server", "https://sync.example.com");
    try kv.set("nanolight.account.name", "Example");
    try kv.set("nanolight.account.synced", "1");
    try kv.set("nanolight.account.email", "retired@example.invalid");
    try kv.set("nanolight.native.github.enabled", "0");
    // Pre-existing keyspark.* value must take precedence over a stale legacy key.
    try kv.set(suggest, "1");

    migrateStore(kv, t.allocator);

    const migrated_folders = (try kv.get(t.allocator, folders)).?;
    defer t.allocator.free(migrated_folders);
    try t.expectEqualStrings("[\"/Applications\",\"/Users/example/Downloads\"]", migrated_folders);

    const kept_suggest = (try kv.get(t.allocator, suggest)).?;
    defer t.allocator.free(kept_suggest);
    try t.expectEqualStrings("1", kept_suggest);

    const gh = (try kv.get(t.allocator, nativeEnabled("github"))).?;
    defer t.allocator.free(gh);
    try t.expectEqualStrings("0", gh);

    try t.expect(kv.has(hotkey));
    try t.expect(kv.has(onboarded));
    try t.expect(kv.has(launches));
    try t.expect(kv.has(local_launches));
    try t.expect(kv.has(searches_out));
    try t.expect(kv.has(menu_bar));
    try t.expect(kv.has(updated));
    try t.expect(kv.has(sync_at));
    try t.expect(kv.has(app_keys));
    try t.expect(kv.has(system));
    try t.expect(kv.has(abbreviations));
    try t.expect(kv.has(favorites));
    try t.expect(kv.has(panel_position));
    try t.expect(kv.has(sync_server));
    try t.expect(kv.has(account_name));
    try t.expect(kv.has(account_synced));

    try t.expect(!kv.has("nanolight.folders"));
    try t.expect(!kv.has("nanolight.hotkey"));
    try t.expect(!kv.has("nanolight.suggest"));
    try t.expect(!kv.has("nanolight.favorites.v1"));
    try t.expect(!kv.has("nanolight.panel_position"));
    try t.expect(!kv.has("nanolight.native.github.enabled"));
    try t.expect(!kv.has(legacy_account_email));

    // Re-running migration is a safe no-op.
    migrateStore(kv, t.allocator);
    const still_folders = (try kv.get(t.allocator, folders)).?;
    defer t.allocator.free(still_folders);
    try t.expectEqualStrings("[\"/Applications\",\"/Users/example/Downloads\"]", still_folders);
}

test "mappedLegacyKey translates nanolight.* keys and skips retired or foreign keys" {
    const t = std.testing;
    var buf: [128]u8 = undefined;
    try t.expectEqualStrings(folders, mappedLegacyKey(&buf, "nanolight.folders").?);
    try t.expectEqualStrings("keyspark.native.github.enabled", mappedLegacyKey(&buf, "nanolight.native.github.enabled").?);
    try t.expect(mappedLegacyKey(&buf, legacy_account_email) == null);
    try t.expect(mappedLegacyKey(&buf, "nanolight.") == null);
    try t.expect(mappedLegacyKey(&buf, "NSWindow Frame") == null);
}
