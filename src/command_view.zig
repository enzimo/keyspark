//! Command lists, details, forms, and confirmations drawn in the launcher.
//! The native controller receives local events from keyboard and field input.
const std = @import("std");
const font = @import("font.zig");
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const model = @import("command_model.zig");
const pview = @import("view.zig");
const results = @import("results.zig");
const Palette = pview.Palette;
const motions = @import("motions.zig");
const motion = ui.motion;

const row_h: f32 = 44;
const section_h: f32 = 26;
const pad: f32 = 6;
const max_fields = 12;
/// Item icons kept from files before the cache starts over.
const max_files = 64;
const Queued = struct { session: u64, generation: u64, form_key: u64, sender: Sender, bytes: []u8 };

fn isTyped(kind: []const u8) bool {
    for ([_][]const u8{ "text", "textarea", "password" }) |k| if (std.mem.eql(u8, kind, k)) return true;
    return false;
}

fn hasArea(v: model.View) bool {
    for (v.fields) |f| if (std.mem.eql(u8, f.type, "textarea")) return true;
    return false;
}

pub const Sender = struct { ctx: *anyopaque, func: *const fn (ctx: *anyopaque, line: []const u8) void };

pub const Ext = struct {
    gpa: std.mem.Allocator,
    open: bool = false,
    /// The command's name and its extension's icon (PNG, this one's copy:
    /// the rows' index it came from may be built again while it runs).
    name_buf: [96]u8 = undefined,
    name_len: usize = 0,
    icon: ?[]u8 = null,
    /// The top view and the arena it lives in (one per render).
    arena: ?std.heap.ArenaAllocator = null,
    view: ?model.View = null,
    query: ui.TextBuffer = .{},
    sent: u64 = 0,
    sel: usize = 0,
    actions_open: bool = false,
    act_sel: usize = 0,
    /// Each start and each ⌘K opening comes in again (motions.zig).
    gen: u32 = 0,
    act_gen: u32 = 0,
    /// When esc or ⌘K closed the actions: they go as a menu does.
    acts_closed_at: f64 = -10,
    took_return: bool = false,
    /// A toast or HUD, said in the footer for a while.
    note_buf: [200]u8 = undefined,
    note_len: usize = 0,
    note_at: f64 = -10,
    note_bad: bool = false,
    /// What the host is told.
    to: ?Sender = null,
    /// Item icons from files, read once. A file that couldn't be read is
    /// tried again on the next render; all go when the command stops.
    files: std.StringHashMapUnmanaged(?[]u8) = .empty,
    /// A confirmation the command asked for (`confirmAlert`), answered
    /// with Return or Escape before anything else.
    asking: bool = false,
    ask_id: [32]u8 = undefined,
    ask_id_len: usize = 0,
    ask_title: [96]u8 = undefined,
    ask_title_len: usize = 0,
    ask_message: [300]u8 = undefined,
    ask_message_len: usize = 0,
    ask_primary: [48]u8 = undefined,
    ask_primary_len: usize = 0,
    /// A form's text fields and switches, by the field's place.
    fields: [max_fields]ui.TextBuffer = @splat(.{}),
    checks: [max_fields]bool = @splat(false),
    form_key: u64 = 0,
    /// The field that has the keys once the command's screen goes (the
    /// panel's search).
    back: ?*ui.TextBuffer = null,
    drawing: bool = false,
    generation: u64 = 0,
    session: u64 = 0,
    queued: std.ArrayList(Queued) = .empty,

    fn emit(e: *Ext, bytes: []const u8) void {
        const sender = e.to orelse return;
        if (!e.drawing) return sender.func(sender.ctx, bytes);
        const allocator = @import("integrations/types.zig").secure_allocator;
        const copy = allocator.dupe(u8, bytes) catch return;
        e.queued.append(allocator, .{ .session = e.session, .generation = e.generation, .form_key = e.form_key, .sender = sender, .bytes = copy }) catch allocator.free(copy);
    }

    fn discardQueued(e: *Ext) void {
        const allocator = @import("integrations/types.zig").secure_allocator;
        for (e.queued.items) |event| allocator.free(event.bytes);
        e.queued.clearRetainingCapacity();
    }

    fn deliverQueued(e: *Ext) void {
        // Callbacks may replace/close the view. Drain before borrowing any
        // view data, and discard events from a view replaced by an earlier one.
        var pending = e.queued;
        e.queued = .empty;
        const allocator = @import("integrations/types.zig").secure_allocator;
        defer pending.deinit(allocator);
        for (pending.items) |event| {
            defer allocator.free(event.bytes);
            if (event.session != e.session) continue;
            if (event.generation == e.generation) {
                event.sender.func(event.sender.ctx, event.bytes);
            } else if (std.mem.startsWith(u8, event.bytes, "{\"type\":\"search\"")) {
                // A worker can publish results between the input frame and
                // this one. Let the header resend the current query.
                e.sent = 0;
            } else if (std.mem.startsWith(u8, event.bytes, "{\"type\":\"field\"") and event.form_key == e.form_key and e.view != null and e.view.?.isForm()) {
                event.sender.func(event.sender.ctx, event.bytes);
            }
        }
    }

    pub fn start(e: *Ext, name: []const u8, icon: ?[]const u8, to: Sender) void {
        e.stop();
        const n = @min(name.len, e.name_buf.len);
        @memcpy(e.name_buf[0..n], name[0..n]);
        e.name_len = n;
        e.icon = if (icon) |b| e.gpa.dupe(u8, b) catch null else null;
        e.to = to;
        e.open = true;
        e.gen +%= 1;
        e.query.clear();
        e.query.focus();
        e.sent = std.hash.Wyhash.hash(0, "");
    }

    pub fn stop(e: *Ext) void {
        e.session +%= 1;
        e.generation +%= 1;
        e.discardQueued();
        e.clearSecretFields();
        std.crypto.secureZero(u8, e.query.buf.allocatedSlice());
        e.query.clear();
        e.open = false;
        e.view = null;
        if (e.arena) |*a| a.deinit();
        e.arena = null;
        e.sel = 0;
        e.actions_open = false;
        e.note_len = 0;
        e.form_key = 0;
        e.asking = false;
        if (e.icon) |b| e.gpa.free(b);
        e.icon = null;
        e.forget(false);
        if (e.back) |b| b.focus();
    }

    pub fn deinit(e: *Ext) void {
        e.stop();
        e.queued.deinit(@import("integrations/types.zig").secure_allocator);
        e.files.deinit(e.gpa);
        e.query.deinit();
        for (&e.fields) |*f| f.deinit();
    }

    pub fn clearSecretFields(e: *Ext) void {
        for (&e.fields) |*field| {
            std.crypto.secureZero(u8, field.buf.allocatedSlice());
            field.clear();
        }
        e.form_key = 0;
    }

    /// Item icons from files let go: those that couldn't be read, or all.
    fn forget(e: *Ext, misses_only: bool) void {
        if (!misses_only) {
            var it = e.files.iterator();
            while (it.next()) |kv| {
                e.gpa.free(kv.key_ptr.*);
                if (kv.value_ptr.*) |b| e.gpa.free(b);
            }
            return e.files.clearRetainingCapacity();
        }
        while (true) {
            var it = e.files.iterator();
            const miss = while (it.next()) |kv| {
                if (kv.value_ptr.* == null) break kv;
            } else return;
            const key = miss.key_ptr.*;
            e.files.removeByPtr(miss.key_ptr);
            e.gpa.free(key);
        }
    }

    /// The host's new top view; `arena` holds it and is now this one's.
    pub fn show(e: *Ext, arena: std.heap.ArenaAllocator, v: model.View) void {
        e.generation +%= 1;
        e.acts_closed_at = -10;
        const was_list = if (e.view) |old| old.isList() else true;
        // Between frames, so nothing drawn still points at them.
        e.forget(e.files.count() < max_files);
        if (e.arena) |*a| a.deinit();
        e.arena = arena;
        e.view = v;
        // A new kind of view (a push, a pop) starts at the top.
        if (!v.isList() or !was_list) e.sel = 0;
        if (v.isList()) {
            if (v.selected) |id| for (0..v.count()) |i| if (std.mem.eql(u8, v.item(i).?.id, id)) {
                e.sel = i;
            };
            e.sel = @min(e.sel, v.count() -| 1);
        }
        if (v.isForm()) e.loadForm(v);
    }

    /// Says `text` in the footer for a while, from the next frame.
    pub fn note(e: *Ext, text: []const u8, bad: bool) void {
        const n = @min(text.len, e.note_buf.len);
        @memcpy(e.note_buf[0..n], text[0..n]);
        e.note_len = n;
        e.note_bad = bad;
        e.note_at = -1;
    }

    /// Asks the person to confirm (a command's `confirmAlert`): Return says
    /// yes, Escape no, as the reply to the host's request `id` (its JSON).
    pub fn confirm(e: *Ext, id: []const u8, title: []const u8, message: []const u8, primary: []const u8) void {
        if (e.asking) e.answer(false);
        if (id.len > e.ask_id.len) return;
        @memcpy(e.ask_id[0..id.len], id);
        e.ask_id_len = id.len;
        e.ask_title_len = keep(&e.ask_title, if (title.len > 0) title else "Are you sure?");
        e.ask_message_len = keep(&e.ask_message, message);
        e.ask_primary_len = keep(&e.ask_primary, if (primary.len > 0) primary else "Confirm");
        e.asking = true;
        e.actions_open = false;
    }

    fn keep(buf: []u8, text: []const u8) usize {
        const n = @min(text.len, buf.len);
        @memcpy(buf[0..n], text[0..n]);
        return n;
    }

    fn answer(e: *Ext, yes: bool) void {
        e.asking = false;
        // The search has the keys again (a form's field keeps its own).
        if (e.view == null or e.view.?.isList()) e.query.focus();
        var buf: [96]u8 = undefined;
        const line = std.fmt.bufPrint(&buf, "{{\"type\":\"reply\",\"id\":{s},\"result\":{s}}}\n", .{ e.ask_id[0..e.ask_id_len], if (yes) "true" else "false" }) catch return;
        e.emit(line);
    }

    fn say(e: *Ext, kind: []const u8, field: ?[]const u8, value: anytype) void {
        var buf: [4096]u8 = undefined;
        const line = model.say(&buf, kind, field, value) catch return;
        e.emit(line);
    }

    fn run(e: *Ext, a: model.Action) void {
        e.actions_open = false;
        e.acts_closed_at = -10;
        e.say("action", "id", a.id);
    }

    pub fn height(e: *const Ext) f32 {
        const chrome: f32 = pview.header_h + pview.footer_h + 2;
        if (e.asking) return @min(chrome + 120 + @as(f32, @floatFromInt(e.ask_message_len / 70)) * 20, pview.max_height);
        const v = e.view orelse return pview.header_h + pview.footer_h + 80;
        // As tall as what is shown, no taller.
        if (e.actions_open) {
            const n: f32 = @floatFromInt(v.actionsAt(e.sel).len);
            return @min(chrome + pad * 2 + section_h + n * 38, pview.max_height);
        }
        if (v.isForm()) {
            var extra: f32 = 0;
            for (v.fields) |field| if (std.mem.eql(u8, field.type, "textarea")) {
                extra += 48;
            };
            return @min(chrome + 32 + @as(f32, @floatFromInt(@max(v.fields.len, 1))) * 44 + extra, pview.max_height);
        }
        if (!v.isList()) {
            if (v.image_file != null) return @min(440, pview.max_height);
            var lines: f32 = 0;
            if (v.output) |out| {
                lines = @floatFromInt(@min(std.mem.count(u8, std.mem.trimEnd(u8, out, "\n"), "\n") + 1, 200));
                return @min(@max(chrome + 36 + lines * 19, 150), pview.max_height);
            }
            const md = v.markdown orelse "";
            lines = @floatFromInt(std.mem.count(u8, md, "\n") + 1);
            // Long paragraphs wrap: about 80 characters a line.
            lines += @floatFromInt(md.len / 80);
            return @min(@max(chrome + 46 + lines * 24 + @as(f32, @floatFromInt(v.metadata.len)) * 22, 150), pview.max_height);
        }
        var h: f32 = chrome + pad * 2;
        if (v.count() == 0) return h + 80;
        for (v.sections) |s| {
            if (s.items.len == 0) continue;
            if (s.title) |t| if (t.len > 0) {
                h += section_h;
            };
            h += @as(f32, @floatFromInt(s.items.len)) * row_h;
        }
        return @min(h, pview.max_height);
    }

    /// The command in the panel (Nanolight.panel calls it while `open`).
    pub fn panel(e: *Ext, c: *ui.Context, n: *pview.Nanolight, p: Palette) void {
        e.deliverQueued();
        if (!e.open) return;
        e.drawing = true;
        defer {
            e.drawing = false;
            if (e.queued.items.len > 0) c.animationFrame();
        }
        const h = n.follow(c, e.height());
        // The command's screen comes in in place of the rows.
        ui.key(c, c.print("rc-screen-{d}", .{e.gen}));
        const in = motions.enter(c, motions.command_in, motions.command_from);
        const body = ui.div(c).column().wFull().h(h).clip().motion(in);
        defer body.end();
        const v = e.view;
        const acts: []const model.Action = if (e.asking) &.{} else if (v) |vv| vv.actionsAt(e.sel) else &.{};
        if (e.asking) e.confirmKeys(c) else e.keys(c, acts);
        e.header(c, p);
        ui.div(c).wFull().h(1).bg(p.hair).end();
        const mid = ui.div(c).column().wFull().grow().clip();
        if (e.asking) {
            e.confirmBox(c, p);
        } else if (e.actions_open) {
            // ⌘K: a menu, in as one (motions.actions_in).
            ui.key(c, c.print("rc-acts-{d}", .{e.act_gen}));
            const box = ui.div(c).column().wFull().grow().motion(motions.enter(c, motions.actions_in, motions.actions_from));
            e.actionList(c, p, acts);
            box.end();
        } else if (v) |vv| {
            const going = motions.closing(c, e.acts_closed_at, motions.actions_out);
            const crossing = going < 1 and acts.len > 0;
            const under = ui.div(c).column().wFull().grow().opacity(if (crossing) going else 1);
            if (vv.isList()) e.list(c, p, vv) else if (vv.isForm()) e.form(c, p, vv) else e.detail(c, p, vv);
            under.end();
            if (crossing) {
                const over = ui.div(c).absolute().column().size(pview.width, h - pview.header_h - pview.footer_h - 2).motion(motion.menuOut(c, going));
                e.actionList(c, p, acts);
                over.end();
            }
        } else {
            const w = ui.div(c).wFull().h(80).center();
            ui.text(c, "Starting…", .{ .size = 13, .color = p.sub.alpha(0.8) });
            w.end();
        }
        mid.end();
        e.footer(c, p, acts);
    }

    fn keys(e: *Ext, c: *ui.Context, acts: []const model.Action) void {
        const S = ui.Shortcut;
        const v = e.view;
        const n = if (e.actions_open) acts.len else if (v) |vv| (if (vv.isList()) vv.count() else 0) else 0;
        const sel = if (e.actions_open) &e.act_sel else &e.sel;
        const before = e.sel;
        if (c.shortcut(.{ .key = S.down }) or c.shortcut(.{ .key = 'n', .ctrl = true })) {
            if (n > 0) sel.* = (sel.* + 1) % n;
        }
        if (c.shortcut(.{ .key = S.up }) or c.shortcut(.{ .key = 'p', .ctrl = true })) {
            if (n > 0) sel.* = (sel.* + n - 1) % n;
        }
        if (!e.actions_open and e.sel != before) if (v) |vv| if (vv.item(e.sel)) |it| e.say("select", "id", it.id);
        if (c.shortcut(.{ .key = 'k', .cmd = true })) {
            if (e.actions_open) e.acts_closed_at = c.time else e.act_gen +%= 1;
            e.actions_open = !e.actions_open and acts.len > 0;
            e.act_sel = 0;
        }
        if (c.shortcut(.{ .key = S.enter, .cmd = true })) {
            // A form submits with its first action, using the command's default action.
            const k: usize = if (v != null and v.?.isForm()) 0 else 1;
            if (acts.len > k) e.run(acts[k]);
        }
        const ret = returned(c);
        if (!ret) e.took_return = false;
        // A form takes Return as a new line only in a text area.
        const form_keeps = v != null and v.?.isForm() and hasArea(v.?) and !e.actions_open;
        if (ret and !e.took_return and !form_keeps) {
            e.took_return = true;
            if (e.actions_open) {
                if (e.act_sel < acts.len) e.run(acts[e.act_sel]);
            } else if (acts.len > 0) e.run(acts[0]);
        }
        if (c.shortcut(.{ .key = S.escape })) {
            if (e.actions_open) {
                e.actions_open = false;
                e.acts_closed_at = c.time;
            } else if (e.query.text().len > 0 and v != null and v.?.isList()) {
                e.query.clear();
            } else e.say("pop", null, null);
        }
    }

    fn returned(c: *ui.Context) bool {
        return c.input.key == .enter or for (c.input.ops) |op| {
            if (op == .command and op.command == .insert_newline) break true;
        } else false;
    }

    fn confirmKeys(e: *Ext, c: *ui.Context) void {
        const ret = returned(c);
        if (!ret) e.took_return = false;
        if (ret and !e.took_return) {
            e.took_return = true;
            return e.answer(true);
        }
        if (c.shortcut(.{ .key = ui.Shortcut.escape })) e.answer(false);
    }

    /// The confirmation: its title, its message, Cancel and its action.
    fn confirmBox(e: *Ext, c: *ui.Context, p: Palette) void {
        const col = ui.div(c).column().wFull().px(26).py(18).gap(10).grow();
        defer col.end();
        ui.text(c, e.ask_title[0..e.ask_title_len], .{ .size = 19, .weight = .semibold, .color = p.text, .wrap = true });
        if (e.ask_message_len > 0) ui.text(c, e.ask_message[0..e.ask_message_len], .{ .size = 14, .color = p.sub, .wrap = true });
        const btns = ui.div(c).row().gap(8);
        defer btns.end();
        for ([_]bool{ false, true }) |yes| {
            ui.key(c, if (yes) "rc-ask-yes" else "rc-ask-no");
            const b = ui.div(c).h(30).px(14).center().rounded(8).bg(if (yes) p.sel else p.tile).border(p.rim).control();
            if (b.clicked()) e.answer(yes);
            ui.text(c, if (yes) e.ask_primary[0..e.ask_primary_len] else "Cancel", .{ .size = 13, .weight = .medium, .color = p.text });
            b.end();
        }
    }

    fn header(e: *Ext, c: *ui.Context, p: Palette) void {
        const bar = ui.div(c).row().wFull().h(pview.header_h).px(18).gap(12).itemsCenter();
        defer bar.end();
        const back = ui.div(c).size(26, 26).center().rounded(7).bg(p.tile).control();
        if (back.clicked()) {
            if (e.asking) e.answer(false) else e.say("pop", null, null);
        }
        ui.icon(c, "chevron.left", .{ .size = 13, .weight = .semibold, .color = p.sub });
        back.end();
        const v = e.view;
        if (e.asking) {
            ui.text(c, e.name_buf[0..e.name_len], .{ .size = 17, .weight = .semibold, .color = p.text, .truncate = .ellipsis });
            ui.spacer(c);
        } else if (v == null or v.?.isList()) {
            const ph = if (v) |vv| (if (vv.placeholder) |s| (if (s.len > 0) s else null) else null) else null;
            _ = ui.textField(c, &e.query, .{
                .bare = true,
                .size = 19,
                .width = .fill,
                .placeholder = ph orelse c.print("Search {s}…", .{e.name_buf[0..e.name_len]}),
                .placeholder_color = p.sub.alpha(0.75),
                .color = p.text,
            });
            const h = std.hash.Wyhash.hash(0, e.query.text());
            if (h != e.sent) {
                e.sent = h;
                e.sel = 0;
                e.say("search", "text", e.query.text());
            }
            if (v) |vv| if (vv.dropdown) |f| e.dropdown(c, p, f, true);
        } else {
            const t = v.?.title orelse "";
            ui.text(c, if (t.len > 0) t else e.name_buf[0..e.name_len], .{ .size = 17, .weight = .semibold, .color = p.text, .truncate = .ellipsis });
            ui.spacer(c);
        }
        // Loading comes and goes with the command's process: a fade each way.
        const loading = if (v) |vv| vv.loading else false;
        if (motion.present(c, "rc-loading", loading, motions.fade(motions.async_state, true))) |f| {
            const l = ui.div(c).motion(f);
            defer l.end();
            ui.text(c, "Loading…", .{ .size = 12, .color = p.sub.alpha(0.7) });
        }
    }

    fn list(e: *Ext, c: *ui.Context, p: Palette, v: model.View) void {
        // "No Results" fades in as it arrives, and goes at once for rows.
        if (motion.present(c, "rc-empty", v.count() == 0, motions.fade(motions.async_state, false))) |f| {
            const box = ui.div(c).column().wFull().h(80).center().gap(4).motion(f);
            defer box.end();
            const empty = v.empty orelse model.Empty{};
            ui.text(c, empty.title orelse (if (v.loading) "Loading…" else "No Results"), .{ .size = 14, .weight = .medium, .color = p.text });
            if (empty.description) |d| ui.text(c, d, .{ .size = 12, .color = p.sub });
            return;
        }
        if (v.count() == 0) return;
        const rows = ui.div(c).column().wFull().px(8).py(pad).grow().scrollY();
        defer rows.end();
        var i: usize = 0;
        for (v.sections, 0..) |s, si| {
            if (s.items.len == 0) continue;
            if (s.title) |t| if (t.len > 0) {
                ui.key(c, c.print("rc-sec-{d}", .{si}));
                const sh = ui.div(c).row().wFull().h(section_h).px(12).itemsEnd().pb(4);
                ui.text(c, t, .{ .size = 11.5, .weight = .semibold, .color = p.sub.alpha(0.85) });
                sh.end();
            };
            for (s.items) |*it| {
                e.row(c, p, it, i);
                i += 1;
            }
        }
    }

    fn row(e: *Ext, c: *ui.Context, p: Palette, it: *const model.Item, i: usize) void {
        ui.key(c, c.print("rc-row-{d}", .{i}));
        const r = ui.div(c).row().wFull().h(row_h).px(12).gap(12).itemsCenter().rounded(10).control();
        defer r.end();
        if (i == e.sel) _ = r.bg(p.sel).border(p.rim);
        if (r.clicked()) {
            if (e.sel == i) {
                if (it.actions.len > 0) e.run(it.actions[0]);
            } else {
                e.sel = i;
                e.say("select", "id", it.id);
            }
        }
        e.iconTile(c, p, it.icon, i);
        ui.text(c, it.title, .{ .size = 14, .weight = .medium, .color = p.text, .truncate = .ellipsis });
        if (it.subtitle) |sub| if (sub.len > 0) ui.text(c, sub, .{ .size = 12.5, .color = p.sub.alpha(0.85), .truncate = .ellipsis });
        ui.spacer(c);
        for (it.accessories) |a| if (a.len > 0) ui.text(c, a, .{ .size = 12, .color = p.sub.alpha(0.7), .tabular = true });
    }

    fn iconTile(e: *Ext, c: *ui.Context, p: Palette, icon: ?model.Icon, i: usize) void {
        const box = ui.div(c).size(24, 24).center().rounded(6);
        defer box.end();
        const ic = icon orelse return;
        // An emoji, or a word or number (a rank) on a tile.
        if (ic.text) |t| {
            const emoji = t.len > 0 and t[0] >= 0xf0;
            if (!emoji) _ = box.bg(p.tile).border(p.rim);
            return ui.text(c, t, .{ .size = if (emoji) 15 else 12, .weight = .semibold, .color = p.text, .tabular = true });
        }
        if (ic.file) |f| if (e.fileBytes(f)) |bytes| {
            _ = ui.image(c, .{ .key = f, .bytes = bytes, .max_width = 24, .max_height = 24, .radius = 5, .scale = 1 });
            return;
        };
        _ = i;
        // A picture from the web (nothing is fetched): the extension's own
        // icon stands in; a built-in command icon, a dot.
        if (ic.url != null) if (e.icon) |png| {
            _ = ui.image(c, .{ .key = e.name_buf[0..e.name_len], .bytes = png, .max_width = 20, .max_height = 20, .radius = 5, .scale = 2 });
            return;
        };
        _ = box.bg(p.tile);
        ui.icon(c, "circle", .{ .size = 9, .color = p.sub.alpha(0.6) });
    }

    fn fileBytes(e: *Ext, path: []const u8) ?[]const u8 {
        if (e.files.get(path)) |b| return b;
        // Past twice that, a dot stands in until the next render lets
        // the others go.
        if (e.files.count() >= max_files * 2) return null;
        const io = std.Io.Threaded.global_single_threaded.io();
        const bytes = std.Io.Dir.cwd().readFileAlloc(io, path, e.gpa, .limited(32 << 20)) catch null;
        const key = e.gpa.dupe(u8, path) catch return bytes;
        e.files.put(e.gpa, key, bytes) catch {};
        return bytes;
    }

    fn detail(e: *Ext, c: *ui.Context, p: Palette, v: model.View) void {
        const col = ui.div(c).column().wFull().px(26).py(18).gap(10).grow().scrollY();
        defer col.end();
        if (v.image_file) |path| if (e.fileBytes(path)) |bytes| {
            _ = ui.image(c, .{ .key = path, .bytes = bytes, .max_width = 420, .max_height = 250, .radius = 8, .scale = 1 });
        } else ui.text(c, "The GIF preview could not be loaded.", .{ .size = 13, .color = p.sub });
        // A script's output: its lines as printed, monospaced, the last 200.
        if (v.output) |out| {
            var lines = std.mem.splitBackwardsScalar(u8, std.mem.trimEnd(u8, out, "\n"), '\n');
            var from: usize = out.len;
            var k: usize = 0;
            while (lines.next()) |l| : (k += 1) {
                if (k == 200) break;
                from = @intFromPtr(l.ptr) - @intFromPtr(out.ptr);
            }
            var rest = std.mem.splitScalar(u8, std.mem.trimEnd(u8, out[@min(from, out.len)..], "\n"), '\n');
            const lines_box = ui.div(c).column().wFull().gap(4);
            defer lines_box.end();
            while (rest.next()) |line| ui.text(c, if (line.len == 0) " " else line, .{ .size = 12.5, .mono = true, .color = p.text });
            return;
        }
        var buf: [8192]u8 = undefined;
        const text = model.plain(&buf, v.markdown orelse "");
        var lines = std.mem.splitScalar(u8, text, '\n');
        var first = true;
        while (lines.next()) |line| {
            if (line.len == 0) continue;
            // `buf` is this call's; the frame draws the text after it returns.
            ui.text(c, c.print("{s}", .{line}), .{ .size = if (first) 19 else 14, .weight = if (first) .semibold else .regular, .color = p.text, .wrap = true });
            first = false;
        }
        if (v.metadata.len > 0) {
            ui.div(c).wFull().h(1).bg(p.hair).end();
            for (v.metadata) |m| {
                const r = ui.div(c).row().wFull().gap(10);
                ui.text(c, m.label, .{ .size = 12, .weight = .medium, .color = p.sub });
                ui.spacer(c);
                ui.text(c, m.text orelse "", .{ .size = 12, .color = p.text });
                r.end();
            }
        }
    }

    fn loadForm(e: *Ext, v: model.View) void {
        var h = std.hash.Wyhash.init(0);
        for (v.fields) |f| h.update(f.id);
        const key = h.final();
        if (key == e.form_key) return;
        e.form_key = key;
        var focused = false;
        for (v.fields[0..@min(v.fields.len, max_fields)], 0..) |f, i| {
            switch (f.value) {
                .string => |s| e.fields[i].set(s),
                .bool => |b| e.checks[i] = b,
                else => e.fields[i].clear(),
            }
            // The first field typed into has the keys.
            if (!focused and isTyped(f.type)) {
                e.fields[i].focus();
                focused = true;
            }
        }
    }

    fn form(e: *Ext, c: *ui.Context, p: Palette, v: model.View) void {
        const col = ui.div(c).column().wFull().px(26).py(16).gap(12).grow().scrollY();
        defer col.end();
        for (v.fields[0..@min(v.fields.len, max_fields)], 0..) |f, i| {
            ui.key(c, c.print("rc-field-{d}", .{i}));
            const t = f.type;
            if (std.mem.eql(u8, t, "separator")) {
                ui.div(c).wFull().h(1).bg(p.hair).end();
                continue;
            }
            if (std.mem.eql(u8, t, "description")) {
                ui.text(c, f.title orelse "", .{ .size = 12.5, .color = p.sub, .wrap = true });
                continue;
            }
            const r = ui.div(c).row().wFull().gap(14).itemsCenter();
            defer r.end();
            const lab = ui.div(c).w(130);
            ui.text(c, f.title orelse f.id, .{ .size = 13, .weight = .medium, .color = p.sub, .truncate = .ellipsis });
            lab.end();
            if (std.mem.eql(u8, t, "checkbox")) {
                if (ui.toggle(c, "", &e.checks[i])) e.fieldValue(f.id, .{ .bool = e.checks[i] });
            } else if (std.mem.eql(u8, t, "dropdown")) {
                e.dropdown(c, p, f, false);
            } else {
                const box = ui.div(c).grow().h(if (std.mem.eql(u8, t, "textarea")) 80 else 32).px(10).itemsCenter().row().rounded(8).bg(p.tile).border(p.rim);
                defer box.end();
                const before = std.hash.Wyhash.hash(0, e.fields[i].text());
                _ = ui.textField(c, &e.fields[i], .{ .bare = true, .password = std.mem.eql(u8, t, "password"), .multiline = std.mem.eql(u8, t, "textarea"), .size = 14, .width = .fill, .placeholder = f.placeholder orelse "", .color = p.text, .placeholder_color = p.sub.alpha(0.6) });
                if (std.hash.Wyhash.hash(0, e.fields[i].text()) != before) e.fieldValue(f.id, .{ .string = e.fields[i].text() });
            }
        }
    }

    fn dropdown(e: *Ext, c: *ui.Context, p: Palette, f: model.Field, is_list: bool) void {
        if (f.options.len == 0) return;
        const opts = ui.div(c).row().gap(4).itemsCenter();
        defer opts.end();
        var at: usize = 0;
        for (f.options, 0..) |o, j| if (f.value == .string and std.mem.eql(u8, f.value.string, o.value)) {
            at = j;
            break;
        };
        for ([_]i8{ -1, 0, 1 }) |step| {
            const b = ui.div(c).h(26).px(8).center().rounded(7).bg(p.tile).control();
            if (step == 0) _ = b.w(140);
            if (b.clicked() and step != 0) {
                const next: usize = @intCast(@mod(@as(i64, @intCast(at)) + step, @as(i64, @intCast(f.options.len))));
                const value = f.options[next].value;
                if (is_list) e.say("dropdown", "value", value) else e.fieldValue(f.id, .{ .string = value });
            }
            ui.text(c, if (step < 0) "‹" else if (step > 0) "›" else f.options[at].title, .{ .size = 12, .color = p.text, .truncate = .ellipsis });
            b.end();
        }
    }

    fn fieldValue(e: *Ext, id: []const u8, value: std.json.Value) void {
        const allocator = @import("integrations/types.zig").secure_allocator;
        const line = std.json.Stringify.valueAlloc(allocator, .{ .type = "field", .id = id, .value = value }, .{}) catch return;
        defer allocator.free(line);
        e.emit(line);
    }

    fn actionList(e: *Ext, c: *ui.Context, p: Palette, acts: []const model.Action) void {
        const col = ui.div(c).column().wFull().px(8).py(pad).grow().scrollY();
        defer col.end();
        const t = ui.div(c).row().wFull().h(section_h).px(12).itemsEnd().pb(4);
        ui.text(c, "Actions", .{ .size = 11.5, .weight = .semibold, .color = p.sub.alpha(0.85) });
        t.end();
        for (acts, 0..) |a, i| {
            ui.key(c, c.print("rc-act-{d}", .{i}));
            const r = ui.div(c).row().wFull().h(38).px(12).gap(10).itemsCenter().rounded(9).control();
            if (i == e.act_sel) _ = r.bg(p.sel).border(p.rim);
            if (r.clicked()) e.run(a);
            ui.text(c, a.title, .{ .size = 13.5, .weight = .medium, .color = p.text });
            ui.spacer(c);
            if (i == 0) font.kbd(c, "↩") else if (i == 1) font.kbd(c, results.mod ++ "↩");
            r.end();
        }
    }

    fn footer(e: *Ext, c: *ui.Context, p: Palette, acts: []const model.Action) void {
        ui.div(c).wFull().h(1).bg(p.hair).end();
        const bar = ui.div(c).row().wFull().h(pview.footer_h).px(16).gap(8).itemsCenter();
        defer bar.end();
        if (e.icon) |png| _ = ui.image(c, .{ .key = e.name_buf[0..e.name_len], .bytes = png, .max_width = 16, .max_height = 16, .radius = 4, .scale = 2 });
        if (e.note_len > 0 and e.note_at == -1) e.note_at = c.time;
        // A toast: in, held without frames, out, then the name back (motions.notice).
        const said: motions.Notice = if (e.note_len > 0) motions.notice(c, e.note_at, motions.note_hold, motions.notice_fade) else .{};
        if (said.on) {
            const tone = if (e.note_bad) c.theme.danger else p.text;
            ui.text(c, e.note_buf[0..e.note_len], .{ .size = 12, .weight = .medium, .color = tone.alpha(tone.a * said.opacity), .truncate = .ellipsis });
        } else ui.text(c, e.name_buf[0..e.name_len], .{ .size = 12, .color = p.sub.alpha(0.8 * said.opacity), .truncate = .ellipsis });
        ui.spacer(c);
        if (e.asking) {
            ui.text(c, e.ask_primary[0..e.ask_primary_len], .{ .size = 12, .weight = .medium, .color = p.text.alpha(0.85) });
            font.kbd(c, "↩");
            ui.div(c).w(1).h(14).bg(p.hair).end();
            ui.text(c, "Cancel", .{ .size = 12, .color = p.sub.alpha(0.8) });
            font.kbd(c, "esc");
            return;
        }
        if (acts.len == 0) return;
        const v = e.view;
        const form_view = v != null and v.?.isForm();
        ui.text(c, acts[0].title, .{ .size = 12, .weight = .medium, .color = p.text.alpha(0.85) });
        font.kbd(c, if (form_view and hasArea(v.?)) results.mod ++ "↩" else "↩");
        if (acts.len > 1) {
            ui.div(c).w(1).h(14).bg(p.hair).end();
            ui.text(c, "Actions", .{ .size = 12, .color = p.sub.alpha(0.8) });
            font.kbd(c, results.mod ++ "K");
        }
    }
};

