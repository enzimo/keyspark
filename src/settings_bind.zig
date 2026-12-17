//! Live's answers to Settings. The box is one, its context set to the
//! Live that is showing the panel (one Nanolight runs).
const nanoui = @import("nanoui");
const shortcut = @import("shortcut.zig");
const account = @import("account.zig");
const app_keys = @import("app_keys.zig");
const folders = @import("folders.zig");
const rc = @import("command_live.zig");
const host_mod = @import("settings_host.zig");
const SettingsHost = host_mod.SettingsHost;
const main = @import("main.zig");
const version_built = @import("build_options").version;

pub var box: SettingsHost = .{
    .ctx = undefined,
    .choice = choice,
    .apply = main.applyChoice,
    .record = main.recordKey,
    .app_keys = appKeys,
    .bind_app = main.bindApp,
    .unbind_app = main.unbindApp,
    .folders = folderList,
    .add_folders = addFolders,
    .remove_folder = removeFolder,
    .folder_note = folderNote,
    .aliases = aliasList,
    .set_alias = setAlias,
    .remove_alias = removeAlias,
    .forget_aliases = forgetAliases,
    .alias_note = aliasNote,
    .login = main.loginItem,
    .suggest = suggest,
    .searches_out = searchesOut,
    .menu_bar = menuBar,
    .account = acct,
    .server = server,
    .set_server = setServer,
    .sync_name = syncName,
    .sync_note = syncNote,
    .user_code = userCode,
    .sign_in = signIn,
    .sign_out = signOut,
    .version = version,
    .ready = ready,
    .check = check,
    .restart = restart,
    .welcome = welcome,
    .quit = quit,
};

const Live = main.Live;

fn l(ctx: *anyopaque) *Live {
    return @ptrCast(@alignCast(ctx));
}

fn choice(ctx: *anyopaque) shortcut.Choice {
    return l(ctx).choice;
}

fn appKeys(ctx: *anyopaque) []const app_keys.Binding {
    return l(ctx).app_keys.slice();
}

fn folderList(ctx: *anyopaque) []const folders.Folder {
    return l(ctx).folders.slice();
}

fn aliasList(ctx: *anyopaque) []const @import("abbreviations.zig").Entry {
    return if (l(ctx).s.book) |b| b.entries.items else &.{};
}

fn aliasNote(ctx: *anyopaque) []const u8 {
    const live = l(ctx);
    if (live.alias_note.len > 0) return live.alias_note;
    return if (live.s.book != null and live.s.book.?.persist_failed) "Learned abbreviations could not be saved. Check that this computer's settings are writable." else "";
}

fn setAlias(ctx: *anyopaque, query: []const u8, item: @import("apps.zig").App) bool {
    const live = l(ctx);
    const b = live.s.book orelse return false;
    b.assign(query, item) catch |err| {
        live.alias_note = switch (err) {
            error.InvalidAbbreviation => "Use 1–64 characters without slashes or control characters.",
            error.TooManyAbbreviations => "Remove an abbreviation before adding another. The limit is 64.",
            else => "The abbreviation could not be saved. Try again.",
        };
        return false;
    };
    live.alias_note = "";
    live.folder_scan.restart();
    rc.rescan(live);
    return true;
}

fn removeAlias(ctx: *anyopaque, i: usize) void {
    const live = l(ctx);
    const b = live.s.book orelse return;
    b.forget(i) catch {
        live.alias_note = "The abbreviation list could not be saved.";
        return;
    };
    live.alias_note = "";
    live.folder_scan.restart();
    rc.rescan(live);
}

fn forgetAliases(ctx: *anyopaque) void {
    const live = l(ctx);
    if (live.s.book) |b| b.forgetLearned() catch {
        live.alias_note = "Learned abbreviations could not be cleared.";
        return;
    };
    live.alias_note = "Learned abbreviations cleared. Manual assignments are kept.";
    live.s.built = 1;
}

fn folderNote(ctx: *anyopaque) []const u8 {
    const live = l(ctx);
    return if (live.folder_note.len > 0) live.folder_note else live.folder_scan.note();
}

fn addFolders(ctx: *anyopaque) void {
    const live = l(ctx);
    if (live.picking_folders) return;
    live.picking_folders = true;
    // Defer the modal picker until after the current immediate-mode view pass
    // finishes so `NSOpenPanel.runModal()` never re-enters an open UI frame.
    nanoui.App.after(0, live, runAddFolders);
}

