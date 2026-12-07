//! Settings, in the panel itself: the shortcut, Google's suggestions and
//! where searches open, opening at login, the menu bar icon, the apps'
//! own shortcuts, syncing through a server of one's own, updates. The same
//! glass, the same rows. Esc goes back to search; ↑/↓ move, Return and
//! Space do the row. The shortcut is one of four, or any key recorded with
//! ⌘, ⌥ or ⌃ (the last chip). Without a host (tests, the film) it still
//! draws, and changes nothing the app keeps.
const std = @import("std");
const font = @import("font.zig");
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const motion = ui.motion;
const panel = @import("view.zig");
const shortcut = @import("shortcut.zig");
const account = @import("account.zig");
const app_keys = @import("app_keys.zig");
const folders = @import("folders.zig");
const abbreviations = @import("abbreviations.zig");
const apps = @import("apps.zig");
const host_mod = @import("settings_host.zig");
const SettingsHost = host_mod.SettingsHost;
const motions = @import("motions.zig");
const Choice = shortcut.Choice;
const Palette = panel.Palette;
const mac = @import("builtin").os.tag == .macos;

const RowKind = enum { choice, suggest, browser, login, menu_bar, app_key, add_app_key, folder, add_folders, alias, add_alias, alias_query, save_alias, forget_aliases, server, sync, updates, welcome, quit };

/// A row Return and Space can act on; `i` is an app key's place.
const Row = struct {
    kind: RowKind,
    i: usize = 0,

    fn eql(a: Row, b: Row) bool {
        return a.kind == b.kind and a.i == b.i;
    }
};

const max_rows = 22 + app_keys.max + folders.max + abbreviations.max_manual;

/// The window's height: what doesn't fit scrolls.
pub const height: f32 = panel.max_height;