test "item icons from files: a miss is tried again, and the cache is bounded" {
    const gpa = std.testing.allocator;
    var ext: Ext = .{ .gpa = gpa };
    defer ext.deinit();
    ext.start("Icons", null, .{ .ctx = &ext, .func = struct {
        fn f(_: *anyopaque, _: []const u8) void {}
    }.f });
    try std.testing.expect(ext.fileBytes("/nonexistent/nanolight/icon.png") == null);
    try std.testing.expectEqual(@as(u32, 1), ext.files.count());
    // A new render: the miss goes, to be read again.
    ext.show(.init(gpa), .{ .kind = "detail" });
    try std.testing.expectEqual(@as(u32, 0), ext.files.count());
    // Icons read are kept, until there are too many.
    for (0..max_files) |i| {
        const key = try std.fmt.allocPrint(gpa, "/icons/{d}.png", .{i});
        try ext.files.put(gpa, key, try gpa.dupe(u8, "png"));
    }
    ext.show(.init(gpa), .{ .kind = "detail" });
    try std.testing.expectEqual(@as(u32, 0), ext.files.count());
    try ext.files.put(gpa, try gpa.dupe(u8, "/icons/a.png"), try gpa.dupe(u8, "png"));
    ext.show(.init(gpa), .{ .kind = "detail" });
    try std.testing.expectEqual(@as(u32, 1), ext.files.count());
    // And all go when the command stops.
    ext.stop();
    try std.testing.expectEqual(@as(u32, 0), ext.files.count());
}

