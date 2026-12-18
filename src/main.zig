//! Keyspark (forked from justrach/nanolight): a launcher that opens over everything on
//! ⌘Space, or the key picked in its welcome (onboard.zig), or from its
//! menu bar icon; finds apps as you type (initials
//! too: "ss" is System Settings), answers math, and hands anything else to
//! Grok, X or Google, with Google's completions of it (suggest.zig) and its
//! results in the panel (preview.zig). Its panel is the system's vibrancy
//! (NSVisualEffectView, as launchers use), nanoui drawing on it.
//! It lives in the menu bar: no Dock icon, nothing drawn while idle.
//!
//! `zig build run`, or `zig build app` and open zig-out/Keyspark.app
//! (its icon, icon.png, is drawn by tools/icon.py).
//! The walkthrough film, rendered offscreen: `tools/film.sh` (film.zig).
const std = @import("std");
const builtin = @import("builtin");
const nanoui = @import("nanoui");
const mac = builtin.os.tag == .macos;
const apps = @import("apps.zig");
const Index = apps.Index;
const view = @import("view.zig");
const Nanolight = view.Nanolight;
const hotkey = @import("hotkey.zig");
const shortcut = @import("shortcut.zig");
const Onboard = @import("onboard.zig").Onboard;
const suggest = @import("suggest.zig");
/// The panel's window, the page in it and clicks through it: the Mac's own,
/// or Windows' and Linux's (panel_pc.zig, pc_stubs.zig).
const panel = if (mac) @import("panel_mac.zig") else @import("panel_pc.zig");
const preview_mod = if (mac) @import("preview.zig") else @import("pc_stubs.zig");
const Preview = preview_mod.Preview;
const single = @import("single.zig");
const ClickThrough = if (mac) @import("clickthrough.zig").ClickThrough else @import("pc_stubs.zig").ClickThrough;
const Recorder = if (mac) @import("recorder.zig").Recorder else @import("pc_stubs.zig").Recorder;
const account = @import("account.zig");
const app_keys = @import("app_keys.zig");
const Bound = @import("settings_host.zig").Bound;
const rc = @import("command_live.zig");
const Settings = @import("settings.zig").Settings;
const font = @import("font.zig");
const prefs = @import("prefs.zig");

const suggest_key = prefs.suggest;
/// "1": Return opens searches in the browser (issue #10).
const searches_out_key = prefs.searches_out;
/// "0": no menu bar icon (issue #8).
const menu_bar_key = prefs.menu_bar;

pub fn applyChoice(ctx: *anyopaque, choice: shortcut.Choice) void {
    Live.apply(ctx, choice);
}

pub fn recordKey(ctx: *anyopaque, on: bool) void {
    Live.record(ctx, on);
}

pub fn loginItem(ctx: *anyopaque, set: ?bool) bool {
    return Live.login(ctx, set);
}

pub fn bindApp(ctx: *anyopaque, c: shortcut.Choice, name: []const u8, path: []const u8) Bound {
    return Live.bindApp(@ptrCast(@alignCast(ctx)), c, name, path);
}

pub fn unbindApp(ctx: *anyopaque, i: usize) void {
    Live.unbindApp(@ptrCast(@alignCast(ctx)), i);
}
/// The version 0.1.6 and before left when they restarted into an update
/// themselves (nanoui's updater does it now, `autoRestart`).
pub const updated_key = prefs.updated;
/// When this Mac last changed its key or suggestions (settings.zig's `at`).
const sync_at_key = prefs.sync_at;

