//! The launcher panel: the query, then what it finds in sections, then a
//! footer naming what Return does. Neutral glass, a hairline rim, 40-point
//! rows, the selection a grey step that slides between them. Nothing moves
//! while nothing happens: frames come from keys, and from height settling.
const std = @import("std");
const font = @import("font.zig");
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const motion = ui.motion;
const Index = @import("apps.zig").Index;
const results = @import("results.zig");
const suggest = @import("suggest.zig");
const settings_view = @import("settings_view.zig");
const SettingsHost = @import("settings_host.zig").SettingsHost;
const Row = results.Row;
const apps = @import("apps.zig");
const search_mod = @import("search.zig");
const navigation = @import("navigation.zig");
const abbreviations = @import("abbreviations.zig");
const carry = @import("carry.zig");
const system = @import("system_commands.zig");
const system_view = @import("system_view.zig");

/// What the panel asks of whatever shows it (the window, or the film).
pub const Host = struct {
    ctx: *anyopaque,
    /// Opens an app's path or a URL.
    open: *const fn (ctx: *anyopaque, target: []const u8) void,
    hide: *const fn (ctx: *anyopaque) void,
    /// The panel's height changed: a window follows it.
    resize: ?*const fn (ctx: *anyopaque, h: f32) void = null,
    /// Google's completions of a query aren't known: ask for them, and
    /// answer with `Nanolight.answered`. Without it, none are listed.
    suggest: ?*const fn (ctx: *anyopaque, query: []const u8) void = null,
    /// Shows a search's page in the panel, over `webArea`; null takes it
    /// away. Without it, searches open in the browser.
    preview: ?*const fn (ctx: *anyopaque, url: ?[]const u8) void = null,
    /// Settings (the shortcut, login, sync, updates). Without it the
    /// screen still draws, and changes nothing the app keeps.
    settings: ?*const SettingsHost = null,
    /// Requests just this folder's immediate contents; null cancels it.
    browse: ?*const fn (ctx: *anyopaque, path: ?[]const u8) void = null,
    home: ?[]const u8 = null,
    /// Does a command of the computer's own (system_actions.zig).
    system: ?*const fn (ctx: *anyopaque, id: system.Id) void = null,
};

pub const width: f32 = 680;

/// The app's icon (icon.png, made smaller), for the panel and the film.
pub const icon_png = @embedFile("icon-256.png");

/// The app's icon, `size` points square.
pub fn appIcon(c: *ui.Context, size: f32) void {
    _ = ui.image(c, .{ .key = "nanolight-icon", .bytes = icon_png, .max_width = size, .max_height = size, .radius = 0, .scale = 2 });
}
pub const header_h = 58;
const row_h = 40;
const calc_h = 92;
const section_h = 28;
pub const footer_h = 38;
const list_pad = 6;
/// The room a window leaves round the panel for its shadow (`Nanolight.margin`).
pub const shadow_margin: f32 = 40;
/// The tallest the panel gets: every app row, the three web rows and
/// Google's completions, under three section heads (math lists fewer), or
/// a search's page. The window is this tall.
pub const max_height: f32 = header_h + footer_h + 2 + list_pad * 2 + results.max_rows * row_h + 3 * section_h;

/// Where a search's page goes in a panel `h` tall: from `y` down from its
/// top, `h` tall, between the header and the footer, the panel's width.
pub fn webArea(h: f32) struct { y: f32, h: f32 } {
    return .{ .y = header_h + 1, .h = @max(0, h - header_h - footer_h - 2) };
}
/// The film's and the promo's spring (motions.zig names every motion).
pub const spring = motions.film_spring;
const slide: motion.Spring = .{ .stiffness = 700, .damping = 52 };
const motions = @import("motions.zig");

pub const Palette = @import("palette.zig").Palette;
pub const palette = @import("palette.zig").palette;

