//! Secondary actions for the launcher's result. Native integrations and
//! script commands still own their own action lists. Editing a shortcut
//! never edits the search underneath.
const std = @import("std");
const ui = @import("nanoui").ui;
const view = @import("view.zig");
const font = @import("font.zig");
const palette_mod = @import("palette.zig");
const results = @import("results.zig");
const personal = @import("personal.zig");
const Item = personal.Item;
const links = @import("quicklinks.zig");
const native = @import("app_actions.zig");
const S = ui.Shortcut;
const Panel = view.Nanolight;
const Palette = view.Palette;
const mac = @import("builtin").os.tag == .macos;

fn target(s: *Panel, r: results.Row, buf: []u8) ?Item {
    const q = s.query.text();
    switch (r.kind) {
        .app => {
            const app = s.activeIndex().apps.items[r.app];
            return switch (app.kind) {
                .app => .{ .kind = .app, .name = app.name, .target = app.path },
                .file, .folder => .{ .kind = .file, .name = app.name, .target = app.path },
                .setting => .{ .kind = .pane, .name = app.name, .target = app.path },
                .command => null,
            };
        },
        .saved => return s.library.items[r.app],
        .system => {
            const cmd = @import("system_commands.zig").all[r.app];
            return .{ .kind = .system, .name = cmd.name, .target = @tagName(cmd.id) };
        },
        .settings => return .{ .kind = .settings, .name = "Keyspark Settings", .target = "" },
        .search_web, .suggest, .ask_grok, .search_x => {
            const words = if (r.kind == .suggest) s.web.get(r.web) else q;
            return .{ .kind = .website, .name = words, .target = results.url(buf, r.kind, words) };
        },
        .calc => return null,
    }
}

const Action = enum { primary, alternate, copy, pin, alias, edit, new_link, manage, reveal, new_window, incognito, quit };
const Entry = struct { action: Action, label: []const u8, icon: []const u8, key: u8 = 0, shift: bool = false };
const row_h = 39;
const visible = 10;