fn runAddFolders(ctx: ?*anyopaque) callconv(.c) void {
    const live = l(ctx.?);
    defer live.picking_folders = false;
    // Hide the launcher while the native modal picker owns focus, then restore
    // Settings with full focus once the picker closes.
    live.through.stop();
    if (live.window) |w| w.hide();
    defer if (live.window) |w| {
        if (@import("builtin").os.tag == .macos) {
            @import("panel_mac.zig").place(w);
            w.focus();
            @import("panel_mac.zig").shown(w);
        } else {
            w.show();
        }
        live.through.start();
        w.redraw();
    };
    if (@import("builtin").os.tag == .macos) {
        // Keyspark runs as an accessory app (no Dock icon); activating it
        // right before `runModal` ensures the folder picker opens in front.
        const objc = nanoui.objc;
        objc.msg(void, live.app.nsapp, "activateIgnoringOtherApps:", .{objc.YES});
    }
    const picked = nanoui.dialog.open(live.app.gpa, .{
        .title = "Folders to Search",
        .button = "Add Folders",
        .message = "Choose folders whose contents Keyspark should search, up to two levels deep.",
        .files = false,
        .directories = true,
        .multiple = true,
    }) catch {
        live.folder_note = "The folder picker could not open.";
        return;
    };
    const paths = picked orelse return;
    defer nanoui.dialog.freePaths(live.app.gpa, paths);
    const before = live.folders;
    var changed = false;
    live.folder_note = "";
    for (paths) |p| switch (live.folders.add(live.app.io, p)) {
        .added => changed = true,
        .duplicate => {},
        .full => live.folder_note = "You can search up to 32 folders. Remove one before adding another.",
        .invalid => live.folder_note = "Choose a folder rather than an app, package or unsupported path.",
        .unavailable => live.folder_note = "A selected folder could not be read. Check permissions and avoid symbolic links.",
    };
    if (changed) saveFolders(live, &before);
}

fn removeFolder(ctx: *anyopaque, i: usize) void {
    const live = l(ctx);
    const before = live.folders;
    live.folders.remove(i);
    live.folder_note = "";
    saveFolders(live, &before);
}

fn saveFolders(live: *Live, before: *const folders.Folders) void {
    live.folders.save(live.kv, live.app.gpa) catch {
        live.folders = before.*;
        live.folder_note = "The folder list could not be saved. Your previous list is still in use.";
        return;
    };
    live.folder_scan.invalidate();
    rc.rescan(live);
}

fn suggest(ctx: *anyopaque, on: bool) void {
    l(ctx).setSuggest(on);
}

fn searchesOut(ctx: *anyopaque, on: bool) void {
    l(ctx).setSearchesOut(on);
}

fn menuBar(ctx: *anyopaque, set: ?bool) bool {
    return l(ctx).menuBar(set);
}

fn acct(ctx: *anyopaque) account.State {
    return if (l(ctx).acct) |*a| a.state else .signed_out;
}

fn server(ctx: *anyopaque) []const u8 {
    return if (l(ctx).acct) |*a| a.base() else "";
}

fn setServer(ctx: *anyopaque, typed: []const u8) bool {
    return if (l(ctx).acct) |*a| a.setServer(typed) else false;
}

fn syncName(ctx: *anyopaque) []const u8 {
    return if (l(ctx).acct) |*a| a.name() else "";
}

fn syncNote(ctx: *anyopaque) []const u8 {
    return if (l(ctx).acct) |*a| a.note() else "";
}

fn userCode(ctx: *anyopaque) []const u8 {
    return if (l(ctx).acct) |*a| a.userCode() else "";
}

fn signIn(ctx: *anyopaque) void {
    if (l(ctx).acct) |*a| a.signIn();
}

fn signOut(ctx: *anyopaque) void {
    if (l(ctx).acct) |*a| a.signOut();
}

/// The version running: the updater's word, else the one built.
fn version(ctx: *anyopaque) []const u8 {
    const u = l(ctx).updater orelse return version_built;
    return if (u.current.len > 0) u.current else version_built;
}

fn ready(ctx: *anyopaque) ?[]const u8 {
    const u = l(ctx).updater orelse return null;
    return u.ready();
}

fn check(ctx: *anyopaque) void {
    if (l(ctx).updater) |u| u.checkNow();
}

fn restart(ctx: *anyopaque) void {
    l(ctx).restartForUpdate();
}

fn welcome(ctx: *anyopaque) void {
    l(ctx).startWelcome();
}

fn quit(ctx: *anyopaque) void {
    l(ctx).app.quit();
}