pub const Nanolight = struct {
    index: *Index,
    query: ui.TextBuffer = .{},
    res: results.Results = .{},
    sel: usize = 0,
    /// The query the rows were built for.
    built: u64 = 1,
    host: ?Host = null,
    /// Draws its own Liquid Glass (over a desktop nanoui painted, as the
    /// film does); otherwise the window's system glass is under it.
    own_glass: bool = false,
    /// Clear room round the panel in its window, for its shadow.
    margin: f32 = 0,
    /// The window fades in as it shows, the system's glass with it
    /// (panel_mac.zig): the panel has no entrance of its own (issue #9).
    window_fades: bool = false,
    /// Return sends a Google search to the browser and ⌘↩ shows it in
    /// the panel, the other way round from the default (issue #10).
    searches_out: bool = false,
    /// Each showing gets a new one: the panel comes in again.
    shown: u32 = 0,
    copied_at: f64 = -10,
    kv: ?nanoui.kv.Store = null,
    spans: [results.max_rows][16]ui.Span = undefined,
    url_buf: [1024]u8 = undefined,
    last_h: f32 = 0,
    /// The query as it was shown: selected, so no completion after it yet.
    revealed: u64 = 0,
    /// Said in the footer in place of the name ("Updated to 0.1.3"), if set.
    note: []const u8 = "",
    /// The first-run welcome, drawn while it is active.
    onboard: ?*@import("onboard.zig").Onboard = null,
    /// Google's completions: whether to ask, those listed, the answers.
    suggest_on: bool = true,
    web: suggest.List = .{},
    cache: suggest.Cache = .{},
    /// A search's page is in the panel, for the query as it was then.
    previewing: bool = false,
    preview_q: u64 = 0,
    preview_buf: [1024]u8 = undefined,
    preview_url: []const u8 = "",
    /// Settings, drawn in the panel in place of the rows.
    settings_ui: settings_view.Settings = .{},
    ext: ?*@import("command_view.zig").Ext = null,
    /// Choosing an app for a shortcut of its own (Settings' App
    /// Shortcuts): Return takes the app to Settings rather than opening it.
    picking: bool = false,
    picking_alias: bool = false,
    book: ?*abbreviations.Book = null,
    nav: navigation.State = .{},
    accepted: navigation.Accepted = .{},
    tab_latched: bool = false,
    navigation_handled: bool = false,
    /// The last answer taken, by Return or Tab, which the next calculation
    /// can go on from (carry.zig). Memory-only: outlives hiding the panel.
    last: ?carry.Last = null,
    /// What the query goes on from: `last` as it was when the query was typed.
    base: ?carry.Last = null,
    base_for: u64 = 0,
    /// The answer Tab put in the field, as it was put: not asked of Google.
    carried: u64 = 0,
    /// "Restart?", asked in the panel in place of the rows (system_view.zig).
    confirm: system_view.Confirm = .{},

    /// A recalled panel always opens at the main launcher.
    pub fn reveal(s: *Nanolight) void {
        if (s.ext) |e| e.stop();
        s.back();
        s.leaveFolder();
        s.settings_ui.hide();
        s.confirm.id = null;
        s.query.clear();
        s.web = .{};
        s.accepted = .{};
        s.sel = 0;
        s.res = .{};
        s.tab_latched = false;
        s.navigation_handled = false;
        s.picking = false;
        s.picking_alias = false;
        s.shown +%= 1;
        // Suggestions follow what was opened since.
        s.built = 1;
        s.revealed = std.hash.Wyhash.hash(0, s.query.text());
        s.query.want_selection = .{ 0, s.query.text().len };
        s.query.focus();
    }

    /// The panel's height for the rows it lists.
    pub fn height(s: *const Nanolight) f32 {
        if (s.settings_ui.open) return settings_view.height;
        if (s.ext) |e| if (e.open) return e.height();
        if (s.confirm.id != null) return system_view.height;
        if (s.previewing) return max_height;
        var h: f32 = header_h + footer_h + 1;
        if (s.res.n == 0) return h + if (s.nav.active) @as(f32, row_h) else 0;
        h += 1 + list_pad * 2;
        for (s.res.slice(), 0..) |r, i| {
            h += if (r.kind == .calc) calc_h else row_h;
            if (s.res.section(i) != null) h += section_h;
        }
        return h;
    }

    /// The window's view: the panel, `margin` in from the window's edges.
    pub fn view(s: *Nanolight, c: *ui.Context) void {
        ui.key(c, c.print("panel-{d}", .{s.shown}));
        // On the Mac the window fades in instead (panel_mac.zig, issue #9).
        const f = if (s.window_fades) motion.Frame{} else motions.enter(c, motions.panel_show, motions.panel_from);
        const root = ui.div(c).wFull().p(s.margin).motion(f);
        defer root.end();
        s.panel(c);
    }

    pub fn panel(s: *Nanolight, c: *ui.Context) void {
        const p = palette(c.theme.dark);
        const shell = ui.div(c).column().w(width).rounded(18).border(p.hair).clip();
        if (s.own_glass) {
            _ = shell.glass(.{ .tint = if (c.theme.dark) ui.Color.black.alpha(0.42) else ui.Color.white.alpha(0.5) })
                .shadows(&.{ .{ .color = .{ .a = 0.22 }, .blur = 4, .y = 1 }, .{ .color = .{ .a = 0.28 }, .blur = 40, .y = 18 } });
        } else {
            // The system's shadow is off (its outline drew a black ring
            // round the panel): this one is soft, and outside the panel
            // only, so the glass under it stays clear.
            _ = shell.bg(p.fill).shadows(&.{
                .{ .color = .{ .a = 0.16 }, .blur = 3, .y = 1, .knockout = true },
                .{ .color = .{ .a = 0.24 }, .blur = 28, .y = 12, .knockout = true },
            });
        }
        defer shell.end();
        if (s.onboard) |o| if (o.active) {
            const h = s.follow(c, o.height());
            const body = ui.div(c).column().wFull().h(h).clip();
            defer body.end();
            o.view(c, s, p);
            return;
        };
        if (s.settings_ui.open) return s.settings_ui.inPanel(c, s, p);
        // A native integration or user script command, while it runs.
        if (s.ext) |e| if (e.open) return e.panel(c, s, p);
        if (s.confirm.id) |id| return system_view.panel(c, s, p, id);

        s.keys(c);
        const submitted = s.header(c, p);
        s.rebuild();
        // Typing takes the page away: the rows are for the new words.
        if (s.previewing and std.hash.Wyhash.hash(0, s.query.text()) != s.preview_q) s.back();
        if (submitted) s.activate(c);
        const h = s.follow(c, s.height());
        {
            const body = ui.div(c).column().wFull().h(h - header_h).clip();
            defer body.end();
            if (s.previewing) {
                // Under the page, until it draws.
                ui.div(c).wFull().h(1).bg(p.hair).end();
                const wait = ui.div(c).wFull().h(webArea(h).h).center();
                defer wait.end();
                ui.text(c, "Searching Google…", .{ .size = 13, .color = p.sub.alpha(0.8) });
            } else if (s.res.n > 0) {
                ui.div(c).wFull().h(1).bg(p.hair).end();
                s.list(c, p);
            } else if (s.nav.active) {
                const empty = ui.div(c).row().wFull().h(row_h).px(18).itemsCenter();
                defer empty.end();
                ui.text(c, if (s.nav.note.len > 0) s.nav.note else "No matching items in this folder", .{ .size = 12.5, .color = p.sub });
            }
            ui.spacer(c);
            s.footer(c, p);
        }
    }

    /// The panel's height, springing to `target`; a window follows it.
    pub fn follow(s: *Nanolight, c: *ui.Context, target: f32) f32 {
        const h = motion.number(c, "panel-h", @min(target, max_height), .{ .spring = spring });
        if (s.host) |host| if (host.resize) |f| if (@abs(h - s.last_h) > 0.25) {
            s.last_h = h;
            f(host.ctx, h);
        };
        return h;
    }

    /// Arrows, ^N/^P and Escape, before the field sees them.
    fn keys(s: *Nanolight, c: *ui.Context) void {
        const S = ui.Shortcut;
        if (s.previewing) {
            if (c.shortcut(.{ .key = S.enter, .cmd = true })) s.go(s.preview_url);
            if (c.shortcut(.{ .key = S.escape })) s.back();
            return;
        }
        // ⌘,: Settings, as on the Mac. The comma never reaches the field.
        if (c.shortcut(.{ .key = ',', .cmd = true })) return s.openSettings();
        // ⌘↩: a search in the browser rather than in the panel.
        if (c.shortcut(.{ .key = S.enter, .cmd = true })) s.activateOut(c);
        if (s.book != null and c.shortcut(.{ .key = 'a', .cmd = true, .shift = true })) s.assignSelected();
        if (s.nav.active and c.shortcut(.{ .key = S.up, .cmd = true })) s.parentFolder();
        var tab = c.shortcut(.{ .key = S.tab });
        for (c.input.ops) |op| if (op == .command and op.command == .insert_tab and !c.input.shift) {
            tab = true;
        };
        if (!tab) s.tab_latched = false;
        if (s.answer()) |a| {
            if (tab and !s.tab_latched and s.atEnd(c)) {
                s.tab_latched = true;
                s.carryOn(a);
            } else if (s.rightAtEnd(c)) {
                c.input.ops = &.{};
                s.carryOn(a);
            }
        } else if (tab and !s.tab_latched and s.atEnd(c)) {
            s.tab_latched = true;
            _ = s.completeSelected();
        }
        const n = s.res.n;
        if (c.shortcut(.{ .key = S.down }) or c.shortcut(.{ .key = 'n', .ctrl = true })) {
            if (n > 0) s.sel = (s.sel + 1) % n;
        }
        if (c.shortcut(.{ .key = S.up }) or c.shortcut(.{ .key = 'p', .ctrl = true })) {
            if (n > 0) s.sel = (s.sel + n - 1) % n;
        }
        // ⌘1…⌘9: the row of that number, at once.
        for (0..@min(n, 9)) |k| if (c.shortcut(.{ .key = @intCast('1' + k), .cmd = true })) {
            s.sel = k;
            s.activate(c);
        };
        if (c.shortcut(.{ .key = S.escape })) {
            if (s.nav.active) {
                s.navigation_handled = true;
                if (s.nav.leaf(s.query.text()).len > 0) s.query.set(s.nav.prefix()) else s.parentFolder();
                s.query.focus();
            } else if (s.query.text().len > 0) {
                s.query.clear();
            } else if (s.picking) {
                // Back to Settings, no app chosen.
                s.picking = false;
                s.settings_ui.show();
            } else if (s.host) |h| h.hide(h.ctx);
        }
    }

    fn header(s: *Nanolight, c: *ui.Context, p: Palette) bool {
        const bar = ui.div(c).row().wFull().h(header_h).px(18).gap(12).itemsCenter();
        defer bar.end();
        ui.icon(c, "magnifyingglass", .{ .size = 19, .weight = .medium, .color = p.sub, .frame = 22 });
        s.rebuild();
        const before_len = s.query.text().len;
        const before_hash = std.hash.Wyhash.hash(0, s.query.text());
        const selected = s.selectedItem();
        var old_leaf: [64]u8 = undefined;
        const leaf_text = s.leaf();
        const old_len = if (leaf_text.len <= old_leaf.len) leaf_text.len else 0;
        @memcpy(old_leaf[0..old_len], leaf_text[0..old_len]);
        // Native input methods deliver Tab as a text command as well as
        // a key. A completed item must not also move focus out of search.
        const original_ops = c.input.ops;
        const original_key = c.input.key;
        defer c.input.ops = original_ops;
        defer c.input.key = original_key;
        const navigated = s.navigation_handled;
        s.navigation_handled = false;
        if (navigated) c.input.key = null;
        if (s.tab_latched or navigated) {
            const ops = c.arena.allocator().alloc(ui.TextOp, original_ops.len) catch unreachable;
            var nops: usize = 0;
            for (original_ops) |op| {
                if (s.tab_latched and op == .command and op.command == .insert_tab) continue;
                if (navigated and op == .command and (op.command == .move_line_start or op.command == .move_up or op.command == .cancel)) continue;
                ops[nops] = op;
                nops += 1;
            }
            c.input.ops = ops[0..nops];
        }
        const r = ui.textField(c, &s.query, .{
            .suggestion = s.completion(),
            .bare = true,
            .size = 21,
            .width = .fill,
            .placeholder = if (s.picking_alias) "Choose an item for an abbreviation…" else if (s.picking) "Choose an app for a shortcut…" else "Search apps, files, settings…",
            .placeholder_color = p.sub.alpha(0.75),
            .color = p.text,
        });
        if (r.accepted) if (selected) |item| {
            if (!s.picking) if (s.book) |b| b.learn(s.scope(), old_leaf[0..old_len], item);
            s.accepted.set(s.query.text(), item.path);
        };
        const q = s.query.text();
        if (q.len == before_len + 1 and q[q.len - 1] == '/' and std.hash.Wyhash.hash(0, q[0..before_len]) == before_hash and before_len > 0) {
            if (selected) |item| if (item.kind == .folder) {
                const math = !s.nav.active and mathPrefix(q[0..before_len]) and !s.accepted.matches(q[0..before_len], item.path);
                if (!math) s.enterFolder(item, old_leaf[0..old_len]);
            };
        }
        return r.submitted;
    }

    fn atEnd(s: *const Nanolight, c: *ui.Context) bool {
        if (s.query.want_selection) |sel| return sel[0] == s.query.text().len and sel[1] == sel[0];
        if (s.query.want_caret) |at| return at == s.query.text().len;
        if (c.edits.get(s.query.last_id)) |e| return e.caret == s.query.text().len and e.anchor == e.caret and e.marked == null;
        return true;
    }

    fn answer(s: *const Nanolight) ?carry.Last {
        if (s.res.n == 0) return null;
        return switch (s.res.rows[@min(s.sel, s.res.n - 1)].kind) {
            .calc => s.res.value,
            else => null,
        };
    }

    fn rightAtEnd(s: *const Nanolight, c: *ui.Context) bool {
        const ops = c.input.ops;
        if (!s.atEnd(c) or ops.len != 1) return false;
        return switch (ops[0]) {
            .command => |cmd| cmd == .move_right,
            else => false,
        };
    }

    fn carryOn(s: *Nanolight, a: carry.Last) void {
        s.last = a;
        var buf: [64]u8 = undefined;
        const t = carry.plain(&buf, a);
        s.query.set(t);
        s.query.want_selection = .{ t.len, t.len };
        s.carried = std.hash.Wyhash.hash(0, t);
    }

    pub fn continues(s: *const Nanolight, q: []const u8) bool {
        return std.hash.Wyhash.hash(0, q) == s.carried or carry.continues(q, s.base);
    }

    pub fn activeIndex(s: *const Nanolight) *Index {
        return if (s.nav.active) s.nav.index orelse s.index else s.index;
    }

    fn scope(s: *const Nanolight) []const u8 {
        return if (s.nav.active) s.nav.path() else "";
    }

    fn mathPrefix(text: []const u8) bool {
        var buf: [512]u8 = undefined;
        const expression = std.fmt.bufPrint(&buf, "({s})+0", .{text}) catch return false;
        return @import("calc.zig").eval(expression) != null;
    }
    fn leaf(s: *const Nanolight) []const u8 {
        return if (s.nav.active) s.nav.leaf(s.query.text()) else s.query.text();
    }

    fn selectedItem(s: *const Nanolight) ?apps.App {
        if (s.sel >= s.res.n or (s.nav.active and s.nav.loading)) return null;
        const r = s.res.rows[s.sel];
        return if (r.kind == .app) s.activeIndex().apps.items[r.app] else null;
    }

    fn requestFolder(s: *Nanolight, path: []const u8, prefix: []const u8) void {
        if (!s.nav.set(path, prefix)) return;
        s.res.n = 0;
        s.sel = 0;
        s.back();
        if (s.host) |h| if (h.browse) |f| {
            f(h.ctx, s.nav.path());
            return;
        };
        // Tests and renderers without a host can browse catalog entries.
        s.nav.index = s.index;
        s.nav.loading = false;
        s.nav.note = "";
        s.countChildren();
    }

    pub fn browsed(s: *Nanolight, path: []const u8, ix: *Index, note: []const u8) void {
        if (!s.nav.active or !std.mem.eql(u8, s.nav.path(), path)) return;
        s.nav.index = ix;
        s.nav.loading = false;
        s.nav.note = note;
        s.nav.status = note;
        s.countChildren();
        s.built = 1;
    }

    fn countChildren(s: *Nanolight) void {
        s.nav.count = 0;
        const ix = s.nav.index orelse return;
        for (ix.apps.items) |a| if (!std.mem.eql(u8, a.path, s.nav.path()) and std.mem.eql(u8, std.fs.path.dirname(a.path) orelse "", s.nav.path())) {
            s.nav.count += 1;
        };
    }

    pub fn leaveFolder(s: *Nanolight) void {
        const active = s.nav.active;
        s.nav.clear();
        if (active) if (s.host) |h| if (h.browse) |f| f(h.ctx, null);
        s.built = 1;
    }

    fn folderMatch(s: *Nanolight, ix: *Index, query: []const u8, scope_in: []const u8) ?apps.App {
        const choices = if (s.book) |b| b.matches(scope_in, query) else abbreviations.Matches{};
        const ranking: navigation.Ranking = .{ .index = ix, .scope = scope_in, .choices = choices, .folders_only = true, .accepted = &s.accepted, .query = query };
        var best: [1]search_mod.Ranked = undefined;
        if (search_mod.rankWith(query, ix.names.items, ix.launches.items, &best, ranking.options()) == 0) return null;
        return ix.apps.items[best[0].index];
    }

    fn enterFolder(s: *Nanolight, item: apps.App, abbreviation: []const u8) void {
        if (s.picking and !s.picking_alias) return;
        if (!s.picking) if (s.book) |b| b.learn(s.scope(), abbreviation, item);
        var prefix_buf: [navigation.max_path]u8 = undefined;
        const prefix = std.fmt.bufPrint(&prefix_buf, "{s}{s}/", .{ if (s.nav.active) s.nav.prefix() else "", item.name }) catch return;
        // Copy the path before invalidating a borrowed directory index.
        var path_buf: [navigation.max_path]u8 = undefined;
        if (item.path.len >= path_buf.len) return;
        @memcpy(path_buf[0..item.path.len], item.path);
        s.query.set(prefix);
        s.query.want_selection = .{ prefix.len, prefix.len };
        s.requestFolder(path_buf[0..item.path.len], prefix);
        s.built = 1;
    }

    /// Resolve one explicit directory at a time. A pasted multi-component
    /// path resumes here as each directory's asynchronous answer arrives.
    fn route(s: *Nanolight) void {
        const q = s.query.text();
        if (s.nav.active and !s.nav.containsQuery(q)) s.leaveFolder();
        if (s.picking and !s.picking_alias) return;
        for (0..64) |_| {
            if (s.nav.active) {
                if (s.nav.loading) return;
                const remaining = s.nav.leaf(q);
                const slash = std.mem.indexOfScalar(u8, remaining, '/') orelse {
                    s.nav.note = s.nav.status;
                    return;
                };
                const part = remaining[0..slash];
                if (part.len == 0 or std.mem.eql(u8, part, ".") or std.mem.eql(u8, part, "..")) {
                    s.nav.note = "Use the parent-folder shortcut to go back.";
                    return;
                }
                const item = s.folderMatch(s.activeIndex(), part, s.nav.path()) orelse {
                    s.nav.note = "Folder not found, or it is a link or package.";
                    return;
                };
                const prefix_len = s.nav.prefix_len + slash + 1;
                var path_buf: [navigation.max_path]u8 = undefined;
                if (item.path.len >= path_buf.len) return;
                @memcpy(path_buf[0..item.path.len], item.path);
                s.requestFolder(path_buf[0..item.path.len], q[0..prefix_len]);
                continue;
            }
            if (@import("calc.zig").eval(q) != null or @import("units.zig").parse(q) != null or s.continues(q)) return;
            const slash = std.mem.indexOfScalar(u8, q, '/') orelse return;
            if (@import("builtin").os.tag == .windows and slash == 2 and std.ascii.isAlphabetic(q[0]) and q[1] == ':') {
                s.requestFolder(q[0..3], q[0..3]);
                continue;
            }
            // Keep URL schemes and an unfinished division expression in
            // their existing modes, even if similarly named folders exist.
            if (std.mem.indexOfScalar(u8, q[0..slash], ':') != null) return;
            if (slash > 0 and mathPrefix(q[0..slash])) return;
            if (slash == 0) {
                if (@import("builtin").os.tag == .windows) {
                    const home = (if (s.host) |h| h.home else null) orelse return;
                    if (home.len < 2 or home[1] != ':') return;
                    var drive: [3]u8 = .{ home[0], ':', '/' };
                    s.requestFolder(&drive, "/");
                } else s.requestFolder("/", "/");
            } else if (std.mem.eql(u8, q[0..slash], "~")) {
                const home = if (s.host) |h| h.home else null;
                s.requestFolder(home orelse return, q[0 .. slash + 1]);
            } else {
                const item = s.folderMatch(s.index, q[0..slash], "") orelse return;
                s.requestFolder(item.path, q[0 .. slash + 1]);
            }
        }
        s.nav.note = "That path contains too many folder levels.";
    }

    pub fn parentFolder(s: *Nanolight) void {
        if (!s.nav.active) return;
        s.navigation_handled = true;
        var query_buf: [navigation.max_path]u8 = undefined;
        const prefix = s.nav.prefix();
        const without_slash = prefix[0 .. prefix.len - 1];
        const prior = std.mem.lastIndexOfScalar(u8, without_slash, '/');
        if (prior == null or s.nav.path().len == 1) {
            const text = std.fmt.bufPrint(&query_buf, "{s}", .{without_slash}) catch return;
            s.leaveFolder();
            s.query.set(text);
        } else {
            const parent = std.fs.path.dirname(s.nav.path()) orelse return;
            const text = std.fmt.bufPrint(&query_buf, "{s}", .{without_slash}) catch return;
            var path_buf: [navigation.max_path]u8 = undefined;
            @memcpy(path_buf[0..parent.len], parent);
            s.query.set(text);
            s.requestFolder(path_buf[0..parent.len], text[0 .. prior.? + 1]);
        }
        s.query.focus();
        s.built = 1;
    }

    /// What the query is the start of, drawn faintly after the caret; →
    /// or Tab takes it. The top app's name when one is listed first ("saf"
    /// → "ari"), else Google's first completion that goes on from the
    /// words ("liquid gl" → "ass"), so it is one key away, not a walk
    /// down the rows. Return never takes it: Return is the selected row.
    fn completion(s: *const Nanolight) []const u8 {
        const q = s.leaf();
        if (q.len == 0 or s.res.n == 0 or std.hash.Wyhash.hash(0, s.query.text()) == s.revealed) return "";
        const selected = s.res.rows[@min(s.sel, s.res.n - 1)];
        const r = if (selected.kind == .app) selected else s.res.rows[0];
        if (r.kind == .app) {
            const name = s.activeIndex().apps.items[r.app].name;
            if (name.len <= q.len or !std.ascii.startsWithIgnoreCase(name, q)) return "";
            return name[q.len..];
        }
        if (r.kind != .search_web) return "";
        for (0..s.web.n) |i| {
            const w = s.web.get(i);
            if (w.len > q.len and std.ascii.startsWithIgnoreCase(w, q)) return w[q.len..];
        }
        return "";
    }

    /// Accept the selected item and learn the abbreviation before
    /// replacing the final path component. Web completions stay inline.
    pub fn completeSelected(s: *Nanolight) bool {
        if (s.selectedItem()) |item| {
            if (!s.picking) if (s.book) |b| b.learn(s.scope(), s.leaf(), item);
            var buf: [navigation.max_path]u8 = undefined;
            const text = std.fmt.bufPrint(&buf, "{s}{s}", .{ if (s.nav.active) s.nav.prefix() else "", item.name }) catch return false;
            s.query.set(text);
            s.query.want_selection = .{ text.len, text.len };
            s.accepted.set(text, item.path);
            s.query.focus();
            return true;
        }
        const more = s.completion();
        if (more.len == 0) return false;
        var buf: [navigation.max_path]u8 = undefined;
        const text = std.fmt.bufPrint(&buf, "{s}{s}", .{ s.query.text(), more }) catch return false;
        s.query.set(text);
        s.query.want_selection = .{ text.len, text.len };
        s.query.focus();
        return true;
    }

    /// The rows for the query, if it changed since they were built: with
    /// what is known of Google's completions of it, asked for if not all.
    pub fn rebuild(s: *Nanolight) void {
        const q = s.query.text();
        const h = std.hash.Wyhash.hash(0, q);
        if (h == s.built) return;
        s.built = h;
        // "Copied" was the last answer's: new words end it at once.
        s.copied_at = -10;
        if (h != s.base_for) {
            s.base = s.last;
            s.base_for = h;
        }
        if (h != s.carried) s.carried = 0;
        if (s.accepted.text_len > 0 and !std.ascii.eqlIgnoreCase(s.accepted.text_buf[0..s.accepted.text_len], q)) s.accepted.text_len = 0;
        s.route();
        s.built = h;
        s.web.n = 0;
        if (!s.nav.active) if (s.host) |host| if (host.suggest) |ask| if (s.suggest_on and suggest.eligible(q) and @import("calc.zig").eval(q) == null and @import("units.zig").parse(q) == null and !s.continues(q)) {
            if (!s.cache.lookup(q, &s.web)) ask(host.ctx, q);
        };
        s.fill();
        // The first row: an app, the answer, or the search for what was
        // typed; never a completion nobody picked (they come after it).
        s.sel = 0;
    }

    fn fill(s: *Nanolight) void {
        const ix = s.activeIndex();
        const query = s.leaf();
        const choices = if (s.book) |b| b.matches(s.scope(), query) else abbreviations.Matches{};
        const ranking: navigation.Ranking = .{ .index = ix, .choices = choices, .scope = s.scope(), .accepted = &s.accepted, .query = s.query.text() };
        if (s.nav.active) {
            s.res.buildFolder(query, if (s.nav.index == null or s.nav.loading or std.mem.indexOfScalar(u8, query, '/') != null) &.{} else ix.names.items, ix.launches.items, ranking.options());
            return;
        }
        var sug: [results.max_apps]u32 = undefined;
        // Only an empty query lists them (results.zig): not worked out per key.
        const ns = if (std.mem.trim(u8, s.query.text(), " ").len == 0) ix.suggestions(&sug) else 0;
        var web: [suggest.max_rows][]const u8 = undefined;
        s.res.base = s.base;
        s.res.buildWith(s.query.text(), ix.names.items, ix.launches.items, sug[0..ns], s.web.slices(&web), ranking.options());
        s.res.mixed = false;
        for (s.res.slice()) |r| if (r.kind == .app and ix.apps.items[r.app].kind != .app) {
            s.res.mixed = true;
            break;
        };
    }

    /// Background discovery can finish while the user moves through the
    /// list. Keep the selected target by path, never by its old position.
    /// Ownership of `fresh` moves into the existing Index pointer.
    pub fn reindex(s: *Nanolight, fresh: Index) void {
        var selected: ?Row = if (s.sel < s.res.n) s.res.rows[s.sel] else null;
        const independent = s.nav.active and s.nav.index != null and s.nav.index.? != s.index;
        if (!independent) if (selected) |*r| if (r.kind == .app) {
            if (fresh.findPath(s.index.apps.items[r.app].path)) |i| r.app = i else selected = null;
        };
        s.index.deinit();
        s.index.* = fresh;
        s.built = 1;
        s.rebuild();
        if (selected) |wanted| for (s.res.slice(), 0..) |r, i| {
            if (r.kind != wanted.kind) continue;
            if (r.kind == .app and r.app != wanted.app) continue;
            if (r.kind == .suggest and r.web != wanted.web) continue;
            s.sel = i;
            break;
        };
    }

    /// Google's completions of `typed` (what `Host.suggest` asked): kept,
    /// and listed if it is still what is typed. The selection stays on the
    /// row it was on, wherever that row now is: Return a moment after
    /// typing does what the panel showed, not a completion that just came.
    pub fn answered(s: *Nanolight, typed: []const u8, said: *const suggest.List) void {
        // Turned off while it was asked: nothing is shown, or kept.
        if (!s.suggest_on or s.nav.active) return;
        s.cache.put(typed, said);
        if (!suggest.same(typed, s.query.text())) return;
        const was: ?Row = if (s.sel < s.res.n) s.res.rows[s.sel] else null;
        var was_text: [suggest.max_len]u8 = undefined;
        var was_len: usize = 0;
        if (was) |r| if (r.kind == .suggest) {
            const w = s.web.get(r.web);
            @memcpy(was_text[0..w.len], w);
            was_len = w.len;
        };
        s.web = said.*;
        s.fill();
        s.sel = 0;
        const r = was orelse return;
        for (s.res.slice(), 0..) |now, i| {
            const same_row = now.kind == r.kind and switch (r.kind) {
                .app => now.app == r.app,
                .suggest => suggest.same(s.web.get(now.web), was_text[0..was_len]),
                else => true,
            };
            if (same_row) {
                s.sel = i;
                return;
            }
        }
    }

    fn list(s: *Nanolight, c: *ui.Context, p: Palette) void {
        const box = ui.div(c).column().wFull().p(list_pad);
        defer box.end();
        // Where the selected row is, so the highlight can slide to it.
        var y: f32 = 0;
        var sel_y: f32 = 0;
        var sel_h: f32 = row_h;
        for (s.res.slice(), 0..) |r, i| {
            if (s.res.section(i) != null) y += section_h;
            const rh: f32 = if (r.kind == .calc) calc_h else row_h;
            if (i == s.sel) {
                sel_y = y;
                sel_h = rh;
            }
            y += rh;
        }
        // A new list: the highlight is there at once; moving in it, it slides.
        // Avoid bare "{d}" with u64: nanoui's runtime fast path casts "{d}" to i64.
        const fresh = c.print("{d}y", .{s.built});
        const hy = motion.number(c, fresh, sel_y, .{ .spring = slide });
        const hh = motion.number(c, c.print("{d}h", .{s.built}), sel_h, .{ .spring = slide });
        ui.div(c).absolute().offset(0, hy).w(width - list_pad * 2).h(hh).rounded(10).bg(p.sel).border(p.rim).end();
        for (s.res.slice(), 0..) |r, i| {
            if (s.res.section(i)) |name| {
                const head = ui.div(c).row().wFull().h(section_h).px(12).pb(6).itemsEnd();
                defer head.end();
                ui.text(c, name, .{ .size = 11.5, .weight = .semibold, .color = p.sub.alpha(0.85) });
            }
            s.row(c, p, i, r);
        }
    }

    fn row(s: *Nanolight, c: *ui.Context, p: Palette, i: usize, r: Row) void {
        const big = r.kind == .calc;
        const d = ui.div(c).row().wFull().h(if (big) calc_h else row_h).px(10).gap(12).itemsCenter().control();
        defer d.end();
        if (d.clicked()) {
            s.sel = i;
            s.activate(c);
        }
        if (big) return s.calcCard(c, p);
        s.tile(c, p, r);
        const q = s.query.text();
        switch (r.kind) {
            .calc => unreachable,
            .app => {
                const a = s.activeIndex().apps.items[r.app];
                const words = ui.div(c).column().grow().minW(0).gap(2);
                defer words.end();
                ui.richText(c, a.name, s.highlight(i, r, p), .{ .size = 13.5, .weight = .medium, .color = p.text.alpha(0.82), .truncate = .ellipsis });
                ui.text(c, a.folder, .{ .size = 11, .color = p.sub.alpha(0.8), .truncate = .ellipsis });
            },
            .settings => {
                ui.text(c, "Keyspark Settings", .{ .size = 13.5, .weight = .medium, .color = p.text });
                ui.text(c, "Shortcut, sync, updates", .{ .size = 12, .color = p.sub.alpha(0.8) });
            },
            .system => {
                ui.richText(c, system.all[r.app].name, s.highlight(i, r, p), .{ .size = 13.5, .weight = .medium, .color = p.text.alpha(0.82) });
                ui.text(c, "System", .{ .size = 12, .color = p.sub.alpha(0.8) });
            },
            .suggest => {
                const w = s.web.get(r.web);
                ui.richText(c, w, s.added(i, w, p), .{ .size = 13.5, .color = p.text.alpha(0.72), .truncate = .ellipsis });
            },
            .ask_grok, .search_x, .search_web => {
                const verb = switch (r.kind) {
                    .ask_grok => "Ask Grok",
                    .search_x => "Search X for",
                    else => "Search Google for",
                };
                ui.textf(c, .{ .size = 13.5, .weight = .medium, .color = p.text, .truncate = .ellipsis }, "{s} “{s}”", .{ verb, std.mem.trim(u8, q, " ") });
                ui.text(c, switch (r.kind) {
                    .ask_grok => "grok.com",
                    .search_x => "x.com · Latest",
                    else => "google.com",
                }, .{ .size = 12, .color = p.sub.alpha(0.8) });
            },
        }
        ui.spacer(c);
        if (i == s.sel) {
            ui.text(c, switch (r.kind) {
                .app, .settings => "Open",
                .system => "Run",
                else => "Go",
            }, .{ .size = 12, .weight = .medium, .color = p.sub });
            font.kbd(c, "↩");
        } else if (i < 9) font.keysf(c, .{ .size = 12, .weight = .medium, .color = p.sub.alpha(0.5), .tabular = true }, "{s}{d}", .{ results.mod, i + 1 });
    }

    fn calcCard(s: *Nanolight, c: *ui.Context, p: Palette) void {
        const copied = motions.notice(c, s.copied_at, motions.copied_hold, motions.notice_fade);
        @import("calc_card.zig").draw(c, p, s.query.text(), &s.res, copied);
    }

    /// The row's picture: the app's icon, or a symbol on a quiet tile.
    fn tile(s: *Nanolight, c: *ui.Context, p: Palette, r: Row) void {
        if (r.kind == .app) if (s.activeIndex().icon(r.app)) |png| {
            const box = ui.div(c).size(26, 26).center();
            defer box.end();
            _ = ui.image(c, .{ .key = s.activeIndex().apps.items[r.app].path, .bytes = png, .max_width = 26, .max_height = 26, .radius = 0, .scale = 1 });
            return;
        };
        const big = r.kind == .calc;
        const side: f32 = if (big) 34 else 26;
        const box = ui.div(c).size(side, side).rounded(if (big) 9 else 7).bg(p.tile).center();
        defer box.end();
        if (r.kind == .search_x) {
            ui.text(c, "𝕏", .{ .size = 15, .weight = .bold, .color = p.text });
            return;
        }
        if (r.kind == .system) return ui.icon(c, system.all[r.app].icon, .{ .size = 13, .weight = .medium, .color = p.text });
        ui.icon(c, switch (r.kind) {
            .calc => "plus.forwardslash.minus",
            .ask_grok => "sparkles",
            .search_web => "globe",
            .suggest => "magnifyingglass",
            .settings => "gearshape",
            .app => switch (s.activeIndex().apps.items[r.app].kind) {
                .command => "bolt.fill",
                .folder => "folder",
                .file => "doc",
                .setting => "gearshape",
                .app => "app.dashed",
            },
            else => "app.dashed",
        }, .{ .size = if (big) 16 else 13, .weight = .medium, .color = p.text });
    }

    /// The matched letters, full strength and heavier.
    fn highlight(s: *Nanolight, i: usize, r: Row, p: Palette) []const ui.Span {
        const hits = r.match.matched();
        var n: usize = 0;
        var k: usize = 0;
        while (k < hits.len and n < s.spans[i].len) {
            var end = k + 1;
            while (end < hits.len and hits[end] == hits[end - 1] + 1) end += 1;
            s.spans[i][n] = .{ .start = hits[k], .end = @as(u32, hits[end - 1]) + 1, .color = p.text, .weight = .semibold };
            n += 1;
            k = end;
        }
        return s.spans[i][0..n];
    }

    /// A completion as a search box shows it: the words typed plain, what
    /// it adds stronger.
    fn added(s: *Nanolight, i: usize, w: []const u8, p: Palette) []const ui.Span {
        const q = std.mem.trim(u8, s.query.text(), " ");
        if (q.len == 0 or w.len <= q.len or !std.ascii.startsWithIgnoreCase(w, q)) return &.{};
        s.spans[i][0] = .{ .start = @intCast(q.len), .end = @intCast(w.len), .color = p.text, .weight = .semibold };
        return s.spans[i][0..1];
    }

    fn footer(s: *Nanolight, c: *ui.Context, p: Palette) void {
        ui.div(c).wFull().h(1).bg(p.hair).end();
        const bar = ui.div(c).row().wFull().h(footer_h).px(16).gap(8).itemsCenter();
        defer bar.end();
        appIcon(c, 16);
        {
            const info = ui.div(c).grow().minW(0);
            defer info.end();
            ui.textf(c, .{ .size = 12, .weight = .medium, .color = p.sub.alpha(0.8), .truncate = .ellipsis }, "{s} · {d} items", .{ if (s.nav.active) (if (s.nav.note.len > 0) s.nav.note else "Folder") else if (s.note.len > 0) s.note else "Keyspark", if (s.nav.active) s.nav.count else s.index.apps.items.len });
        }
        {
            ui.key(c, "settings-gear");
            const g = ui.div(c).size(26, 26).rounded(7).center().control();
            defer g.end();
            _ = g.bg(motion.hoverBlend(c, "gear", g.hovered(), p.sel.alpha(0), p.sel));
            if (g.clicked()) s.openSettings();
            ui.icon(c, "gearshape", .{ .size = 13, .weight = .medium, .color = p.sub });
            ui.text(c, "Settings", .{ .size = 1, .color = p.sub.alpha(0) });
        }
        if (s.previewing) {
            ui.text(c, "Open in Browser", .{ .size = 12, .weight = .medium, .color = p.text.alpha(0.85) });
            font.kbd(c, results.mod ++ "↩");
            ui.div(c).w(1).h(14).bg(p.hair).end();
            ui.text(c, "Back", .{ .size = 12, .color = p.sub.alpha(0.8) });
            font.kbd(c, "esc");
            return;
        }
        if (s.res.n == 0) {
            if (s.nav.active) {
                ui.text(c, "Parent Folder", .{ .size = 12, .color = p.sub });
                font.kbd(c, results.mod ++ "↑");
            }
            return;
        }
        const cur = s.res.rows[@min(s.sel, s.res.n - 1)];
        if (s.book != null and !s.picking and cur.kind == .app) {
            const alias = ui.div(c).row().h(24).px(7).rounded(6).control().hover(p.sel);
            defer alias.end();
            if (alias.clicked()) s.assignSelected();
            ui.text(c, "Abbreviation…", .{ .size = 11.5, .color = p.sub });
        }
        const action = if (!s.picking) (if (cur.kind == .app) s.activeIndex().apps.items[cur.app].kind.action() else cur.kind.action()) else if (s.pickable(cur)) (if (s.picking_alias) "Choose Item" else "Choose App") else "Not an App";
        ui.text(c, action, .{ .size = 12, .weight = .medium, .color = p.text.alpha(0.85) });
        font.kbd(c, "↩");
        ui.div(c).w(1).h(14).bg(p.hair).end();
        if (s.answer() != null) {
            ui.text(c, "Use Answer", .{ .size = 12, .color = p.sub.alpha(0.8) });
            font.kbd(c, "⇥");
            ui.div(c).w(1).h(14).bg(p.hair).end();
        }
        ui.text(c, if (s.nav.active) "Parent" else "Close", .{ .size = 12, .color = p.sub.alpha(0.8) });
        font.kbd(c, if (s.nav.active) results.mod ++ "↑" else "esc");
    }

    /// Return on the selected row.
    pub fn activate(s: *Nanolight, c: *ui.Context) void {
        if (s.res.n == 0) return;
        const r = s.res.rows[@min(s.sel, s.res.n - 1)];
        if (s.picking) return s.chose(r);
        switch (r.kind) {
            .calc => {
                const a = s.answer() orelse return;
                var buf: [64]u8 = undefined;
                c.clipboard.write(c.clipboard.ctx, carry.plain(&buf, a));
                s.last = a;
                s.copied_at = c.time;
                return;
            },
            .app => {
                const ix = s.activeIndex();
                const item = ix.apps.items[r.app];
                if (s.book) |b| b.learn(s.scope(), s.leaf(), item);
                if (ix != s.index) if (s.kv) |kv| ix.load(kv);
                ix.opened(r.app, s.kv);
                if (ix != s.index) {
                    if (item.kind == .app) {
                        for (s.index.apps.items, s.index.launches.items) |a, *count| if (a.kind == .app and std.ascii.eqlIgnoreCase(a.name, item.name)) {
                            count.* = @max(count.*, ix.launches.items[r.app]);
                        };
                    } else if (s.index.findPath(item.path)) |i| s.index.launches.items[i] = @max(s.index.launches.items[i], ix.launches.items[r.app]);
                }
                s.go(item.path);
            },
            .ask_grok, .search_x => s.go(results.url(&s.url_buf, r.kind, s.query.text())),
            .search_web => s.search(s.query.text(), !s.searches_out),
            .settings => s.openSettings(),
            .system => system_view.activate(s, system.all[r.app].id),
            .suggest => {
                // Its words fill the field, as a search box's would.
                s.query.set(s.web.get(r.web));
                s.search(s.query.text(), !s.searches_out);
            },
        }
    }

    /// ⌘↩ on the selected row: a search goes where Return doesn't send it.
    fn activateOut(s: *Nanolight, c: *ui.Context) void {
        if (s.res.n == 0) return;
        const r = s.res.rows[@min(s.sel, s.res.n - 1)];
        switch (r.kind) {
            .search_web => s.search(s.query.text(), s.searches_out),
            .suggest => s.search(s.web.get(r.web), s.searches_out),
            else => s.activate(c),
        }
    }

    /// Google's page for `words`: in the panel when `in_panel` and the host
    /// can show it there, else in the browser.
    fn search(s: *Nanolight, words: []const u8, in_panel: bool) void {
        const h = s.host orelse return;
        const u = results.url(&s.preview_buf, .search_web, words);
        const show = (if (in_panel) h.preview else null) orelse return s.go(u);
        s.preview_url = u;
        s.previewing = true;
        s.preview_q = std.hash.Wyhash.hash(0, s.query.text());
        show(h.ctx, u);
    }

    /// Choosing an app for a shortcut (Settings' App Shortcuts): the
    /// search lists them as ever, and Return takes one back to Settings.
    pub fn pickApp(s: *Nanolight) void {
        s.leaveFolder();
        s.picking = true;
        s.picking_alias = false;
        s.query.clear();
        s.query.focus();
        s.sel = 0;
        s.built = 1;
    }

    /// Whether a row can have a shortcut: an app's (not a command's).
    pub fn pickable(s: *const Nanolight, r: Row) bool {
        if (r.kind != .app) return false;
        if (s.picking_alias) return true;
        const a = s.activeIndex().apps.items[r.app];
        return a.kind == .app and std.ascii.endsWithIgnoreCase(a.path, ".app");
    }

    fn chose(s: *Nanolight, r: Row) void {
        if (!s.pickable(r)) return;
        const a = s.activeIndex().apps.items[r.app];
        if (s.picking_alias) {
            s.picking = false;
            s.picking_alias = false;
            s.settings_ui.chooseAlias(s, a, s.leaf());
            return;
        }
        s.picking = false;
        s.query.clear();
        s.settings_ui.chooseApp(s, a.name, a.path);
    }

    pub fn pickAlias(s: *Nanolight) void {
        s.pickApp();
        s.picking_alias = true;
    }

    pub fn assignSelected(s: *Nanolight) void {
        const item = s.selectedItem() orelse return;
        if (s.book == null) return;
        s.settings_ui.chooseAlias(s, item, s.leaf());
    }

    pub fn openSettings(s: *Nanolight) void {
        s.back();
        s.settings_ui.show();
    }

    /// The rows again, the page gone.
    pub fn back(s: *Nanolight) void {
        if (!s.previewing) return;
        s.previewing = false;
        if (s.host) |h| if (h.preview) |f| f(h.ctx, null);
    }

    fn go(s: *Nanolight, target: []const u8) void {
        const h = s.host orelse return;
        h.open(h.ctx, target);
        h.hide(h.ctx);
    }
};