test "command preview reads accepted GIF sizes and stale searches are resent" {
    const testing = std.testing;
    var ext: Ext = .{ .gpa = testing.allocator };
    defer ext.deinit();
    const Sink = struct {
        fn send(_: *anyopaque, _: []const u8) void {}
    };
    var context: u8 = 0;
    ext.start("Native", null, .{ .ctx = &context, .func = Sink.send });
    ext.drawing = true;
    ext.say("search", "text", "updated query");
    ext.drawing = false;
    ext.sent = 123;
    ext.show(std.heap.ArenaAllocator.init(testing.allocator), .{ .kind = "list" });
    ext.deliverQueued();
    try testing.expectEqual(@as(u64, 0), ext.sent);
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const bytes = try testing.allocator.alloc(u8, 5 << 20);
    defer testing.allocator.free(bytes);
    @memset(bytes, 0);
    @memcpy(bytes[0..6], "GIF89a");
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "large.gif", .data = bytes });
    var root: [4096]u8 = undefined;
    const len = try tmp.dir.realPath(testing.io, &root);
    const path = try std.fs.path.join(testing.allocator, &.{ root[0..len], "large.gif" });
    defer testing.allocator.free(path);
    try testing.expectEqual(bytes.len, ext.fileBytes(path).?.len);
}