/// The app around the panel: its window, shown and hidden (panel_mac.zig,
/// panel_pc.zig), its key, its menu, its updates and its account.
pub const Live = struct {
    app: *nanoui.App,
    s: *Nanolight,
    o: *Onboard,
    kv: nanoui.kv.Store,
    choice: shortcut.Choice = .cmd_space,
    window: ?*nanoui.Window = null,
    preview: Preview = .{},
    /// Clicks outside the panel go to what is under it (clickthrough.zig).
    through: ClickThrough = .{},
    /// A key of one's own, being recorded in Settings (recorder.zig).
    recorder: Recorder = .{},
    /// The words Google is to be asked about once typing pauses, and how
    /// many pauses are still being waited out (only the last one asks).
    asking: [suggest.max_len]u8 = undefined,
    asking_len: usize = 0,
    waiting: u32 = 0,
    /// Updates from GitHub's releases (a signed build only), and the menu
    /// bar icon whose menu offers one once it's ready.
    updater: ?*nanoui.Updater = null,
    tray: ?*nanoui.Tray = null,
    update_label: [64]u8 = undefined,
    /// Signed in to a sync server of one's own, settings synced between
    /// computers (account.zig). Null in headless runs.
    acct: ?account.Account = null,
    account_label: [192]u8 = undefined,
    /// Native integrations: the command running in the panel (command_live.zig).
    ext_ui: @import("command_view.zig").Ext = undefined,
    runner: @import("native_commands.zig").Runner = undefined,
    /// Raycast script commands, run by Nanolight itself (script_run.zig).
    scripts: @import("script_run.zig").Runner = undefined,
    env: ?*const std.process.Environ.Map = null,
    /// The next `hide` is skipped: a command just took the panel.
    keep_open: bool = false,
    /// Keys that open apps (app_keys.zig; the Mac's).
    app_keys: app_keys.AppKeys = .{},
    folders: @import("folders.zig").Folders = .{},
    folder_scan: @import("folder_scan.zig").Scanner = .{},
    folder_note: []const u8 = "",
    picking_folders: bool = false,
    browse_folders: @import("folders.zig").Folders = .{},
    browse_scan: @import("folder_scan.zig").Scanner = .{ .depth = 1 },
    alias_note: []const u8 = "",
    /// Why the panel's key isn't working ("" when it is), said in the
    /// panel's footer each time it shows.
    key_problem: []const u8 = "",
    key_note: [160]u8 = undefined,

    fn host(l: *Live) view.Host {
        const bind = @import("settings_bind.zig");
        bind.box.ctx = l;
        return .{ .ctx = l, .open = open, .app_action = appAction, .hide = hide, .resize = resize, .recenter = if (mac) recenter else null, .suggest = ask, .preview = if (mac) showPage else null, .settings = &bind.box, .browse = if (l.app.flags.hidden) null else rc.browse, .home = if (l.env) |env| env.get("HOME") orelse env.get("USERPROFILE") else null, .system = systemCommand };
    }

    fn appAction(ctx: *anyopaque, action: @import("app_actions.zig").Action, path: []const u8) bool {
        const l: *Live = @ptrCast(@alignCast(ctx));
        return @import("app_actions.zig").run(l.app.io, action, path);
    }

    /// A system command's row (system_actions.zig does it).
    fn systemCommand(ctx: *anyopaque, id: @import("system_commands.zig").Id) void {
        const l: *Live = @ptrCast(@alignCast(ctx));
        @import("system_actions.zig").run(l.app.io, id);
    }

    fn open(ctx: *anyopaque, target: []const u8) void {
        const l: *Live = @ptrCast(@alignCast(ctx));
        if (std.mem.startsWith(u8, target, "https://") or std.mem.startsWith(u8, target, "http://")) {
            _ = nanoui.shell.openUrl(target);
        } else if (rc.isCommand(target)) {
            rc.start(l, target);
        } else if (single.isSelf(target)) {
            // Nanolight is already open: the panel comes back, empty,
            // rather than macOS starting a second copy.
            l.s.query.clear();
            nanoui.App.after(60, l, struct {
                fn f(c: ?*anyopaque) callconv(.c) void {
                    toggle(c.?);
                }
            }.f);
        } else {
            _ = apps.launch(l.app.io, target);
            // Its count went up: the other Macs suggest it too.
            if (l.acct) |*a| a.changed();
        }
    }

    // ----- sync (account.zig) -----

    fn accountHooks(l: *Live) account.Hooks {
        return .{ .ctx = l, .snapshot = snapshot, .apply = applySynced, .changed = accountChanged };
    }

    fn snapshot(ctx: *anyopaque, arena: std.mem.Allocator) Settings {
        const l: *Live = @ptrCast(@alignCast(ctx));
        const ix = l.s.index;
        var list: std.ArrayList(@import("settings.zig").Launch) = .empty;
        // Apps only: commands' and scripts' titles are this computer's own
        // and stay on it.
        for (ix.apps.items, ix.launches.items, 0..) |a, n, i| if (n > 0 and a.kind == .app and !rc.isCommand(a.path) and ix.findApp(a.name).? == i) list.append(arena, .{ .name = a.name, .count = n }) catch break;
        var at: i64 = 0;
        if (l.kv.get(arena, sync_at_key) catch null) |v| at = std.fmt.parseInt(i64, v, 10) catch 0;
        const name = arena.create([32]u8) catch return .{ .hotkey = "cmd_space", .suggest = l.s.suggest_on, .at = at, .launches = list.items };
        return .{ .hotkey = l.choice.name(name), .suggest = l.s.suggest_on, .at = at, .launches = list.items };
    }

    /// The account's settings, merged: the key, the suggestions, the counts.
    fn applySynced(ctx: *anyopaque, st: Settings) void {
        const l: *Live = @ptrCast(@alignCast(ctx));
        // The record's time is taken only with a key this computer can
        // use: a Mac's recorded key on a PC leaves the PC's time as it was,
        // so the PC's own key never claims the Mac's later change.
        const usable = shortcut.Choice.parse(st.hotkey);
        if (usable) |c| {
            var at: [24]u8 = undefined;
            l.kv.set(sync_at_key, std.fmt.bufPrint(&at, "{d}", .{st.at}) catch "0") catch {};
            if (!c.eql(l.choice)) l.takeSyncedKey(c);
        }
        if (st.suggest != l.s.suggest_on) {
            l.s.suggest_on = st.suggest;
            l.kv.set(suggest_key, if (st.suggest) "1" else "0") catch {};
        }
        const ix = l.s.index;
        for (st.launches) |la| for (ix.apps.items, ix.launches.items) |a, *count| if (a.kind == .app and std.ascii.eqlIgnoreCase(a.name, la.name)) {
            count.* = @max(count.*, la.count);
        };
        ix.save(l.kv);
        l.s.built = 1;
        l.menu();
        if (l.window) |w| w.redraw();
    }

    /// The account's key, if it can be had here: while a key is being
    /// recorded it waits (recording ends with `l.choice` taken), and one
    /// the system won't give leaves the working key as it was.
    fn takeSyncedKey(l: *Live, c: shortcut.Choice) void {
        if (l.app_keys.find(c)) |i| {
            l.app_keys.remove(i);
            l.app_keys.save(l.kv, l.app.gpa);
            l.registerAppKeys();
        }
        if (l.recorder.active()) {
            l.choice = c;
            shortcut.save(l.kv, c);
            return;
        }
        const before = l.choice;
        if (l.useKey(c)) return shortcut.save(l.kv, c);
        _ = l.useKey(before);
    }

    fn accountChanged(ctx: *anyopaque) void {
        const l: *Live = @ptrCast(@alignCast(ctx));
        menu(l);
        if (l.window) |w| if (w.isVisible()) w.redraw();
    }

    /// This Mac chose its key or turned suggestions on or off, just now.
    fn touched(l: *Live) void {
        var at: [24]u8 = undefined;
        l.kv.set(sync_at_key, std.fmt.bufPrint(&at, "{d}", .{account.now()}) catch "0") catch {};
        if (l.acct) |*a| a.changed();
    }

    fn accountClick(l: *Live, _: *nanoui.menu.Item) void {
        const a = if (l.acct) |*x| x else return;
        switch (a.state) {
            .signed_out => a.signIn(),
            .starting => {},
            .waiting, .signed_in => a.signOut(),
        }
    }

    fn accountItems(l: *Live) [2]nanoui.menu.MenuItem {
        return @import("account_menu.zig").items(if (l.acct) |*x| x else null, &l.account_label, .of(l, Live.accountClick), .of(l, Live.menuSettings));
    }

    /// Google is asked once typing pauses (`suggest.pause_ms`).
    fn ask(ctx: *anyopaque, query: []const u8) void {
        const l: *Live = @ptrCast(@alignCast(ctx));
        const q = std.mem.trim(u8, query, " ");
        if (q.len > suggest.max_len) return;
        @memcpy(l.asking[0..q.len], q);
        l.asking_len = q.len;
        l.waiting += 1;
        nanoui.App.after(suggest.pause_ms, l, struct {
            fn f(c: ?*anyopaque) callconv(.c) void {
                const live: *Live = @ptrCast(@alignCast(c.?));
                live.waiting -= 1;
                if (live.waiting == 0) live.send();
            }
        }.f);
    }

    fn send(l: *Live) void {
        const q = l.asking[0..l.asking_len];
        // Typed on, or turned off, while it waited.
        if (!l.s.suggest_on or !suggest.same(q, l.s.query.text()) or l.s.library.exact(q) != null) return;
        const a = l.app.gpa.create(Ask) catch return;
        a.* = .{ .live = l, .len = q.len };
        @memcpy(a.text[0..q.len], q);
        var buf: [512]u8 = undefined;
        nanoui.http.fetch(l.app.gpa, .{
            .url = suggest.url(&buf, q),
            .headers = &.{.{ .name = "Accept", .value = "application/json" }},
            .timeout = 4,
        }, a, Ask.done);
    }

    /// A search's page in the panel, or (null) not.
    fn showPage(ctx: *anyopaque, url: ?[]const u8) void {
        const l: *Live = @ptrCast(@alignCast(ctx));
        const w = l.window orelse return;
        if (mac) {
            if (url) |u| panel.showPage(&l.preview, w, u, l.s.last_h) else panel.hidePage(&l.preview, w);
        } else {
            if (url) |u| l.preview.show(w, u, l.s.last_h) else l.preview.hide();
        }
    }

    /// Escape or ⌘↩ while the page has the keys.
    fn pageKey(ctx: *anyopaque, key: preview_mod.Key) void {
        const l: *Live = @ptrCast(@alignCast(ctx));
        switch (key) {
            .escape => l.s.back(),
            .open_out => {
                var buf: [2048]u8 = undefined;
                open(l, l.preview.current(&buf) orelse l.s.preview_url);
                hide(l);
            },
        }
        if (l.window) |w| w.redraw();
    }

    fn toggleSuggest(l: *Live, item: *nanoui.menu.Item) void {
        l.setSuggest(item.checked);
    }

    /// Google's suggestions on or off, from the menu or Settings.
    pub fn setSuggest(l: *Live, on: bool) void {
        l.s.suggest_on = on;
        l.kv.set(suggest_key, if (on) "1" else "0") catch {};
        l.touched();
        // The rows again, with or without them.
        l.s.built = 1;
        if (l.window) |w| w.redraw();
    }

    pub fn setSearchesOut(l: *Live, on: bool) void {
        l.s.searches_out = on;
        l.kv.set(searches_out_key, if (on) "1" else "0") catch {};
    }

    /// Whether the menu bar icon shows; `set` shows or hides it. Hidden,
    /// Nanolight is its key alone: Settings stays in the panel (⌘,), and
    /// opening the app again shows the panel. The status item stays, only
    /// unseen (nanoui's App keeps its trays until it quits).
    pub fn menuBar(l: *Live, set: ?bool) bool {
        if (comptime !mac) return false;
        const objc = nanoui.objc;
        const t = l.tray orelse return false;
        if (set) |on| {
            l.kv.set(menu_bar_key, if (on) "1" else "0") catch {};
            objc.msg(void, t.item, "setVisible:", .{if (on) objc.YES else objc.NO});
        }
        return objc.msg(objc.BOOL, t.item, "isVisible", .{});
    }

    /// The menu bar icon's menu, with the update waiting, if one is.
    fn menu(l: *Live) void {
        // No tray icon in nanoui on Windows and Linux yet: Settings has it all.
        if (comptime !mac) return;
        const t = l.tray orelse return;
        const ready = if (l.updater) |u| u.ready() else null;
        const label = if (ready) |v| std.fmt.bufPrint(&l.update_label, "Restart to Update to {s}", .{v}) catch "Restart to Update" else "Check for Updates";
        const acc = l.accountItems();
        t.setMenu("Keyspark", &.{
            .{ .label = "Settings…", .accelerator = "Cmd+,", .click = .of(l, Live.menuSettings) },
            .{ .label = "Open Keyspark", .click = .of(l, Live.menuShow) },
            .{ .label = "Welcome…", .click = .of(l, Live.welcome) },
            .{ .label = "Google Suggestions", .kind = .checkbox, .checked = l.s.suggest_on, .click = .of(l, Live.toggleSuggest) },
            .separator,
            acc[0],
            acc[1],
            .separator,
            .{ .label = label, .disabled = l.updater == null, .click = .of(l, Live.updateNow) },
            .{ .label = "Quit Keyspark", .role = .quit },
        }) catch {};
    }

    fn updateNow(l: *Live, _: *nanoui.menu.Item) void {
        const u = l.updater orelse return;
        if (u.ready() != null) l.restartForUpdate() else u.checkNow();
    }

    /// Into the update that is waiting, from the menu or Settings.
    pub fn restartForUpdate(l: *Live) void {
        const u = l.updater orelse return;
        if (u.ready() != null and u.restart()) l.app.quit();
    }

    fn updated(ctx: *anyopaque) void {
        const l: *Live = @ptrCast(@alignCast(ctx));
        menu(l);
        if (!mac) @import("update_pc.zig").away(l);
    }

    /// The panel became, or stopped being, the key window (it hides as it
    /// stops): an "Updated" note is done. (An update waiting goes in once
    /// the panel has been away a while: nanoui's `autoRestart`.)
    fn keyChanged(ctx: *anyopaque, w: *nanoui.Window) void {
        const l: *Live = @ptrCast(@alignCast(ctx));
        if (w.isFocused()) return;
        l.runner.hidden();
        if (l.recorder.active()) record(l, false);
        l.through.stop();
        l.s.note = l.key_problem;
        // The Mac's popover hides itself; elsewhere the panel goes as
        // another window takes the keys.
        if (!mac and w.isVisible()) w.hide();
        if (!mac) @import("update_pc.zig").away(l);
        // Every few minutes a full look at the apps, the panel away by then
        // (rc.recheck; never in headless runs, which have no rc).
        if (!l.app.flags.hidden and l.s.index.due(l.app.io)) nanoui.App.after(1000, l, recheck);
    }

    fn recheck(ctx: ?*anyopaque) callconv(.c) void {
        const l: *Live = @ptrCast(@alignCast(ctx.?));
        if (l.window) |w| if (w.isVisible()) return;
        rc.recheck(l);
    }

    fn hide(ctx: *anyopaque) void {
        const l: *Live = @ptrCast(@alignCast(ctx));
        if (l.keep_open) {
            l.keep_open = false;
            return;
        }
        l.runner.hidden();
        if (l.window) |w| w.hide();
    }

    /// The window (or the Mac's glass under the panel) to its height.
    fn resize(ctx: *anyopaque, h: f32) void {
        const l: *Live = @ptrCast(@alignCast(ctx));
        if (l.window) |w| panel.resize(w, h, &l.preview);
        // The panel grew or moved under a still pointer.
        l.through.update();
    }

    fn recenter(ctx: *anyopaque) void {
        if (comptime !mac) return;
        const l: *Live = @ptrCast(@alignCast(ctx));
        if (l.window) |w| panel.recenter(w, l.kv, l.s.last_h);
        l.through.update();
    }

    fn toggle(ctx: *anyopaque) void {
        const l: *Live = @ptrCast(@alignCast(ctx));
        const w = l.window orelse return;
        const showing = w.isVisible() and panel.focused(w);
        l.o.pressed(showing);
        if (showing) {
            l.runner.hidden();
            return w.hide();
        }
        // Freed a key in System Settings, quit a launcher: look again.
        if (l.o.active) l.o.refresh();
        panel.place(w);
        rc.reveal(l);
        w.show();
        panel.shown(w);
        // Apps installed or removed since: looked for once the panel is up,
        // so the key's answer doesn't wait on the disk.
        rc.refresh(l);
        l.through.start();
        if (l.acct) |*a| a.maybePull();
        w.redraw();
    }

    fn hooks(l: *Live) @import("onboard.zig").Hooks {
        return .{ .ctx = l, .apply = apply, .fix = fix, .login = login, .done = done };
    }

    /// Takes `choice` as the panel's key. False when the system won't
    /// give it: the panel's footer says why, and how to open it anyway.
    fn useKey(l: *Live, choice: shortcut.Choice) bool {
        l.choice = choice;
        hotkey.register(choice, .{ .ctx = l, .func = toggle }) catch |e| {
            const why: []const u8 = if (hotkey.unavailable()) |text|
                text
            else if (mac)
                std.fmt.bufPrint(&l.key_note, "{f} couldn't be registered: open Keyspark from the menu bar and pick another.", .{choice}) catch "The key couldn't be registered."
            else
                std.fmt.bufPrint(&l.key_note, "{f} is taken by another app: run Keyspark again and pick another in Settings.", .{choice}) catch "The key couldn't be registered.";
            std.log.warn("keyspark: {f} can't be registered ({s}): {s}", .{ choice, @errorName(e), why });
            l.key_problem = why;
            l.s.note = why;
            return false;
        };
        if (l.key_problem.len > 0 and l.s.note.ptr == l.key_problem.ptr) l.s.note = "";
        l.key_problem = "";
        return true;
    }

    // ----- keys that open apps (app_keys.zig) -----

    fn registerAppKeys(l: *Live) void {
        if (comptime !hotkey.has_app_keys) return;
        var choices: [app_keys.max]shortcut.Choice = undefined;
        for (l.app_keys.slice(), 0..) |b, i| choices[i] = b.choice;
        const refused = hotkey.registerApps(choices[0..l.app_keys.n], .{ .ctx = l, .func = appPressed }) catch |e| {
            std.log.warn("keyspark: the apps' keys can't be registered ({s})", .{@errorName(e)});
            return;
        };
        if (refused > 0) std.log.warn("keyspark: {d} app key(s) refused by the system", .{refused});
    }

    /// An app's key: the app opens, or comes to the front if it is open
    /// (LaunchServices does both, and opens a window if it has none).
    fn appPressed(ctx: *anyopaque, i: usize) void {
        const l: *Live = @ptrCast(@alignCast(ctx));
        if (i >= l.app_keys.n) return;
        const b = &l.app_keys.items[i];
        l.runner.hidden();
        if (l.window) |w| if (w.isVisible()) w.hide();
        if (!apps.launch(l.app.io, b.path())) {
            std.log.warn("keyspark: {s} couldn't be opened", .{b.path()});
            return;
        }
        // Existing shortcuts can retain Apple's Safari alias even when
        // discovery now uses the real bundle in the system cryptex.
        if (l.s.index.findPath(b.path()) orelse l.s.index.findApp(b.name())) |n| l.s.index.opened(n, l.kv);
        if (l.acct) |*a| a.changed();
    }

    fn bindApp(l: *Live, c: shortcut.Choice, name: []const u8, path: []const u8) Bound {
        if (c.eql(l.choice)) return .panel_key;
        const put = l.app_keys.put(c, name, path);
        switch (put) {
            .full => return .full,
            .invalid => return .refused,
            .added, .replaced => {},
        }
        l.app_keys.save(l.kv, l.app.gpa);
        l.registerAppKeys();
        if (comptime hotkey.has_app_keys) {
            // Registered again just now: was this one given?
            if (l.app_keys.find(c)) |i| if (!hotkey.appRegistered(i)) {
                l.app_keys.remove(i);
                l.app_keys.save(l.kv, l.app.gpa);
                l.registerAppKeys();
                return .refused;
            };
        }
        return .ok;
    }

    fn unbindApp(l: *Live, i: usize) void {
        l.app_keys.remove(i);
        l.app_keys.save(l.kv, l.app.gpa);
        l.registerAppKeys();
        if (l.window) |w| w.redraw();
    }

    /// Settings records a key: until it has one, keys pressed go to it,
    /// and the current key is let go (pressed, it is recorded too).
    pub fn record(ctx: *anyopaque, on: bool) void {
        const l: *Live = @ptrCast(@alignCast(ctx));
        if (on) {
            hotkey.unregister();
            hotkey.unregisterApps();
            l.recorder.start(.{ .ctx = l, .func = recorded });
            return;
        }
        l.recorder.stop();
        l.s.settings_ui.recording = false;
        l.s.settings_ui.app_recording = false;
        _ = l.useKey(l.choice);
        l.registerAppKeys();
    }

    fn recorded(ctx: *anyopaque, r: shortcut.Recorded) void {
        const l: *Live = @ptrCast(@alignCast(ctx));
        l.s.settings_ui.took(l.s, r);
        if (l.window) |w| w.redraw();
    }

    pub fn apply(ctx: *anyopaque, choice: shortcut.Choice) void {
        const l: *Live = @ptrCast(@alignCast(ctx));
        const changed = !choice.eql(l.choice);
        // A key that opened an app opens the panel now.
        if (l.app_keys.find(choice)) |i| {
            l.app_keys.remove(i);
            l.app_keys.save(l.kv, l.app.gpa);
            l.registerAppKeys();
        }
        shortcut.save(l.kv, choice);
        _ = l.useKey(choice);
        // The welcome passed through unchanged isn't a newer choice: it
        // mustn't outrank another computer's real one (sync's `at`).
        if (changed) l.touched();
    }

    fn fix(ctx: *anyopaque, clash: shortcut.Clash) void {
        const l: *Live = @ptrCast(@alignCast(ctx));
        if (clash.system != null) {
            _ = nanoui.shell.openUrl("x-apple.systempreferences:com.apple.Keyboard-Settings.extension");
        } else for (clash.launchers) |name| shortcut.quit(name);
        // A launcher takes a moment to quit: then the panel looks again.
        nanoui.App.after(900, l, struct {
            fn f(c: ?*anyopaque) callconv(.c) void {
                const live: *Live = @ptrCast(@alignCast(c.?));
                live.o.refresh();
                if (live.window) |w| w.redraw();
            }
        }.f);
    }

    /// Open at login (login.zig).
    pub fn login(_: *anyopaque, set: ?bool) bool {
        return @import("login.zig").login(set);
    }

    /// `nanolight --toggle`, or a newer copy starting (single.zig).
    fn command(ctx: *anyopaque, cmd: single.Command) void {
        const l: *Live = @ptrCast(@alignCast(ctx));
        switch (cmd) {
            .toggle => toggle(l),
            .quit => l.app.quit(),
        }
    }

    fn done(ctx: *anyopaque) void {
        const l: *Live = @ptrCast(@alignCast(ctx));
        shortcut.setOnboarded(l.kv);
    }

    fn welcome(l: *Live, item: *nanoui.menu.Item) void {
        l.o.start(l.choice);
        if (l.window) |w| if (w.isVisible()) w.hide();
        l.menuShow(item);
    }

    /// The welcome again, from Settings: in the panel that shows it.
    pub fn startWelcome(l: *Live) void {
        l.o.start(l.choice);
        if (l.window) |w| if (w.isVisible()) w.redraw();
    }

    /// The menu opens the panel straight into Settings.
    fn menuSettings(l: *Live, _: *nanoui.menu.Item) void {
        nanoui.App.after(50, l, struct {
            fn f(ctx: ?*anyopaque) callconv(.c) void {
                const live: *Live = @ptrCast(@alignCast(ctx.?));
                const w = live.window orelse return;
                if (!(w.isVisible() and w.isFocused())) toggle(live);
                live.o.active = false;
                live.s.openSettings();
                w.redraw();
            }
        }.f);
    }

    fn menuShow(l: *Live, _: *nanoui.menu.Item) void {
        // The menu closes first; then the panel takes the keys.
        nanoui.App.after(50, l, struct {
            fn f(ctx: ?*anyopaque) callconv(.c) void {
                toggle(ctx.?);
            }
        }.f);
    }
};