pub const Settings = struct {
    open: bool = false,
    sel: usize = 0,
    /// Return already handled for this key event (a frame may draw twice).
    took_return: bool = false,
    choice: Choice = .cmd_space,
    /// The last chip's key, recorded (this run or before), if any.
    custom: ?Choice = null,
    /// Waiting for a key to be pressed for the last chip; the one pressed
    /// last wasn't fit (no ⌘, ⌥ or ⌃).
    recording: bool = false,
    refused: bool = false,
    suggest: bool = true,
    /// Return sends searches to the browser (`Nanolight.searches_out`).
    browser: bool = false,
    login: bool = false,
    menu_bar: bool = true,
    /// The apps' keys (app_keys.zig), as the host keeps them.
    bindings: []const app_keys.Binding = &.{},
    folders: []const folders.Folder = &.{},
    folder_note: []const u8 = "",
    can_add_folders: bool = false,
    aliases: []const abbreviations.Entry = &.{},
    can_alias: bool = false,
    alias_editing: bool = false,
    alias_focused: bool = false,
    alias_query: ui.TextBuffer = .{},
    alias_name: [512]u8 = undefined,
    alias_name_len: usize = 0,
    alias_path: [4096]u8 = undefined,
    alias_path_len: usize = 0,
    alias_kind: apps.Kind = .app,
    alias_note: []const u8 = "",
    /// Waiting for a key for the app chosen in the panel (`chooseApp`).
    app_recording: bool = false,
    app_refused: bool = false,
    app_name_buf: [96]u8 = undefined,
    app_name_len: usize = 0,
    app_path_buf: [1024]u8 = undefined,
    app_path_len: usize = 0,
    /// Why the last key recorded for an app wasn't kept ("" when it was).
    app_note: []const u8 = "",
    account: account.State = .signed_out,
    /// The sync server's address, as typed; filled from the host's as
    /// Settings opens.
    server: ui.TextBuffer = .{},
    server_seeded: bool = false,
    server_focused: bool = false,
    sync_name: []const u8 = "",
    sync_note: []const u8 = "",
    user_code: []const u8 = "",
    /// The version running (the host says; "" without one).
    version: []const u8 = "",
    /// The selected row's box (last frame), and whether the keys just
    /// moved the selection: then it is scrolled into view.
    sel_id: u64 = 0,
    sel_drawn: usize = 0,
    follow_sel: bool = false,
    ready: ?[]const u8 = null,

    pub fn show(s: *Settings) void {
        s.open = true;
        s.sel = 0;
        s.server_seeded = false;
    }

    pub fn hide(s: *Settings) void {
        s.open = false;
        s.recording = false;
        s.app_recording = false;
        s.server_focused = false;
        s.alias_editing = false;
        s.alias_focused = false;
    }

    fn hooks(s: *Settings, n: *panel.Nanolight) ?*const SettingsHost {
        _ = s;
        const h = n.host orelse return null;
        return h.settings;
    }

    fn pull(s: *Settings, n: *panel.Nanolight) void {
        s.suggest = n.suggest_on;
        s.browser = n.searches_out;
        const h = s.hooks(n) orelse return;
        s.menu_bar = h.menu_bar(h.ctx, null);
        s.choice = h.choice(h.ctx);
        if (s.choice.preset() == null) s.custom = s.choice;
        s.bindings = h.app_keys(h.ctx);
        s.folders = if (h.folders) |f| f(h.ctx) else &.{};
        s.folder_note = if (h.folder_note) |f| f(h.ctx) else "";
        s.can_add_folders = h.add_folders != null;
        s.aliases = if (h.aliases) |f| f(h.ctx) else &.{};
        s.can_alias = h.set_alias != null;
        s.alias_note = if (h.alias_note) |f| f(h.ctx) else "";
        s.login = h.login(h.ctx, null);
        s.account = h.account(h.ctx);
        if (!s.server_seeded) {
            s.server.set(h.server(h.ctx));
            s.server_seeded = true;
        }
        s.sync_name = h.sync_name(h.ctx);
        s.sync_note = h.sync_note(h.ctx);
        s.user_code = h.user_code(h.ctx);
        s.version = h.version(h.ctx);
        s.ready = h.ready(h.ctx);
    }

    pub fn view(s: *Settings, c: *ui.Context, n: *panel.Nanolight, p: Palette) void {
        s.pull(n);
        var buf: [max_rows]Row = undefined;
        const rows = s.rowList(&buf);
        if (s.sel >= rows.len) s.sel = rows.len - 1;
        s.keys(c, n, rows);
        ui.key(c, "settings");
        const f = motion.frame(c, .{ .initial = .{ .opacity = 0, .x = 14 }, .transition = .{ .spring = panel.spring } });
        const page = ui.div(c).column().wFull().grow().motion(f);
        defer page.end();
        head(c, p);
        s.body(c, n, p, rows);
        foot(c, p);
    }

    fn head(c: *ui.Context, p: Palette) void {
        const bar = ui.div(c).row().wFull().h(panel.header_h).px(16).gap(10).itemsCenter();
        defer bar.end();
        const badge = ui.div(c).size(28, 28).rounded(8).center().bg(p.tile);
        ui.icon(c, "gearshape", .{ .size = 15, .weight = .medium, .color = p.text });
        badge.end();
        ui.text(c, "Settings", .{ .size = 18, .weight = .semibold, .color = p.text, .tracking = -0.2 });
    }

    fn body(s: *Settings, c: *ui.Context, n: *panel.Nanolight, p: Palette, rows: []const Row) void {
        const col = ui.div(c).column().wFull().px(20).pt(2).pb(6).gap(10).grow().scrollY();
        defer col.end();
        s.reveal(c, col.id());
        label(c, p, "Open Keyspark with");
        s.choices(c, n, p);
        label(c, p, "Search");
        s.switchRow(c, n, p, rows, .suggest, "Google Suggestions");
        if (mac) s.switchRow(c, n, p, rows, .browser, "Open Searches in Browser");
        label(c, p, "This " ++ @import("results.zig").machine);
        s.switchRow(c, n, p, rows, .login, "Open at Login");
        if (mac) s.switchRow(c, n, p, rows, .menu_bar, "Show in Menu Bar");
        if (mac) {
            label(c, p, "App Shortcuts");
            s.appKeys(c, n, p, rows);
        }
        if (s.can_add_folders) {
            label(c, p, "Folders to Search");
            s.folderList(c, n, p, rows);
        }
        if (s.can_alias) {
            label(c, p, "Abbreviations");
            s.aliasList(c, n, p, rows);
        }
        label(c, p, if (mac) "Sync Across Macs" else "Sync Across Computers");
        s.sync(c, n, p, rows);
        label(c, p, "Updates");
        s.updates(c, n, p, rows);
        s.button(c, n, p, rows, .{ .kind = .welcome }, "Show Welcome Again");
        s.button(c, n, p, rows, .{ .kind = .quit }, "Quit Keyspark");
    }

    /// Scrolls the selected row into view after ↑/↓ moved to it (its box
    /// and the list's as last drawn).
    fn reveal(s: *Settings, c: *ui.Context, list_id: u64) void {
        if (!s.follow_sel) return;
        // The row's box is known once it has been drawn selected.
        if (s.sel_drawn != s.sel) {
            c.changed = true;
            return;
        }
        const box = c.prev_rects.get(list_id) orelse return;
        const r = c.prev_rects.get(s.sel_id) orelse return;
        s.follow_sel = false;
        const cur = c.scroll.get(list_id) orelse 0;
        var next = cur;
        if (r.y + r.h > box.y + box.h) next = cur + (r.y + r.h - (box.y + box.h)) + 8;
        if (r.y < box.y) next = @max(0, cur - (box.y - r.y) - 8);
        if (next == cur) return;
        c.scroll.put(c.gpa, list_id, next) catch return;
        c.changed = true;
    }

    fn markSel(s: *Settings, id: u64) void {
        s.sel_id = id;
        s.sel_drawn = s.sel;
    }

    fn label(c: *ui.Context, p: Palette, name: []const u8) void {
        ui.text(c, name, .{ .size = 11.5, .weight = .semibold, .color = p.sub.alpha(0.85) });
    }

    fn choices(s: *Settings, c: *ui.Context, n: *panel.Nanolight, p: Palette) void {
        const row = ui.div(c).row().gap(8);
        defer row.end();
        if (s.sel == 0) s.markSel(row.id());
        for (Choice.all) |ch| {
            ui.key(c, c.print("key-{d}-{d}", .{ ch.code, ch.mods }));
            const on = ch.eql(s.choice) and !s.recording;
            const b = ui.div(c).row().h(36).px(14).itemsCenter().rounded(10).control()
                .bg(if (on) p.sel else p.tile.alpha(0.5)).border(if (on) p.text.alpha(0.35) else p.rim);
            defer b.end();
            if (b.clicked()) s.pick(n, ch);
            font.keys(c, c.print("{f}", .{ch}), .{ .size = 13.5, .weight = if (on) .semibold else .medium, .color = if (on) p.text else p.sub });
        }
        // One's own: the key recorded, or a press away (on the Mac, where
        // Carbon takes any key; a PC keeps to the four).
        if (!mac) return;
        ui.key(c, "key-own");
        const on = s.recording or (s.custom != null and s.custom.?.eql(s.choice));
        const b = ui.div(c).row().h(36).px(14).gap(6).itemsCenter().rounded(10).control()
            .bg(if (on) p.sel else p.tile.alpha(0.5)).border(if (on) p.text.alpha(0.35) else p.rim);
        defer b.end();
        if (b.clicked()) s.record(n, !s.recording);
        const text = if (s.refused) "Add ⌘, ⌥ or ⌃" else if (s.recording) "Type a shortcut" else if (s.custom) |k| c.print("{f}", .{k}) else "Record…";
        font.keys(c, text, .{ .size = 13.5, .weight = if (on) .semibold else .medium, .color = if (on) p.text else p.sub });
        if (s.recording) font.kbd(c, "esc");
    }

    /// Starts or stops waiting for a key of one's own.
    fn record(s: *Settings, n: *panel.Nanolight, on: bool) void {
        if (on and s.app_recording) s.recordApp(n, false);
        s.recording = on;
        s.refused = false;
        const h = s.hooks(n) orelse return;
        h.record(h.ctx, on);
    }

    /// Starts or stops waiting for a key for the app chosen.
    fn recordApp(s: *Settings, n: *panel.Nanolight, on: bool) void {
        if (on and s.recording) s.record(n, false);
        s.app_recording = on;
        s.app_refused = false;
        const h = s.hooks(n) orelse return;
        h.record(h.ctx, on);
    }

    /// A key pressed while recording: kept and used, or not.
    pub fn took(s: *Settings, n: *panel.Nanolight, r: shortcut.Recorded) void {
        if (s.app_recording) return s.tookForApp(n, r);
        if (!s.recording) return;
        switch (r) {
            .unusable => s.refused = true,
            .cancel => s.record(n, false),
            .key => |k| {
                s.record(n, false);
                s.custom = k;
                s.pick(n, k);
            },
        }
    }

    fn tookForApp(s: *Settings, n: *panel.Nanolight, r: shortcut.Recorded) void {
        switch (r) {
            .unusable => s.app_refused = true,
            .cancel => s.recordApp(n, false),
            .key => |k| {
                s.recordApp(n, false);
                const h = s.hooks(n) orelse return;
                const name = s.app_name_buf[0..s.app_name_len];
                s.app_note = switch (h.bind_app(h.ctx, k, name, s.app_path_buf[0..s.app_path_len])) {
                    .ok => "",
                    .panel_key => "That key opens Keyspark; choose another.",
                    .full => "Every place for an app shortcut is taken; remove one first.",
                    .refused => "macOS wouldn't give that key; another app may have it.",
                };
            },
        }
    }

    /// The app chosen in the panel (`Nanolight.picking`): Settings again,
    /// waiting for its key.
    pub fn chooseApp(s: *Settings, n: *panel.Nanolight, name: []const u8, path: []const u8) void {
        if (path.len > s.app_path_buf.len) return;
        s.app_name_len = @min(name.len, s.app_name_buf.len);
        @memcpy(s.app_name_buf[0..s.app_name_len], name[0..s.app_name_len]);
        s.app_path_len = path.len;
        @memcpy(s.app_path_buf[0..path.len], path);
        s.app_note = "";
        s.show();
        // The row to come back to: "Add App Shortcut…".
        var buf: [max_rows]Row = undefined;
        for (s.rowList(&buf), 0..) |r, i| if (r.kind == .add_app_key) {
            s.sel = i;
        };
        s.recordApp(n, true);
    }

    fn pick(s: *Settings, n: *panel.Nanolight, ch: Choice) void {
        if (s.recording) s.record(n, false);
        s.choice = ch;
        const h = s.hooks(n) orelse return;
        h.apply(h.ctx, ch);
    }

    fn switchRow(s: *Settings, c: *ui.Context, n: *panel.Nanolight, p: Palette, rows: []const Row, kind: RowKind, title: []const u8) void {
        const on = isSel(rows, s.sel, .{ .kind = kind });
        const d = ui.div(c).row().wFull().h(36).px(4).gap(10).itemsCenter().rounded(10).control().bg(if (on) p.sel else p.fill.alpha(0));
        defer d.end();
        if (on) s.markSel(d.id());
        if (d.clicked()) s.flip(n, kind);
        ui.text(c, title, .{ .size = 13.5, .weight = .medium, .color = p.text });
        ui.spacer(c);
        mark(c, p, switch (kind) {
            .suggest => s.suggest,
            .browser => s.browser,
            .login => s.login,
            .menu_bar => s.menu_bar,
            else => false,
        });
    }

    /// A quiet on/off mark. Not `ui.toggle`: that flips on its own click,
    /// and this row already does.
    fn mark(c: *ui.Context, p: Palette, on: bool) void {
        const ok = c.theme.success;
        // The knob glides across and the track tints with it (motions.toggle);
        // drawn where it is, at once, as Settings opens.
        const t = motions.amount(c, "knob", on, motions.toggle);
        const d = ui.div(c).row().w(40).h(24).px(2).itemsCenter().roundedFull().bg(ui.motion.effects.mix(p.tile, ok, t));
        defer d.end();
        // On: the knob at the right, as the system's switches have it.
        ui.div(c).size(20, 20).roundedFull().bg(ui.Color.white).offset(16 * t, 0).end();
    }

    fn flip(s: *Settings, n: *panel.Nanolight, kind: RowKind) void {
        const h = s.hooks(n);
        switch (kind) {
            .suggest => {
                n.suggest_on = !n.suggest_on;
                s.suggest = n.suggest_on;
                n.built = 1;
                if (h) |host| host.suggest(host.ctx, s.suggest);
            },
            .browser => {
                n.searches_out = !n.searches_out;
                s.browser = n.searches_out;
                if (h) |host| host.searches_out(host.ctx, s.browser);
            },
            .login => {
                const next = !s.login;
                s.login = if (h) |host| host.login(host.ctx, next) else next;
            },
            .menu_bar => {
                const next = !s.menu_bar;
                s.menu_bar = if (h) |host| host.menu_bar(host.ctx, next) else next;
            },
            else => {},
        }
    }

    /// Each app's key, then a row to add one: chosen in the panel, then
    /// recorded here.
    fn appKeys(s: *Settings, c: *ui.Context, n: *panel.Nanolight, p: Palette, rows: []const Row) void {
        for (s.bindings, 0..) |*b, i| {
            const r: Row = .{ .kind = .app_key, .i = i };
            const on = isSel(rows, s.sel, r);
            ui.key(c, c.print("app-key-{d}", .{i}));
            const d = ui.div(c).row().wFull().h(36).px(4).gap(10).itemsCenter().rounded(10).bg(if (on) p.sel else p.fill.alpha(0));
            defer d.end();
            if (on) s.markSel(d.id());
            {
                const cap = ui.div(c).row().h(26).px(10).itemsCenter().rounded(7).bg(p.tile.alpha(0.6)).border(p.rim);
                defer cap.end();
                ui.text(c, c.print("{f}", .{b.choice}), .{ .size = 12.5, .weight = .semibold, .color = p.text });
            }
            ui.text(c, b.name(), .{ .size = 13.5, .weight = .medium, .color = p.text, .truncate = .ellipsis });
            ui.spacer(c);
            ui.key(c, c.print("app-key-remove-{d}", .{i}));
            const x = ui.div(c).row().h(26).px(10).gap(6).itemsCenter().rounded(7).control().hover(p.tile);
            defer x.end();
            if (x.clicked()) s.activate(n, r);
            ui.text(c, "Remove", .{ .size = 12, .color = p.sub });
            if (on) font.kbd(c, "↩");
        }
        const add: Row = .{ .kind = .add_app_key };
        const text = if (s.app_recording)
            (if (s.app_refused) "Add ⌘, ⌥ or ⌃" else c.print("Type a shortcut for {s}", .{s.app_name_buf[0..s.app_name_len]}))
        else
            "Add App Shortcut…";
        s.button(c, n, p, rows, add, text);
        if (s.app_note.len > 0) ui.text(c, s.app_note, .{ .size = 11.5, .color = c.theme.danger });
    }

    fn sync(s: *Settings, c: *ui.Context, n: *panel.Nanolight, p: Palette, rows: []const Row) void {
        switch (s.account) {
            .signed_out, .starting => {
                const on = isSel(rows, s.sel, .{ .kind = .server });
                ui.key(c, "server");
                const line = ui.div(c).row().wFull().gap(10).itemsCenter().px(4).rounded(10).bg(if (on and !s.server_focused) p.sel else p.fill.alpha(0));
                defer line.end();
                if (on) s.markSel(line.id());
                ui.text(c, "Server", .{ .size = 13.5, .weight = .medium, .color = p.text });
                const r = ui.textField(c, &s.server, .{
                    .width = .fill,
                    .size = 13.5,
                    .placeholder = "https://sync.example.com",
                    .placeholder_color = p.sub.alpha(0.7),
                    .color = p.text,
                });
                s.server_focused = r.focused;
            },
            .waiting => {
                const text = if (s.user_code.len > 0) c.print("Approve in your browser; the page shows {s}", .{s.user_code}) else "Approve in your browser…";
                ui.text(c, text, .{ .size = 13.5, .weight = .medium, .color = p.text });
            },
            .signed_in => {
                ui.textf(c, .{ .size = 13.5, .weight = .medium, .color = p.text, .truncate = .ellipsis }, "Synced with {s}", .{s.sync_name});
            },
        }
        s.button(c, n, p, rows, .{ .kind = .sync }, switch (s.account) {
            .signed_out => "Connect",
            .starting => "Connecting…",
            .waiting => "Cancel",
            .signed_in => "Sign Out",
        });
        if (s.sync_note.len > 0) ui.text(c, s.sync_note, .{ .size = 11.5, .color = c.theme.danger });
        if (s.account == .signed_out and s.sync_note.len == 0)
            ui.text(c, "Your own server keeps the key, the suggestions setting and how often apps are opened (server/README.md).", .{ .size = 11.5, .color = p.sub.alpha(0.75) });
    }

    fn folderList(s: *Settings, c: *ui.Context, n: *panel.Nanolight, p: Palette, rows: []const Row) void {
        ui.text(c, "Search each folder and two levels of contents. Links, hidden items and package contents are skipped.", .{ .size = 11.5, .color = p.sub, .wrap = true });
        for (s.folders, 0..) |*f, i| {
            const r: Row = .{ .kind = .folder, .i = i };
            const on = isSel(rows, s.sel, r);
            ui.key(c, c.print("folder-{d}", .{i}));
            const d = ui.div(c).row().wFull().h(36).px(4).gap(10).itemsCenter().rounded(10).bg(if (on) p.sel else p.fill.alpha(0));
            defer d.end();
            if (on) s.markSel(d.id());
            ui.icon(c, "folder", .{ .size = 16, .color = p.sub });
            {
                const title = ui.div(c).grow().minW(0);
                defer title.end();
                ui.text(c, f.path(), .{ .size = 12.5, .color = p.text, .truncate = .ellipsis });
            }
            ui.key(c, c.print("folder-remove-{d}", .{i}));
            const x = ui.div(c).row().h(26).px(10).gap(6).itemsCenter().rounded(7).control().hover(p.tile);
            defer x.end();
            if (x.clicked()) s.activate(n, r);
            ui.text(c, "Remove", .{ .size = 12, .color = p.sub });
            if (on) font.kbd(c, "↩");
        }
        s.button(c, n, p, rows, .{ .kind = .add_folders }, "Add Folders…");
        if (s.folder_note.len > 0) ui.text(c, s.folder_note, .{ .size = 11.5, .color = p.sub, .wrap = true });
    }

    fn connect(s: *Settings, n: *panel.Nanolight) void {
        const h = s.hooks(n) orelse return;
        if (!h.set_server(h.ctx, s.server.text())) return;
        s.server_seeded = false;
        h.sign_in(h.ctx);
    }

    pub fn chooseAlias(s: *Settings, n: *panel.Nanolight, item: apps.App, query: []const u8) void {
        if (item.path.len >= s.alias_path.len or item.name.len > s.alias_name.len) return;
        // All inputs may point into a directory result or the query field.
        // Copy them before switching views or asking the host to save.
        @memcpy(s.alias_path[0..item.path.len], item.path);
        @memcpy(s.alias_name[0..item.name.len], item.name);
        s.alias_path_len = item.path.len;
        s.alias_name_len = item.name.len;
        s.alias_kind = item.kind;
        s.alias_query.set(if (query.len <= 64) query else "");
        s.show();
        s.alias_editing = true;
        s.alias_focused = false;
        s.alias_query.focus();
        s.pull(n);
        var buf: [max_rows]Row = undefined;
        for (s.rowList(&buf), 0..) |r, i| if (r.kind == .alias_query) {
            s.sel = i;
            s.follow_sel = true;
            break;
        };
    }

    fn saveAlias(s: *Settings, n: *panel.Nanolight) void {
        const h = s.hooks(n) orelse return;
        const set = h.set_alias orelse return;
        if (!set(h.ctx, s.alias_query.text(), .{ .name = s.alias_name[0..s.alias_name_len], .path = s.alias_path[0..s.alias_path_len], .folder = "", .kind = s.alias_kind })) return;
        s.alias_editing = false;
        s.alias_focused = false;
        n.built = 1;
    }

    fn aliasList(s: *Settings, c: *ui.Context, n: *panel.Nanolight, p: Palette, rows: []const Row) void {
        ui.text(c, "Tab and Return teach each abbreviation. Manual assignments always come first and stay on this computer.", .{ .size = 11.5, .color = p.sub, .wrap = true });
        for (s.aliases, 0..) |entry, i| {
            if (!entry.manual) continue;
            const r: Row = .{ .kind = .alias, .i = i };
            const on = isSel(rows, s.sel, r);
            ui.key(c, c.print("alias-{d}", .{i}));
            const row = ui.div(c).row().wFull().h(44).px(4).gap(10).itemsCenter().rounded(10).bg(if (on) p.sel else p.fill.alpha(0));
            defer row.end();
            if (on) s.markSel(row.id());
            ui.text(c, c.print("{s}", .{entry.query}), .{ .size = 12.5, .weight = .semibold, .color = p.text });
            {
                const title = ui.div(c).column().grow().minW(0).gap(2);
                defer title.end();
                ui.text(c, c.print("{s}", .{entry.name}), .{ .size = 12.5, .color = p.text, .truncate = .ellipsis });
                ui.text(c, c.print("{s}", .{entry.target}), .{ .size = 10.5, .color = p.sub, .truncate = .ellipsis });
            }
            ui.key(c, c.print("alias-remove-{d}", .{i}));
            const remove = ui.div(c).row().h(26).px(10).rounded(7).control().hover(p.tile);
            defer remove.end();
            ui.text(c, "Remove", .{ .size = 12, .color = p.sub });
            if (remove.clicked()) {
                s.activate(n, r);
                return;
            }
        }
        if (s.alias_editing) {
            ui.text(c, c.print("Abbreviation for {s}", .{s.alias_name[0..s.alias_name_len]}), .{ .size = 13, .weight = .medium, .color = p.text, .truncate = .ellipsis });
            ui.key(c, "alias-query");
            const line = ui.div(c).row().wFull().px(4).itemsCenter();
            if (isSel(rows, s.sel, .{ .kind = .alias_query })) s.markSel(line.id());
            const result = ui.textField(c, &s.alias_query, .{ .width = .fill, .size = 14, .placeholder = "e.g. app or hlm", .color = p.text });
            s.alias_focused = result.focused;
            line.end();
            s.button(c, n, p, rows, .{ .kind = .save_alias }, "Save Abbreviation");
        } else s.button(c, n, p, rows, .{ .kind = .add_alias }, "Add Abbreviation…");
        s.button(c, n, p, rows, .{ .kind = .forget_aliases }, "Forget Learned Abbreviations");
        if (s.alias_note.len > 0) ui.text(c, s.alias_note, .{ .size = 11.5, .color = p.sub, .wrap = true });
    }

    fn updates(s: *Settings, c: *ui.Context, n: *panel.Nanolight, p: Palette, rows: []const Row) void {
        ui.textf(c, .{ .size = 12.5, .color = p.sub }, "Keyspark {s}", .{if (s.version.len > 0) s.version else "(development build)"});
        const text = if (s.ready) |v| c.print("Restart to Update to {s}", .{v}) else "Check for Updates";
        s.button(c, n, p, rows, .{ .kind = .updates }, text);
    }

    fn button(s: *Settings, c: *ui.Context, n: *panel.Nanolight, p: Palette, rows: []const Row, r: Row, text: []const u8) void {
        const on = isSel(rows, s.sel, r);
        ui.key(c, @tagName(r.kind));
        const d = ui.div(c).row().wFull().h(36).px(12).gap(8).itemsCenter().rounded(10).control()
            .bg(if (on) p.sel else p.tile.alpha(0.45)).border(p.rim);
        defer d.end();
        if (on) s.markSel(d.id());
        if (d.clicked()) s.activate(n, r);
        ui.text(c, text, .{ .size = 13.5, .weight = .medium, .color = p.text });
        ui.spacer(c);
        if ((r.kind == .add_app_key and s.app_recording) or (r.kind == .choice and s.recording)) font.kbd(c, "esc") else if (on) font.kbd(c, "↩");
    }

    fn foot(c: *ui.Context, p: Palette) void {
        ui.div(c).wFull().h(1).bg(p.hair).end();
        const bar = ui.div(c).row().wFull().h(panel.footer_h).px(16).gap(8).itemsCenter();
        defer bar.end();
        ui.text(c, "Back", .{ .size = 12, .color = p.sub.alpha(0.8) });
        font.kbd(c, "esc");
    }

    fn keys(s: *Settings, c: *ui.Context, n: *panel.Nanolight, rows: []const Row) void {
        const S = ui.Shortcut;
        if (c.shortcut(.{ .key = S.escape })) {
            if (s.app_recording) s.recordApp(n, false);
            s.hide();
            n.query.focus();
            return;
        }
        if (!s.returned(c)) s.took_return = false;
        // Typing an address: the keys are the field's (Return connects).
        if (s.server_focused or s.alias_focused) return;
        if (c.shortcut(.{ .key = S.down }) or c.shortcut(.{ .key = 'n', .ctrl = true })) {
            s.sel = (s.sel + 1) % rows.len;
            s.follow_sel = true;
        }
        if (c.shortcut(.{ .key = S.up }) or c.shortcut(.{ .key = 'p', .ctrl = true })) {
            s.sel = (s.sel + rows.len - 1) % rows.len;
            s.follow_sel = true;
        }
        if (c.shortcut(.{ .key = S.left })) s.nudge(n, rows, -1);
        if (c.shortcut(.{ .key = S.right })) s.nudge(n, rows, 1);
        // Space is also typed into the field once Settings closes; only
        // Return and Space while this view has the keys.
        if (c.shortcut(.{ .key = ' ' })) s.activate(n, rows[s.sel]);
    }

    /// Settings in place of the rows, the panel's height following them.
    pub fn inPanel(s: *Settings, c: *ui.Context, n: *panel.Nanolight, p: Palette) void {
        // Return is the field's command, or a key. One event, one act.
        if (s.returned(c) and !s.took_return) {
            s.took_return = true;
            if (s.alias_focused) s.saveAlias(n) else if (s.server_focused) s.connect(n) else s.activateSelected(n);
        }
        const h = n.follow(c, height);
        const box = ui.div(c).column().wFull().h(h).clip();
        defer box.end();
        s.view(c, n, p);
    }

    /// Return, as a key or as the field's newline command.
    pub fn returned(s: *Settings, c: *ui.Context) bool {
        _ = s;
        if (c.input.key == .enter) return true;
        for (c.input.ops) |op| if (op == .command and op.command == .insert_newline) return true;
        return false;
    }

    /// Return on the selected row. The field would have taken it.
    pub fn activateSelected(s: *Settings, n: *panel.Nanolight) void {
        s.pull(n);
        var buf: [max_rows]Row = undefined;
        const rows = s.rowList(&buf);
        if (s.sel >= rows.len) return;
        s.activate(n, rows[s.sel]);
    }

    fn nudge(s: *Settings, n: *panel.Nanolight, rows: []const Row, dir: i8) void {
        if (rows[s.sel].kind != .choice) return;
        s.pick(n, s.choice.step(dir));
    }

    fn activate(s: *Settings, n: *panel.Nanolight, r: Row) void {
        const h = s.hooks(n);
        switch (r.kind) {
            // ←/→ step through the four; Return records one's own.
            .choice => if (mac) s.record(n, !s.recording) else s.pick(n, s.choice.step(1)),
            .suggest, .browser, .login, .menu_bar => s.flip(n, r.kind),
            .app_key => if (h) |host| {
                host.unbind_app(host.ctx, r.i);
                s.app_note = "";
            },
            .add_app_key => {
                if (s.app_recording) return s.recordApp(n, false);
                // The app is chosen in the panel's search, as it opens apps.
                s.hide();
                n.pickApp();
            },
            .folder => if (h) |host| if (host.remove_folder) |f| f(host.ctx, r.i),
            .add_folders => {
                // Key capture belongs to this Settings page. It must not
                // intercept typing or shortcuts in the native picker.
                if (s.recording) s.record(n, false);
                if (s.app_recording) s.recordApp(n, false);
                if (h) |host| if (host.add_folders) |f| f(host.ctx);
            },
            .alias => if (h) |host| if (host.remove_alias) |f| f(host.ctx, r.i),
            .add_alias => {
                if (s.recording) s.record(n, false);
                if (s.app_recording) s.recordApp(n, false);
                s.hide();
                n.pickAlias();
            },
            .alias_query => s.alias_query.focus(),
            .save_alias => s.saveAlias(n),
            .forget_aliases => if (h) |host| if (host.forget_aliases) |f| f(host.ctx),
            .server => s.server.focus(),
            .sync => if (h) |host| switch (s.account) {
                .signed_out => s.connect(n),
                .waiting, .signed_in => host.sign_out(host.ctx),
                .starting => {},
            },
            .updates => if (h) |host| {
                if (s.ready != null) host.restart(host.ctx) else host.check(host.ctx);
            },
            .welcome => if (h) |host| {
                s.hide();
                host.welcome(host.ctx);
            },
            .quit => if (h) |host| host.quit(host.ctx),
        }
    }

    fn rowList(s: *const Settings, buf: *[max_rows]Row) []const Row {
        var n: usize = 0;
        const push = struct {
            fn f(b: *[max_rows]Row, at: *usize, r: Row) void {
                if (at.* == b.len) return;
                b[at.*] = r;
                at.* += 1;
            }
        }.f;
        push(buf, &n, .{ .kind = .choice });
        push(buf, &n, .{ .kind = .suggest });
        if (mac) push(buf, &n, .{ .kind = .browser });
        push(buf, &n, .{ .kind = .login });
        if (mac) {
            push(buf, &n, .{ .kind = .menu_bar });
            for (0..s.bindings.len) |i| push(buf, &n, .{ .kind = .app_key, .i = i });
            push(buf, &n, .{ .kind = .add_app_key });
        }
        if (s.can_add_folders) {
            for (0..s.folders.len) |i| push(buf, &n, .{ .kind = .folder, .i = i });
            push(buf, &n, .{ .kind = .add_folders });
        }
        if (s.can_alias) {
            for (s.aliases, 0..) |entry, i| if (entry.manual) push(buf, &n, .{ .kind = .alias, .i = i });
            if (s.alias_editing) {
                push(buf, &n, .{ .kind = .alias_query });
                push(buf, &n, .{ .kind = .save_alias });
            } else push(buf, &n, .{ .kind = .add_alias });
            push(buf, &n, .{ .kind = .forget_aliases });
        }
        if (s.account == .signed_out or s.account == .starting) push(buf, &n, .{ .kind = .server });
        push(buf, &n, .{ .kind = .sync });
        push(buf, &n, .{ .kind = .updates });
        push(buf, &n, .{ .kind = .welcome });
        push(buf, &n, .{ .kind = .quit });
        return buf[0..n];
    }
};

fn isSel(rows: []const Row, sel: usize, r: Row) bool {
    if (sel >= rows.len) return false;
    return rows[sel].eql(r);
}