pub const Menu = struct {
    mode: enum { closed, actions, manage, alias, link } = .closed,
    entries: [12]Entry = undefined,
    n: usize = 0,
    sel: usize = 0,
    window: @import("row_window.zig").Window = .{},
    fields: [3]ui.TextBuffer = @splat(.{}),
    editing: ?usize = null,
    message: []const u8 = "",
    confirming: bool = false,
    // Immutable snapshot: results can change while suggestions arrive.
    name_buf: [1024]u8 = undefined,
    path_buf: [links.max_url_len]u8 = undefined,
    item: ?Item = null,
    kind: ?results.Kind = null,

    pub fn deinit(m: *Menu) void {
        for (&m.fields) |*field| field.deinit();
    }

    fn add(m: *Menu, action: Action, label: []const u8, icon: []const u8, key: u8) void {
        m.entries[m.n] = .{ .action = action, .label = label, .icon = icon, .key = key, .shift = action == .incognito };
        m.n += 1;
    }

    pub fn show(m: *Menu, s: *Panel) void {
        m.mode = .actions;
        m.sel = 0;
        m.n = 0;
        m.window = .{};
        m.item = null;
        m.kind = null;
        m.message = "";
        if (s.sel < s.res.n) {
            const r = s.res.rows[s.sel];
            m.kind = r.kind;
            const primary_label = if (r.kind == .app) s.activeIndex().apps.items[r.app].kind.action() else r.kind.action();
            m.add(.primary, primary_label, "arrow.turn.down.left", 0);
            if ((r.kind == .search_web or r.kind == .suggest) and s.host != null and s.host.?.preview != null)
                m.add(.alternate, if (s.searches_out) "Preview in Keyspark" else "Open in Browser", "globe", 0);
            var buf: [links.max_url_len]u8 = undefined;
            if (target(s, r, &buf)) |it| {
                if (it.name.len <= m.name_buf.len and it.target.len <= m.path_buf.len) {
                    @memcpy(m.name_buf[0..it.name.len], it.name);
                    @memcpy(m.path_buf[0..it.target.len], it.target);
                    m.item = it;
                    m.item.?.name = m.name_buf[0..it.name.len];
                    m.item.?.target = m.path_buf[0..it.target.len];
                    m.itemActions(s, it);
                }
            } else if (s.query.text().len > 0) m.add(.copy, "Copy Query", "doc.on.doc", 'c');
        }
        m.add(.new_link, "Create Quicklink…", "plus", 'l');
        if (s.library.items.len > 0) m.add(.manage, "Manage Favorites & Shortcuts…", "slider.horizontal.3", 0);
    }

    fn itemActions(m: *Menu, s: *Panel, it: Item) void {
        const saved = if (s.library.find(it)) |i| s.library.items[i] else it;
        const path = it.target;
        const platform = s.host != null and s.host.?.app_action != null;
        if (it.kind == .app and platform) {
            if (native.supports(.new_window, path)) m.add(.new_window, "New Window", "macwindow", 'n');
            if (native.supports(.incognito, path)) m.add(.incognito, "New Incognito Window", "eye.slash", 'n');
        }
        switch (it.kind) {
            .file, .app => {
                if (platform and native.supports(.reveal, path)) m.add(.reveal, if (mac) "Reveal in Finder" else "Open Containing Folder", "folder", 'r');
                if (std.fs.path.isAbsolute(path)) m.add(.copy, "Copy Path", "doc.on.doc", 'c') else m.add(.copy, "Copy Name", "doc.on.doc", 'c');
            },
            .website, .quicklink => m.add(.copy, "Copy URL", "doc.on.doc", 'c'),
            else => m.add(.copy, "Copy Name", "doc.on.doc", 'c'),
        }
        if (it.valid()) m.add(.pin, if (saved.pinned) "Unpin from Favorites" else "Pin to Favorites", "pin", 'p');
        if (it.kind == .app) m.add(.alias, if (saved.keyword.len == 0) "Set Alias…" else "Edit Alias…", "text.cursor", 'e');
        if (it.kind == .quicklink) m.add(.edit, "Edit Quicklink…", "pencil", 'e');
        if (it.kind == .app and platform and native.supports(.quit, path)) m.add(.quit, "Quit Application", "power", 0);
    }

    pub fn close(m: *Menu, s: *Panel) void {
        m.mode = .closed;
        m.item = null;
        s.query.focus();
    }

    fn edit(m: *Menu, s: *Panel, at: ?usize, alias: bool) void {
        m.mode = if (alias) .alias else .link;
        m.editing = at;
        m.confirming = false;
        m.message = "";
        for (&m.fields) |*field| field.clear();
        if (at) |i| {
            const it = s.library.items[i];
            m.fields[0].set(it.keyword);
            if (!alias) {
                m.fields[1].set(it.name);
                m.fields[2].set(it.target);
            }
        }
        m.fields[0].focus();
    }

    fn change(m: *Menu, s: *Panel, at: ?usize, item: ?Item) void {
        const was_local = s.library.exact(s.query.text()) != null;
        s.library.change(s.index.gpa, s.kv, at, item) catch |err| {
            m.message = switch (err) {
                error.InUse => "That keyword is already in use.",
                error.PinLimit => "Unpin a favorite first. You can pin up to six.",
                error.Full => "Remove an unused shortcut first.",
                error.Invalid => "Check the name, keyword and URL.",
                else => "Could not save changes.",
            };
            return;
        };
        // Deleting or renaming a keyword must not turn the old private
        // search into a request to Google Suggestions.
        if (was_local and s.library.exact(s.query.text()) == null) s.query.clear();
        m.close(s);
        s.built = 1;
        s.rebuild();
    }

    fn submit(m: *Menu, s: *Panel) void {
        const word = std.mem.trim(u8, m.fields[0].text(), " ");
        const alias = m.mode == .alias;
        if ((!alias or word.len > 0) and !links.validKeyword(word)) {
            m.message = "Use 1–32 letters, numbers, dashes or underscores. Include a letter.";
            return;
        }
        if (alias) {
            var it = if (m.editing) |i| s.library.items[i] else m.item.?;
            it.keyword = word;
            return m.change(s, m.editing, if (word.len == 0 and !it.pinned) null else it);
        }
        const name = std.mem.trim(u8, m.fields[1].text(), " ");
        const url = std.mem.trim(u8, m.fields[2].text(), " ");
        if (name.len == 0 or !links.valid(url)) {
            m.message = if (name.len == 0) "Enter a name." else "Enter an http:// or https:// URL. Use {query} for search terms.";
            return;
        }
        const pinned = if (m.editing) |i| s.library.items[i].pinned else false;
        m.change(s, m.editing, .{ .kind = .quicklink, .name = name, .target = url, .keyword = word, .pinned = pinned });
    }

    fn run(m: *Menu, s: *Panel, c: *ui.Context, action: Action) void {
        const at = if (m.item) |it| s.library.find(it) else null;
        switch (action) {
            .primary, .alternate => {
                if (s.sel >= s.res.n or m.kind != s.res.rows[s.sel].kind) return m.close(s);
                if (m.item) |it| {
                    var buf: [links.max_url_len]u8 = undefined;
                    const now = target(s, s.res.rows[s.sel], &buf) orelse return m.close(s);
                    if (!now.same(it)) return m.close(s);
                }
                m.close(s);
                if (action == .primary) s.activate(c) else s.activateOut(c);
            },
            .alias, .edit => m.edit(s, at, action == .alias),
            .new_link => m.edit(s, null, false),
            .manage => {
                m.mode = .manage;
                m.sel = 0;
                m.window = .{};
                m.message = "";
            },
            .pin => {
                var it = if (at) |i| s.library.items[i] else m.item.?;
                it.pinned = !it.pinned;
                m.change(s, at, if (it.pinned or it.keyword.len != 0) it else null);
            },
            .copy => {
                var buf: [links.max_url_len]u8 = undefined;
                const text = if (m.item) |it| switch (it.kind) {
                    .app, .file => if (std.fs.path.isAbsolute(it.target)) it.target else it.name,
                    .website => it.target,
                    .quicklink => links.expand(&buf, it.target, personal.Library.terms(s.query.text())) orelse {
                        m.message = "Link too long.";
                        return;
                    },
                    else => it.name,
                } else s.query.text();
                c.clipboard.write(c.clipboard.ctx, text);
                m.close(s);
                s.note = "Copied";
            },
            .reveal, .new_window, .incognito, .quit => {
                const host = s.host orelse return;
                const send = host.app_action orelse return;
                const request: native.Action = switch (action) {
                    .reveal => .reveal,
                    .new_window => .new_window,
                    .incognito => .incognito,
                    .quit => .quit,
                    else => unreachable,
                };
                if (!send(host.ctx, request, m.item.?.target)) {
                    m.message = "Application or file unavailable.";
                    return;
                }
                m.close(s);
                host.hide(host.ctx);
            },
        }
    }

    fn count(m: *const Menu, s: *const Panel) usize {
        return if (m.mode == .manage) s.library.items.len else m.n;
    }

    pub fn height(m: *const Menu, s: *const Panel) f32 {
        const body: f32 = switch (m.mode) {
            .alias => 98,
            .link => 186,
            else => @floatFromInt(12 + row_h * @as(usize, @min(visible, m.count(s)))),
        };
        return view.header_h + view.footer_h + 2 + body;
    }

    pub fn panel(m: *Menu, s: *Panel, c: *ui.Context, p: Palette) void {
        const editing = m.mode == .alias or m.mode == .link;
        const managing = m.mode == .manage;
        ui.key(c, @tagName(m.mode));
        const body = ui.div(c).column().wFull().h(s.follow(c, m.height(s))).clip();
        defer body.end();
        const title = switch (m.mode) {
            .actions => "Actions",
            .manage => "Favorites & Shortcuts",
            .alias => "Application Alias",
            .link => if (m.editing == null) "Create Quicklink" else "Edit Quicklink",
            .closed => unreachable,
        };
        var back = c.shortcut(.{ .key = S.escape });
        var submit_now = !c.input.repeat and (c.input.key == .enter or for (c.input.ops) |op| {
            if (op == .command and op.command == .insert_newline) break true;
        } else false);
        {
            const bar = ui.div(c).row().wFull().h(view.header_h).px(18).gap(12).itemsCenter();
            defer bar.end();
            const button = ui.div(c).size(26, 26).rounded(7).bg(p.tile).center().control();
            if (button.clicked()) back = true;
            ui.icon(c, "chevron.left", .{ .size = 13, .weight = .semibold, .color = p.sub });
            button.end();
            ui.text(c, title, .{ .size = 17, .weight = .semibold, .color = p.text });
            ui.spacer(c);
            if (m.mode == .actions or m.mode == .alias) {
                const name = if (m.mode == .alias and m.editing != null) s.library.items[m.editing.?].name else if (m.item) |it| it.name else s.query.text();
                ui.textf(c, .{ .size = 13, .color = p.sub, .truncate = .ellipsis }, "{s}", .{name});
            }
        }
        ui.div(c).wFull().h(1).bg(p.hair).end();
        if (editing) {
            if (m.form(c, p)) submit_now = true;
        } else {
            const n = m.count(s);
            if (n > 0) {
                if (c.shortcut(.{ .key = S.down })) m.sel = (m.sel + 1) % n;
                if (c.shortcut(.{ .key = S.up })) m.sel = (m.sel + n - 1) % n;
            }
            const heights: [personal.max_items]f32 = @splat(row_h);
            c.wants_wheel = true;
            m.window.update(heights[0..n], m.sel, 1, row_h * visible, c.input.scroll.y, c.input.precise);
            const col = ui.div(c).column().wFull().grow().p(6);
            defer col.end();
            for (m.window.first..@min(m.window.first + visible, n)) |i| {
                const saved = if (managing) s.library.items[i] else null;
                const entry: Entry = if (saved) |it| .{ .action = .edit, .label = it.name, .icon = if (it.pinned) "pin" else if (it.kind == .quicklink) "globe" else "app" } else m.entries[i];
                ui.key(c, c.print("action-{d}", .{i}));
                const row = ui.div(c).row().wFull().h(row_h).itemsCenter().rounded(9).gap(12).px(12).control();
                defer row.end();
                if (i == m.sel) {
                    _ = row.bg(palette_mod.resultSelection(c.theme)).border(p.rim);
                } else if (row.hovered()) _ = row.bg(p.tile);
                if (row.clicked() or (entry.key != 0 and c.shortcut(.{ .key = entry.key, .cmd = true, .shift = entry.shift }))) {
                    m.sel = i;
                    submit_now = true;
                }
                ui.icon(c, entry.icon, .{ .size = 14, .weight = .medium, .color = p.sub, .frame = 20 });
                ui.textf(c, .{ .size = 14, .weight = .medium, .color = p.text, .truncate = .ellipsis }, "{s}", .{entry.label});
                ui.spacer(c);
                if (saved) |it| {
                    if (it.keyword.len > 0) font.kbd(c, c.print("{s}", .{it.keyword}));
                    ui.text(c, if (it.kind == .quicklink) "Edit link" else if (it.kind == .app) "Edit alias" else "Unpin", .{ .size = 12, .color = p.sub });
                } else if (entry.key != 0) {
                    const shift = if (!entry.shift) "" else if (mac) "⇧" else "Shift+";
                    font.kbd(c, c.print("{s}{s}{c}", .{ results.mod, shift, std.ascii.toUpper(entry.key) }));
                } else if (entry.action == .primary) font.kbd(c, "↩");
            }
        }
        ui.div(c).wFull().h(1).bg(p.hair).end();
        var remove = false;
        {
            const foot = ui.div(c).row().wFull().h(view.footer_h).px(16).gap(9).itemsCenter();
            defer foot.end();
            if (m.message.len > 0) {
                ui.text(c, m.message, .{ .size = 12, .color = p.text, .truncate = .ellipsis });
            } else if (editing and m.editing != null) {
                const del = ui.div(c).h(26).px(8).center().rounded(7).bg(p.tile).control();
                if (del.clicked()) remove = true;
                ui.text(c, if (m.confirming) "Confirm Delete" else if (m.mode == .link) "Delete Quicklink" else "Remove from Favorites & Shortcuts", .{ .size = 12, .color = p.text });
                del.end();
            } else if (!editing) ui.text(c, "↑ ↓  Select", .{ .size = 12, .color = p.sub });
            ui.spacer(c);
            const save = ui.div(c).row().h(26).itemsCenter().gap(8).control();
            if (save.clicked()) submit_now = true;
            ui.text(c, if (editing) "Save" else "Choose", .{ .size = 12, .weight = .semibold, .color = p.text });
            font.kbd(c, "↩");
            save.end();
            ui.text(c, "Back", .{ .size = 12, .color = p.sub });
            font.kbd(c, "esc");
        }
        if (!back and !remove and !submit_now) return;
        c.animationFrame();
        if (back) {
            if (m.mode == .actions) m.close(s) else m.show(s);
        } else if (remove) {
            if (m.confirming) m.change(s, m.editing, null) else m.confirming = true;
        } else if (editing) {
            m.submit(s);
        } else if (managing) {
            if (m.sel >= s.library.items.len) return m.close(s);
            const item = s.library.items[m.sel];
            if (item.kind == .quicklink or item.kind == .app) m.edit(s, m.sel, item.kind == .app) else m.change(s, m.sel, null);
        } else if (m.sel < m.n) m.run(s, c, m.entries[m.sel].action);
    }

    fn form(m: *Menu, c: *ui.Context, p: Palette) bool {
        const alias = m.mode == .alias;
        if (c.shortcut(.{ .key = S.tab })) c.focusCycle(false);
        if (c.shortcut(.{ .key = S.tab, .shift = true })) c.focusCycle(true);
        if (c.input.ops.len > 0) {
            m.message = "";
            m.confirming = false;
        }
        const col = ui.div(c).column().wFull().grow().px(24).py(14).gap(10);
        defer col.end();
        const labels = [_][]const u8{ if (alias) "Alias" else "Keyword", "Name", "URL" };
        const prompts = [_][]const u8{ if (alias) "e.g. gc" else "docs", "Documentation", "https://example.org/search?q={query}" };
        var save = false;
        for (0..@as(usize, if (alias) 1 else 3)) |i| {
            const line = ui.div(c).row().wFull().h(34).gap(12).itemsCenter();
            defer line.end();
            const label = ui.div(c).w(80);
            ui.text(c, labels[i], .{ .size = 13, .weight = .medium, .color = p.sub });
            label.end();
            const box = ui.div(c).grow().h(34).px(10).itemsCenter().row().rounded(8).bg(p.tile).border(p.rim);
            defer box.end();
            const field = ui.textField(c, &m.fields[i], .{ .bare = true, .size = 14, .width = .fill, .placeholder = prompts[i], .color = p.text, .placeholder_color = p.sub });
            if (field.submitted and !c.input.repeat) save = true;
        }
        ui.text(c, if (alias) "Type this shortcut to put the app first. Clear it to remove the alias." else "Use {query} for search terms, or enter a fixed URL. Keywords are shared with aliases.", .{ .size = 12, .color = p.sub });
        return save;
    }
};