/// A question to Google on its way: the words it is about.
const Ask = struct {
    live: *Live,
    text: [suggest.max_len]u8 = undefined,
    len: usize,

    fn done(a: *Ask, r: nanoui.http.Response) void {
        const l = a.live;
        defer l.app.gpa.destroy(a);
        if (r.status != 200) return;
        var arena: std.heap.ArenaAllocator = .init(l.app.gpa);
        defer arena.deinit();
        var list: suggest.List = .{};
        if (!suggest.decode(arena.allocator(), r.body, a.text[0..a.len], &list)) return;
        l.s.answered(a.text[0..a.len], &list);
        if (l.window) |w| w.redraw();
    }
};

/// This platform's archive in each release (macos/package.sh, pc/package.sh).
const asset = switch (builtin.os.tag) {
    .macos => "keyspark-macos-arm64.zip",
    .windows => "keyspark-windows-x86_64.zip",
    else => "keyspark-linux-" ++ @tagName(builtin.cpu.arch) ++ ".tar.gz",
};
const version = @import("build_options").version;
extern "c" fn setenv(name: [*:0]const u8, value: [*:0]const u8, overwrite: c_int) c_int;

/// One-time macOS migration from the legacy `dev.nanoui.nanolight` defaults
/// domain so existing shortcuts, abbreviations, folders, and launch counts
/// carry over seamlessly to Keyspark (`com.enzimo.keyspark`) under `keyspark.*` keys.
fn migrateLegacyPrefs(kv: nanoui.kv.Store) void {
    if (comptime !mac) return;
    if (shortcut.onboarded(kv)) return;
    const objc = nanoui.objc;
    const pool = objc.Pool.push();
    defer pool.pop();
    const legacy = objc.msg(?objc.Object, objc.alloc("NSUserDefaults"), "initWithSuiteName:", .{objc.nsString("dev.nanoui.nanolight")}) orelse return;
    defer objc.release(legacy);
    const dict = objc.msg(?objc.Object, legacy, "persistentDomainForName:", .{objc.nsString("dev.nanoui.nanolight")}) orelse return;
    const keys = objc.msg(objc.Object, dict, "allKeys", .{});
    const count = objc.msg(objc.NSUInteger, keys, "count", .{});
    if (count == 0) return;
    var key_buf: [128]u8 = undefined;
    for (0..count) |i| {
        const kobj = objc.msg(objc.Object, keys, "objectAtIndex:", .{@as(objc.NSUInteger, i)});
        if (objc.msg(objc.BOOL, kobj, "respondsToSelector:", .{objc.sel("UTF8String")}) == objc.NO) continue;
        const kptr = objc.msg(?[*:0]const u8, kobj, "UTF8String", .{}) orelse continue;
        const key = std.mem.span(kptr);
        const dest_key = prefs.mappedLegacyKey(&key_buf, key) orelse continue;
        if (kv.has(dest_key)) continue;
        const vobj = objc.msg(?objc.Object, dict, "objectForKey:", .{kobj}) orelse continue;
        const sptr = if (objc.msg(objc.BOOL, vobj, "respondsToSelector:", .{objc.sel("UTF8String")}) != objc.NO)
            objc.msg(?[*:0]const u8, vobj, "UTF8String", .{}) orelse continue
        else if (objc.msg(objc.BOOL, vobj, "respondsToSelector:", .{objc.sel("stringValue")}) != objc.NO) blk: {
            const sv = objc.msg(?objc.Object, vobj, "stringValue", .{}) orelse continue;
            break :blk objc.msg(?[*:0]const u8, sv, "UTF8String", .{}) orelse continue;
        } else continue;
        kv.set(dest_key, std.mem.span(sptr)) catch {};
    }
}

