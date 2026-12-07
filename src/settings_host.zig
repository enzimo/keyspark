//! What the Settings screen (settings_view.zig) asks of the app: the
//! shortcut, the apps' shortcuts, opening at login, the sync server,
//! updates. Optional, like the panel's other host callbacks: tests, the
//! film and the promo draw Settings with defaults and call nothing.
const shortcut = @import("shortcut.zig");
const account = @import("account.zig");
const app_keys = @import("app_keys.zig");

/// What happened to a key recorded for an app.
pub const Bound = enum {
    /// Kept: pressed from any app, it opens the app.
    ok,
    /// It opens Nanolight itself.
    panel_key,
    /// Every place for one is taken (`app_keys.max`).
    full,
    /// The system wouldn't give it (another app registered it first).
    refused,
};

pub const SettingsHost = struct {
    ctx: *anyopaque,
    choice: *const fn (ctx: *anyopaque) shortcut.Choice,
    apply: *const fn (ctx: *anyopaque, c: shortcut.Choice) void,
    /// Starts or stops recording a key of one's own: the keys pressed go
    /// to `Settings.took`, not the panel (recorder.zig).
    record: *const fn (ctx: *anyopaque, on: bool) void,
    /// The apps' keys (app_keys.zig).
    app_keys: *const fn (ctx: *anyopaque) []const app_keys.Binding,
    /// `c` opens the app at `path` from now on.
    bind_app: *const fn (ctx: *anyopaque, c: shortcut.Choice, name: []const u8, path: []const u8) Bound,
    unbind_app: *const fn (ctx: *anyopaque, i: usize) void,
    /// Folder paths are local to this computer, never part of sync.
    folders: ?*const fn (ctx: *anyopaque) []const @import("folders.zig").Folder = null,
    add_folders: ?*const fn (ctx: *anyopaque) void = null,
    remove_folder: ?*const fn (ctx: *anyopaque, i: usize) void = null,
    folder_note: ?*const fn (ctx: *anyopaque) []const u8 = null,
    aliases: ?*const fn (ctx: *anyopaque) []const @import("abbreviations.zig").Entry = null,
    set_alias: ?*const fn (ctx: *anyopaque, query: []const u8, item: @import("apps.zig").App) bool = null,
    remove_alias: ?*const fn (ctx: *anyopaque, i: usize) void = null,
    forget_aliases: ?*const fn (ctx: *anyopaque) void = null,
    alias_note: ?*const fn (ctx: *anyopaque) []const u8 = null,
    /// Whether it opens at login; `set` changes it first.
    login: *const fn (ctx: *anyopaque, set: ?bool) bool,
    /// Google's suggestions turned on or off in Settings.
    suggest: *const fn (ctx: *anyopaque, on: bool) void,
    /// Return sends Google searches to the browser (on) or the panel.
    searches_out: *const fn (ctx: *anyopaque, on: bool) void,
    /// Whether the menu bar icon shows; `set` changes it first.
    menu_bar: *const fn (ctx: *anyopaque, set: ?bool) bool,
    account: *const fn (ctx: *anyopaque) account.State,
    /// The sync server's address as kept ("" before one is typed).
    server: *const fn (ctx: *anyopaque) []const u8,
    /// Keeps the address typed; false when it isn't one (`sync_note` says).
    set_server: *const fn (ctx: *anyopaque, typed: []const u8) bool,
    /// What the server calls itself, once signed in.
    sync_name: *const fn (ctx: *anyopaque) []const u8,
    /// What went wrong with syncing last ("" when nothing did).
    sync_note: *const fn (ctx: *anyopaque) []const u8,
    /// The code the server's approval page shows, while waiting on it.
    user_code: *const fn (ctx: *anyopaque) []const u8,
    sign_in: *const fn (ctx: *anyopaque) void,
    sign_out: *const fn (ctx: *anyopaque) void,
    /// The version running, and a newer one waiting (else null).
    version: *const fn (ctx: *anyopaque) []const u8,
    ready: *const fn (ctx: *anyopaque) ?[]const u8,
    check: *const fn (ctx: *anyopaque) void,
    restart: *const fn (ctx: *anyopaque) void,
    welcome: *const fn (ctx: *anyopaque) void,
    quit: *const fn (ctx: *anyopaque) void,
};