/// The window's view: the panel, in Nanosans and light or dark as the
/// system is now (nanoui's own pick of the system's theme has no font).
fn windowView(s: *Nanolight, c: *nanoui.ui.Context) void {
    c.theme_chosen = font.system();
    s.view(c);
}

pub fn main(init: std.process.Init) !void {
    // `nanolight --toggle`: the running copy's panel (Wayland's shortcut);
    // `--version`: what the updater asks a downloaded copy.
    var arena: std.heap.ArenaAllocator = .init(init.gpa);
    defer arena.deinit();
    for (try init.minimal.args.toSlice(arena.allocator())) |arg| {
        if (std.mem.eql(u8, arg, "--version")) {
            var out: [64]u8 = undefined;
            var w = std.Io.File.stdout().writer(init.io, &out);
            try w.interface.print("keyspark {s}\n", .{version});
            return w.interface.flush();
        }
        if (std.mem.eql(u8, arg, "--toggle")) {
            if (single.send(.toggle)) return;
            break;
        }
    }
    // Linux: GTK 3, where a window can be put somewhere (GTK 4 lets only
    // the compositor place one), unless the user asked for another.
    if (builtin.os.tag == .linux and std.c.getenv("NANOUI_GTK") == null) _ = setenv("NANOUI_GTK", "3", 0);
    const app = try nanoui.App.create(init, .{ .name = "Keyspark", .quit_on_last_window_closed = false });
    defer app.destroy();
    var index: Index = .init(init.gpa);
    defer index.deinit();
    const kv = nanoui.kv.standard();
    prefs.migrateStore(kv, init.gpa);
    migrateLegacyPrefs(kv);
    var book: @import("abbreviations.zig").Book = .{ .gpa = init.gpa, .kv = kv };
    defer book.deinit();
    book.load();
    var o: Onboard = .{};
    var s: Nanolight = .{ .index = &index, .kv = kv, .onboard = &o, .book = &book };
    defer s.query.deinit();
    defer s.settings_ui.server.deinit();
    defer s.settings_ui.alias_query.deinit();
    if (!app.flags.hidden) s.library = @import("personal.zig").Library.load(kv, init.gpa);
    defer s.library.deinit();
    defer s.actions.deinit();
    var live: Live = .{ .app = app, .s = &s, .o = &o, .kv = kv, .choice = shortcut.load(kv, init.gpa), .env = init.environ_map };
    live.folders.load(kv, init.gpa, init.environ_map.get("HOME"));
    // Scan apps once at startup; panel opening checks folder mtimes via rc.refresh.
    if (app.flags.hidden) {
        apps.scanSystem(&index, init.io, init.environ_map);
        index.load(kv);
    } else {
        rc.init(&live, init.environ_map);
        rc.load(&live);
    }
    defer if (!app.flags.hidden) rc.deinit(&live);
    s.host = live.host();
    // Google's completions are on unless turned off in Settings.
    if (kv.get(init.gpa, suggest_key) catch null) |v| {
        defer init.gpa.free(v);
        s.suggest_on = !std.mem.eql(u8, v, "0");
    }
    if (kv.get(init.gpa, searches_out_key) catch null) |v| {
        defer init.gpa.free(v);
        s.searches_out = std.mem.eql(u8, v, "1");
    }
    @import("system_commands.zig").load(kv, init.gpa);
    s.reveal();
    // The rows first, so a snapshot is as tall as the panel.
    s.rebuild();
    var options: nanoui.WindowOptions = .{
        .title = "Keyspark",
        .resizable = false,
        .visible = false,
        .on_key = .{ .ctx = &live, .func = Live.keyChanged },
        .content = .{ .view = .init(&s, windowView) },
    };
    panel.adjust(&options, app.flags.hidden, s.height());
    font.register();
    live.window = try app.newWindow(options);
    if (app.flags.hidden) return app.run();
    // The newest launch is the one that stays; it hears `--toggle` (single.zig).
    if (single.claim(.{ .ctx = &live, .func = Live.command }) > 0) std.log.info("keyspark: asked an older copy to quit", .{});
    panel.setup(app, live.window.?, &s, if (o.active) o.height() else s.height());
    _ = live.useKey(live.choice);
    live.app_keys.load(kv, init.gpa);
    live.registerAppKeys();
    live.through = .{ .window = live.window, .height = &s.last_h };
    live.preview.watch(.{ .ctx = &live, .func = Live.pageKey });
    o.hooks = live.hooks();
    o.unavailable = hotkey.unavailable();
    // The first run: the welcome, in the panel.
    if (!shortcut.onboarded(kv)) o.start(live.choice);
    if (mac) live.tray = try app.newTray(.{ .symbol = "magnifyingglass", .tooltip = "Keyspark" });
    // The menu bar icon, unless Settings took it away.
    if (kv.get(init.gpa, menu_bar_key) catch null) |v| {
        defer init.gpa.free(v);
        if (std.mem.eql(u8, v, "0")) _ = live.menuBar(false);
    }
    // A release build checks its GitHub releases; one run from zig-out
    // can't replace itself, and leaves the item off.
    const updater = nanoui.Updater.start(init, .{
        .repo = "enzimo/keyspark",
        .asset = asset,
        .version = version,
        .name = "Keyspark",
        .changed = .{ .ctx = &live, .func = Live.updated },
    }) catch null;
    defer if (updater) |u| u.deinit();
    if (updater) |u| if (u.phase.load(.acquire) != .off) {
        live.updater = u;
        // A launcher almost never quits, so installing at quit would mean
        // never: it restarts into an update once the panel has been away
        // 10 s, unseen, and comes back as it was (update_pc.zig off the Mac).
        u.autoRestart(app, .{ .idle_ms = 10 * 1000 });
    };
    // Signed in before: synced now. Connecting is from Settings.
    live.acct = .{ .gpa = init.gpa, .kv = kv, .hooks = live.accountHooks() };
    live.acct.?.load();
    live.menu();
    // Restarted by an automatic update: quietly, the panel saying so the
    // next time it opens. Otherwise launching shows the panel.
    var note_buf: [64]u8 = undefined;
    const old = kv.get(init.gpa, updated_key) catch null;
    defer if (old) |v| init.gpa.free(v);
    if (old != null) kv.remove(updated_key);
    const restarted = if (live.updater) |u| u.updatedFrom() != null else false;
    if (restarted or old != null) {
        const now = if (live.updater) |u| u.current else old.?;
        s.note = std.fmt.bufPrint(&note_buf, "Updated to {s}", .{now}) catch "Updated";
    } else Live.toggle(&live);
    try app.run();
}
