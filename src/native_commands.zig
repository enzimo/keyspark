//! Compiled-in Zig integrations. A worker owns each operation's inputs and
//! output; only the main thread updates the command panel.
const std = @import("std");
const nanoui = @import("nanoui");
const model = @import("command_model.zig");
const Ext = @import("command_view.zig").Ext;
pub const types = @import("integrations/types.zig");
const t = types;
const c = @import("integrations/common.zig");
const prefs = @import("prefs.zig");
const mem = std.heap.smp_allocator;
pub const prefix = "native:";
pub const manage_path = "native:integrations";
pub const Hooks = struct { ctx: *anyopaque, redraw: *const fn (*anyopaque) void, open: *const fn (*anyopaque, []const u8) void, copy: *const fn (*anyopaque, []const u8) void, copy_private: *const fn (*anyopaque, []const u8) void, copy_file: *const fn (*anyopaque, []const u8) bool, rescan: *const fn (*anyopaque) void, hide: *const fn (*anyopaque) void, paste: *const fn (*anyopaque) bool };
pub fn scan(ix: *@import("apps.zig").Index, kv: nanoui.kv.Store) void {
    ix.addEntry("Native Integrations", manage_path, "Keyspark", .command) catch {};
    var arena = std.heap.ArenaAllocator.init(mem);
    defer arena.deinit();
    const a = arena.allocator();
    var key_buf: [64]u8 = undefined;
    for (t.commands) |command| {
        const key = prefs.nativeEnabledBuf(&key_buf, command.provider) catch continue;
        const enabled = kv.get(a, key) catch null;
        if (enabled != null and std.mem.eql(u8, enabled.?, "0")) continue;
        const path = std.fmt.allocPrint(a, "{s}{s}:{s}", .{ prefix, @tagName(command.provider), @tagName(command.operation) }) catch continue;
        ix.addEntry(command.title, path, "Native Integrations", .command) catch {};
    }
}
pub fn parseTarget(path: []const u8) ?struct { provider: t.Provider, operation: t.Operation } {
    if (!std.mem.startsWith(u8, path, prefix)) return null;
    var parts = std.mem.splitScalar(u8, path[prefix.len..], ':');
    const p = parts.next() orelse return null;
    const op = parts.next() orelse return null;
    if (parts.next() != null) return null;
    return .{ .provider = std.meta.stringToEnum(t.Provider, p) orelse return null, .operation = std.meta.stringToEnum(t.Operation, op) orelse return null };
}
const Data = struct {
    arena: std.heap.ArenaAllocator,
    output: t.Output,
    fn deinit(d: *Data) void {
        d.arena.deinit();
    }
};
const Job = struct {
    owner: ?*Runner,
    thread: ?std.Thread = null,
    cancel: std.atomic.Value(bool) = .init(false),
    arena: std.heap.ArenaAllocator = .init(t.secure_allocator),
    input: t.Input,
    output: t.Output = .{},
    failure: ?anyerror = null,
    fn run(j: *Job) void {
        @import("integrations/http.zig").cancellation = &j.cancel;
        defer @import("integrations/http.zig").cancellation = null;
        const debounce_ms: i64 = if (j.input.provider == .github and j.input.operation != .create) 400 else 120;
        std.Io.Threaded.global_single_threaded.io().sleep(.fromMilliseconds(debounce_ms), .awake) catch {};
        j.output = work(j.arena.allocator(), j.input) catch |err| blk: {
            j.failure = err;
            break :blk .{};
        };
        if (j.input.provider == .bitwarden) for (j.input.fields) |field| std.crypto.secureZero(u8, @constCast(field));
        _ = nanoui.App.onMain(j, delivered);
    }
    fn destroy(j: *Job) void {
        j.arena.deinit();
        mem.destroy(j);
    }
};
pub fn work(a: std.mem.Allocator, input: t.Input) !t.Output {
    try input.check();
    return switch (input.provider) {
        .github => @import("integrations/github.zig").run(a, input),
        .gifs => @import("integrations/gifs.zig").run(a, input),
        .notes, .music => @import("integrations/apple.zig").run(a, input),
        .reminders => @import("integrations/reminders.zig").run(a, input),
        .messages => @import("integrations/messages.zig").run(a, input),
        .bitwarden => @import("integrations/bitwarden.zig").run(a, input),
    };
}
fn delivered(ctx: ?*anyopaque) callconv(.c) void {
    const j: *Job = @ptrCast(@alignCast(ctx.?));
    if (j.thread) |thread| thread.join();
    defer j.destroy();
    const r = j.owner orelse return;
    if (r.job != j) return;
    r.job = null;
    if (j.failure) |err| {
        if (err != error.Cancelled) r.errorView(c.problem(err));
        return;
    }
    if (j.input.operation == .download) {
        if (r.preview_file) {
            r.setField(7, j.output.file);
            r.screen = .detail;
            r.showDetail();
        } else {
            if (r.hooks.copy_file(r.hooks.ctx, j.output.file)) r.ext.note("GIF copied", false) else r.ext.note("The GIF could not be copied", true);
            r.render();
        }
        r.redraw();
        return;
    }
    r.drop();
    r.data = .{ .arena = j.arena, .output = j.output };
    j.arena = .init(t.secure_allocator);
    if (j.input.operation == .unlock or j.input.operation == .generate) {
        r.screen = .list;
        r.form = .none;
        r.clearFields();
        r.render();
    } else if (j.output.items.len > 0 and j.input.operation == .detail) {
        r.selected = 0;
        r.screen = .detail;
        r.showDetail();
    } else if (j.input.operation == .search or j.input.operation == .repos or j.input.operation == .issues or j.input.operation == .pull_requests or j.input.operation == .notifications) {
        r.screen = .list;
        r.render();
    } else {
        r.screen = .notice;
        r.operation = if (r.provider == .github) .repos else .search;
        r.notice(j.output.message);
    }
    if (j.output.message.len > 0) r.ext.note(j.output.message, false);
    r.redraw();
}
const Form = enum { none, command, append, setup, manage };
const Screen = enum { list, detail, form, notice };
const FieldSpec = struct { key: []const u8, title: []const u8, password: bool = false, area: bool = false, placeholder: []const u8 = "" };
const github_config = [_]FieldSpec{.{ .key = "token", .title = "Personal Access Token", .password = true }};
const gif_config = [_]FieldSpec{.{ .key = "key", .title = "GIPHY API Key", .password = true, .placeholder = "Optional. Commons works without a key." }};
const vault_config = [_]FieldSpec{ .{ .key = "email", .title = "Account Email" }, .{ .key = "client_id", .title = "Client ID", .password = true }, .{ .key = "client_secret", .title = "Client Secret", .password = true }, .{ .key = "server", .title = "Vault Server", .placeholder = "https://vault.bitwarden.com" } };
fn config(p: t.Provider) []const FieldSpec {
    return switch (p) {
        .github => &github_config,
        .gifs => &gif_config,
        .bitwarden => &vault_config,
        else => &.{},
    };
}
pub const Runner = struct {
    ext: *Ext,
    hooks: Hooks,
    kv: nanoui.kv.Store,
    home: []const u8 = "",
    active: bool = false,
    provider: t.Provider = .github,
    operation: t.Operation = .repos,
    screen: Screen = .list,
    form: Form = .none,
    fields: [8]std.ArrayList(u8) = @splat(.empty),
    query: std.ArrayList(u8) = .empty,
    data: ?Data = null,
    job: ?*Job = null,
    selected: usize = 0,
    form_serial: u64 = 0,
    awaiting: bool = false,
    preview_file: bool = false,
    config_saving: bool = false,
    save_credentials: *const fn (t.Provider, []const u8, []const u8) bool = c.save,
    enabled: [7]bool = @splat(true),
    pub fn deinit(r: *Runner) void {
        r.stop();
        for (&r.fields) |*f| f.deinit(t.secure_allocator);
        r.query.deinit(t.secure_allocator);
    }
    pub fn hidden(r: *Runner) void {
        if (r.active and r.provider == .bitwarden and !r.config_saving) {
            r.stop();
            r.ext.stop();
        }
    }
    fn clearFields(r: *Runner) void {
        for (&r.fields) |*f| {
            std.crypto.secureZero(u8, f.allocatedSlice());
            f.clearRetainingCapacity();
        }
        r.ext.clearSecretFields();
    }
    fn setField(r: *Runner, index: usize, value: []const u8) void {
        const f = &r.fields[index];
        std.crypto.secureZero(u8, f.allocatedSlice());
        f.clearRetainingCapacity();
        f.appendSlice(t.secure_allocator, value) catch {};
    }
    fn drop(r: *Runner) void {
        if (r.data) |*d| d.deinit();
        r.data = null;
    }
    fn cancel(r: *Runner) void {
        if (r.job) |j| {
            j.cancel.store(true, .release);
            j.owner = null;
            if (j.thread) |thread| thread.detach();
            j.thread = null;
        }
        r.job = null;
    }
    pub fn stop(r: *Runner) void {
        r.cancel();
        r.drop();
        r.clearFields();
        std.crypto.secureZero(u8, r.query.allocatedSlice());
        r.query.clearRetainingCapacity();
        r.active = false;
        r.awaiting = false;
    }
    fn redraw(r: *Runner) void {
        r.hooks.redraw(r.hooks.ctx);
    }
    pub fn start(r: *Runner, path: []const u8, title: []const u8, icon: ?[]const u8) void {
        r.stop();
        r.ext.start(title, icon, .{ .ctx = r, .func = said });
        r.active = true;
        r.selected = 0;
        r.screen = .list;
        r.form = .none;
        if (std.mem.eql(u8, path, manage_path)) {
            r.form = .manage;
            r.newForm();
            return;
        }
        const target = parseTarget(path) orelse {
            r.errorView("Unknown native command");
            return;
        };
        r.provider = target.provider;
        r.operation = target.operation;
        if (needsForm(r.operation)) {
            r.form = .command;
            r.newForm();
        } else r.load(r.operation, "");
    }
    fn needsForm(op: t.Operation) bool {
        return op == .create or op == .send or op == .volume or op == .unlock;
    }
    fn newForm(r: *Runner) void {
        r.form_serial += 1;
        r.screen = .form;
        r.showForm();
    }
    fn load(r: *Runner, op: t.Operation, id: []const u8) void {
        r.cancel();
        const j = mem.create(Job) catch {
            r.errorView("The operation could not start");
            return;
        };
        j.* = .{ .owner = r, .input = .{ .provider = r.provider, .operation = op } };
        const a = j.arena.allocator();
        j.input.query = a.dupe(u8, r.query.items) catch "";
        j.input.id = a.dupe(u8, id) catch "";
        j.input.home = a.dupe(u8, r.home) catch "";
        for (r.fields, 0..) |f, i| j.input.fields[i] = a.dupe(u8, f.items) catch "";
        j.input.cancel = &j.cancel;
        j.thread = std.Thread.spawn(.{}, Job.run, .{j}) catch {
            j.destroy();
            r.errorView("The operation could not start");
            return;
        };
        r.job = j;
        if (r.provider == .bitwarden) r.clearFields();
        r.loading();
        r.redraw();
    }
    fn loading(r: *Runner) void {
        var arena = std.heap.ArenaAllocator.init(t.secure_allocator);
        const a = arena.allocator();
        const write = if (r.job) |job| job.input.operation == .create or job.input.operation == .append or job.input.operation == .send or job.input.operation == .complete else false;
        r.ext.show(arena, .{ .kind = "list", .title = r.provider.title(), .loading = true, .empty = .{ .title = "Loading…", .description = if (write) "A submitted change may still complete if you close this panel." else "Press Escape to cancel" }, .sections = a.dupe(model.Section, &.{.{ .items = &.{} }}) catch &.{} });
    }
    fn notice(r: *Runner, text: []const u8) void {
        var arena = std.heap.ArenaAllocator.init(t.secure_allocator);
        const a = arena.allocator();
        r.ext.show(arena, .{ .kind = "detail", .title = r.provider.title(), .markdown = a.dupe(u8, text) catch "", .actions = &.{.{ .id = "back", .title = "Back" }} });
        r.redraw();
    }
    fn errorView(r: *Runner, text: []const u8) void {
        r.screen = .notice;
        var arena = std.heap.ArenaAllocator.init(t.secure_allocator);
        const a = arena.allocator();
        r.ext.show(arena, .{ .kind = "detail", .title = r.provider.title(), .markdown = a.dupe(u8, text) catch "", .actions = &.{ .{ .id = "back", .title = "Back to Launcher" }, .{ .id = "retry", .title = "Try Again" }, .{ .id = "configure", .title = "Configure" } } });
        r.redraw();
    }
    fn entry(r: *Runner) ?t.Item {
        const d = r.data orelse return null;
        return if (r.selected < d.output.items.len) d.output.items[r.selected] else null;
    }
    fn actions(r: *Runner) []const model.Action {
        return switch (r.provider) {
            .github => &.{ .{ .id = "open", .title = "Open in GitHub" }, .{ .id = "detail", .title = "Show Details" }, .{ .id = "create", .title = "Create Issue" }, .{ .id = "configure", .title = "Configure" } },
            .notes => &.{ .{ .id = "detail", .title = "Read Note" }, .{ .id = "append", .title = "Append Text" }, .{ .id = "create", .title = "Create Note" } },
            .reminders => &.{ .{ .id = "detail", .title = "Show Reminder" }, .{ .id = "complete", .title = "Complete Reminder" }, .{ .id = "create", .title = "Create Reminder" } },
            .gifs => &.{ .{ .id = "copy-gif", .title = "Copy GIF" }, .{ .id = "preview", .title = "Preview GIF" }, .{ .id = "open", .title = "Open GIF" }, .{ .id = "configure", .title = "Configure" } },
            .music => &.{ .{ .id = "play", .title = "Play Track" }, .{ .id = "toggle", .title = "Play or Pause" }, .{ .id = "next", .title = "Next Track" }, .{ .id = "previous", .title = "Previous Track" } },
            .bitwarden => &.{ .{ .id = "password", .title = "Copy Password" }, .{ .id = "username", .title = "Copy Username" }, .{ .id = "paste", .title = "Paste Password" }, .{ .id = "open", .title = "Open Website" }, .{ .id = "lock", .title = "Lock Vault" }, .{ .id = "configure", .title = "Configure" } },
            .messages => &.{ .{ .id = "detail", .title = "Read Message" }, .{ .id = "reply-message", .title = "Reply" }, .{ .id = "send", .title = "New Message" }, .{ .id = "open", .title = "Open Messages" } },
        };
    }
    fn emptyActions(r: *Runner) []const model.Action {
        return switch (r.provider) {
            .github, .notes, .reminders => &.{ .{ .id = "create", .title = "Create" }, .{ .id = "configure", .title = "Configure" } },
            .messages => &.{.{ .id = "send", .title = "New Message" }},
            .gifs => &.{ .{ .id = "configure", .title = "Configure" }, .{ .id = "retry", .title = "Refresh" } },
            .music => &.{.{ .id = "toggle", .title = "Play or Pause" }},
            .bitwarden => &.{ .{ .id = "lock", .title = "Unlock Vault" }, .{ .id = "configure", .title = "Configure" } },
        };
    }
    fn render(r: *Runner) void {
        var arena = std.heap.ArenaAllocator.init(t.secure_allocator);
        const a = arena.allocator();
        var items: std.ArrayList(model.Item) = .empty;
        if (r.data) |d| for (d.output.items, 0..) |item, i| {
            if (r.provider == .bitwarden and !c.matches(r.query.items, item.title) and !c.matches(r.query.items, item.subtitle)) continue;
            items.append(a, .{ .id = std.fmt.allocPrint(a, "{d}", .{i}) catch "", .title = a.dupe(u8, item.title) catch "", .subtitle = a.dupe(u8, item.subtitle) catch "", .actions = r.actions() }) catch {};
            if (items.items.len >= 200) break;
        };
        if (items.items.len > 0) r.selected = std.fmt.parseInt(usize, items.items[0].id, 10) catch 0;
        var view: model.View = .{ .kind = "list", .title = r.provider.title(), .placeholder = "Search…", .empty = .{ .title = "No Results" }, .actions = r.emptyActions(), .sections = a.dupe(model.Section, &.{.{ .items = items.items }}) catch &.{} };
        if (items.items.len > 0) view.selected = items.items[0].id;
        if (r.provider == .github) view.dropdown = .{ .value = .{ .string = @tagName(r.operation) }, .options = &.{ .{ .value = "repos", .title = "Repositories" }, .{ .value = "pull_requests", .title = "My Pull Requests" }, .{ .value = "issues", .title = "Issues" }, .{ .value = "notifications", .title = "Notifications" } } };
        r.ext.show(arena, view);
        r.redraw();
    }
    fn showDetail(r: *Runner) void {
        const item = r.entry() orelse {
            r.notice("No item selected");
            return;
        };
        var arena = std.heap.ArenaAllocator.init(t.secure_allocator);
        const a = arena.allocator();
        r.ext.show(arena, .{ .kind = "detail", .title = r.provider.title(), .markdown = std.fmt.allocPrint(a, "# {s}\n\n{s}\n\n{s}", .{ item.title, item.subtitle, item.body }) catch "", .image_file = if (r.provider == .gifs and r.fields[7].items.len > 0) a.dupe(u8, r.fields[7].items) catch null else null, .actions = r.actions() });
        r.redraw();
    }
    fn showForm(r: *Runner) void {
        var arena = std.heap.ArenaAllocator.init(t.secure_allocator);
        const a = arena.allocator();
        var fields: std.ArrayList(model.Field) = .empty;
        if (r.form == .manage) {
            inline for (@typeInfo(t.Provider).@"enum".field_names, 0..) |p, i| {
                const key = prefs.nativeEnabled(p);
                const value = r.kv.get(a, key) catch null;
                r.enabled[i] = value == null or !std.mem.eql(u8, value.?, "0");
                fields.append(a, .{ .id = std.fmt.allocPrint(a, "n{d}:{d}", .{ r.form_serial, i }) catch "", .type = "checkbox", .title = (@as(t.Provider, @fromBackingInt(@intCast(i)))).title(), .value = .{ .bool = r.enabled[i] } }) catch {};
            }
        } else {
            const specs: []const FieldSpec = if (r.form == .setup) config(r.provider) else if (r.form == .append) &.{.{ .key = "text", .title = "Text to Append", .area = true }} else switch (r.provider) {
                .github => &.{ .{ .key = "repository", .title = "Owner/Repository" }, .{ .key = "title", .title = "Title" }, .{ .key = "body", .title = "Body", .area = true } },
                .notes => &.{ .{ .key = "title", .title = "Title" }, .{ .key = "body", .title = "Note", .area = true } },
                .reminders => &.{ .{ .key = "title", .title = "Title" }, .{ .key = "notes", .title = "Notes" }, .{ .key = "due", .title = "Due Date", .placeholder = "Optional: YYYY-MM-DD" } },
                .messages => &.{ .{ .key = "recipient", .title = "Phone, Email or Chat ID" }, .{ .key = "message", .title = "Message", .area = true } },
                .music => &.{.{ .key = "volume", .title = "Volume", .placeholder = "0–100" }},
                .bitwarden => &.{.{ .key = "master", .title = "Master Password", .password = true, .placeholder = "Never saved" }},
                else => &.{},
            };
            if (specs.len == 0) {
                arena.deinit();
                r.notice("This integration uses system permissions and has no account configuration.");
                return;
            }
            for (specs, 0..) |spec, i| fields.append(a, .{ .id = std.fmt.allocPrint(a, "n{d}:{d}", .{ r.form_serial, i }) catch "", .type = if (spec.password) "password" else if (spec.area) "textarea" else "text", .title = spec.title, .placeholder = if (r.form == .setup and spec.password) "Blank keeps the saved value" else spec.placeholder, .value = .{ .string = a.dupe(u8, r.fields[i].items) catch "" } }) catch {};
        }
        const form_actions: []const model.Action = if (r.form == .setup) &.{ .{ .id = "run", .title = "Save" }, .{ .id = "clear-config", .title = "Clear Saved Credentials" } } else if (r.form == .manage) &.{.{ .id = "run", .title = "Save" }} else if (config(r.provider).len > 0) &.{ .{ .id = "run", .title = if (r.provider == .bitwarden) "Unlock" else "Continue" }, .{ .id = "configure", .title = "Configure" } } else &.{.{ .id = "run", .title = "Continue" }};
        // The runtime-selected button title makes form_actions temporary
        // stack data. Keep the actions alive for the lifetime of the view.
        const owned_actions = a.dupe(model.Action, form_actions) catch &.{};
        r.ext.show(arena, .{ .kind = "form", .title = if (r.form == .manage) "Native Integrations" else if (r.form == .setup) "Configure" else r.provider.title(), .fields = fields.items, .actions = owned_actions });
        r.redraw();
    }
    fn submit(r: *Runner) void {
        if (r.form == .manage) {
            inline for (@typeInfo(t.Provider).@"enum".field_names, 0..) |p, i| {
                r.kv.set(prefs.nativeEnabled(p), if (r.enabled[i]) "1" else "0") catch {
                    r.errorView("The integration selection could not be saved");
                    return;
                };
            }
            r.hooks.rescan(r.hooks.ctx);
            r.notice("Integration selection saved");
            return;
        }
        if (r.form == .setup) {
            r.config_saving = true;
            defer r.config_saving = false;
            for (config(r.provider), 0..) |spec, i| if (r.fields[i].items.len > 0 and !r.save_credentials(r.provider, spec.key, r.fields[i].items)) {
                r.errorView("Credentials could not be saved in the system credential store");
                return;
            };
            r.clearFields();
            r.form = .none;
            if (needsForm(r.operation)) {
                r.form = .command;
                r.newForm();
            } else r.load(r.operation, "");
            return;
        }
        const needs_confirmation = r.provider == .messages or r.operation == .create or r.form == .append;
        if (needs_confirmation) {
            r.awaiting = true;
            var confirmation = std.heap.ArenaAllocator.init(t.secure_allocator);
            defer confirmation.deinit();
            const text = std.fmt.allocPrint(confirmation.allocator(), "{s}\n\n{s}", .{ r.fields[0].items, r.fields[1].items }) catch "Apply the change shown in the form?";
            r.ext.confirm("\"native\"", if (r.provider == .messages) "Send Message?" else "Confirm Change", text, if (r.provider == .messages) "Send" else "Confirm");
            r.redraw();
            return;
        }
        r.execute();
    }
    fn execute(r: *Runner) void {
        r.awaiting = false;
        const selected = r.entry();
        const id = if (selected) |item| item.id else "";
        r.load(if (r.form == .append) .append else r.operation, id);
    }
    fn back(r: *Runner) void {
        // An error or completion screen is terminal. Leaving it must not
        // resubmit a request, especially one already denied or rate limited.
        if (r.screen == .notice) {
            r.stop();
            r.ext.stop();
            r.redraw();
            return;
        }
        if (r.job != null) {
            r.cancel();
            if (r.form == .command and needsForm(r.operation)) {
                r.newForm();
            } else {
                r.screen = .list;
                r.form = .none;
                r.render();
            }
            return;
        }
        if (r.screen == .detail or r.form == .setup or r.form == .append) {
            if (r.screen == .detail and r.provider == .notes) r.drop();
            r.clearFields();
            r.form = .none;
            r.screen = .list;
            if (r.data != null) r.render() else {
                r.operation = if (r.provider == .github) .repos else if (r.provider == .bitwarden) .unlock else .search;
                if (needsForm(r.operation)) {
                    r.form = .command;
                    r.newForm();
                } else r.load(r.operation, "");
            }
            return;
        }
        r.stop();
        r.ext.stop();
        r.redraw();
    }
    fn said(ctx: *anyopaque, line: []const u8) void {
        const r: *Runner = @ptrCast(@alignCast(ctx));
        if (!r.active) return;
        var arena = std.heap.ArenaAllocator.init(t.secure_allocator);
        defer arena.deinit();
        const m = model.parse(arena.allocator(), line) catch return;
        const id = if (m.id) |v| (if (v == .string) v.string else "") else "";
        if (std.mem.eql(u8, m.type, "pop")) {
            r.back();
            return;
        }
        if (std.mem.eql(u8, m.type, "reply")) {
            if (!r.awaiting) return;
            if (m.result == .bool and m.result.bool) {
                if (std.mem.eql(u8, id, "clear-config")) {
                    r.awaiting = false;
                    r.config_saving = true;
                    defer r.config_saving = false;
                    var cleared = true;
                    for (config(r.provider)) |spec| if (!r.save_credentials(r.provider, spec.key, "")) {
                        cleared = false;
                    };
                    r.clearFields();
                    if (!cleared) {
                        r.form = .setup;
                        r.errorView("Some saved credentials could not be removed. Open Configure and try Clear Saved Credentials again.");
                        return;
                    }
                    r.screen = .notice;
                    r.notice("Saved credentials cleared");
                } else if (std.mem.eql(u8, id, "complete")) {
                    r.awaiting = false;
                    if (r.entry()) |item| r.load(.complete, item.id);
                } else r.execute();
            } else {
                r.awaiting = false;
                if (std.mem.eql(u8, id, "complete")) r.render() else r.showForm();
            }
            return;
        }
        if (std.mem.eql(u8, m.type, "field")) {
            const colon = std.mem.lastIndexOfScalar(u8, id, ':') orelse return;
            const i = std.fmt.parseInt(usize, id[colon + 1 ..], 10) catch return;
            if (i >= 8) return;
            if (m.value == .string) r.setField(i, m.value.string);
            if (r.form == .manage and m.value == .bool and i < 7) r.enabled[i] = m.value.bool;
            return;
        }
        if (std.mem.eql(u8, m.type, "select")) {
            r.selected = std.fmt.parseInt(usize, id, 10) catch 0;
            return;
        }
        if (std.mem.eql(u8, m.type, "search")) {
            if (r.screen != .list) return;
            if (std.mem.eql(u8, r.query.items, m.text orelse "")) return;
            r.query.clearRetainingCapacity();
            r.query.appendSlice(t.secure_allocator, m.text orelse "") catch {};
            if (r.provider == .bitwarden) r.render() else r.load(r.operation, "");
            return;
        }
        if (std.mem.eql(u8, m.type, "dropdown")) {
            if (r.provider == .github and m.value == .string) {
                const op = std.meta.stringToEnum(t.Operation, m.value.string) orelse return;
                if (op != .repos and op != .issues and op != .pull_requests and op != .notifications) return;
                r.operation = op;
                r.load(op, "");
            }
            return;
        }
        if (!std.mem.eql(u8, m.type, "action")) return;
        if (std.mem.eql(u8, id, "clear-config")) {
            r.awaiting = true;
            r.ext.confirm("\"clear-config\"", "Clear Saved Credentials?", "Remove this integration's credentials from the system credential store?", "Clear");
            r.redraw();
            return;
        }
        if (std.mem.eql(u8, id, "run")) {
            r.submit();
            return;
        }
        if (std.mem.eql(u8, id, "back")) {
            r.back();
            return;
        }
        if (std.mem.eql(u8, id, "configure")) {
            r.cancel();
            r.clearFields();
            r.form = .setup;
            r.newForm();
            return;
        }
        if (std.mem.eql(u8, id, "retry")) {
            if (r.form == .setup) {
                r.newForm();
            } else if (needsForm(r.operation)) {
                r.form = .command;
                r.newForm();
            } else r.load(r.operation, "");
            return;
        }
        if (std.mem.eql(u8, id, "create") or std.mem.eql(u8, id, "send")) {
            r.clearFields();
            r.operation = if (r.provider == .messages) .send else .create;
            r.form = .command;
            r.newForm();
            return;
        }
        if (std.mem.eql(u8, id, "lock")) {
            r.drop();
            r.clearFields();
            r.operation = .unlock;
            r.form = .command;
            r.newForm();
            return;
        }
        if (std.mem.eql(u8, id, "toggle") or std.mem.eql(u8, id, "next") or std.mem.eql(u8, id, "previous")) {
            r.load(if (std.mem.eql(u8, id, "toggle")) .play_pause else if (std.mem.eql(u8, id, "next")) .next else .previous, "");
            return;
        }
        const item = r.entry() orelse return;
        if (std.mem.eql(u8, id, "open")) {
            if (item.url.len > 0) r.hooks.open(r.hooks.ctx, item.url);
            return;
        }
        if (std.mem.eql(u8, id, "detail")) {
            if (r.provider == .notes) r.load(.detail, item.id) else {
                r.screen = .detail;
                r.showDetail();
            }
            return;
        }
        if (std.mem.eql(u8, id, "append")) {
            r.clearFields();
            r.form = .append;
            r.newForm();
            return;
        }
        if (std.mem.eql(u8, id, "reply-message")) {
            r.clearFields();
            r.setField(0, if (item.id.len > 0) item.id else item.username);
            r.operation = .send;
            r.form = .command;
            r.newForm();
            return;
        }
        if (std.mem.eql(u8, id, "complete")) {
            r.awaiting = true;
            r.ext.confirm("\"complete\"", "Complete Reminder?", item.title, "Complete");
            r.redraw();
            return;
        }
        if (std.mem.eql(u8, id, "play")) {
            r.load(.detail, item.id);
            return;
        }
        if (std.mem.eql(u8, id, "copy-gif") or std.mem.eql(u8, id, "preview")) {
            r.preview_file = std.mem.eql(u8, id, "preview");
            r.load(.download, item.url);
            return;
        }
        if (std.mem.eql(u8, id, "username")) {
            r.hooks.copy(r.hooks.ctx, item.username);
            r.ext.note("Username copied", false);
            return;
        }
        if (std.mem.eql(u8, id, "password") or std.mem.eql(u8, id, "paste")) {
            r.hooks.copy_private(r.hooks.ctx, item.password);
            if (std.mem.eql(u8, id, "paste")) {
                if (r.hooks.paste(r.hooks.ctx)) r.hooks.hide(r.hooks.ctx) else r.ext.note("Password copied. Close Keyspark and press Cmd+V.", false);
            } else r.ext.note("Password copied", false);
            return;
        }
    }
};

const TestHooks = struct {
    calls: usize = 0,
    fn noop(ctx: *anyopaque) void {
        const h: *TestHooks = @ptrCast(@alignCast(ctx));
        h.calls += 1;
    }
    fn text(_: *anyopaque, _: []const u8) void {}
    fn yes(_: *anyopaque) bool {
        return true;
    }
    fn file(_: *anyopaque, _: []const u8) bool {
        return true;
    }
    fn hooks(h: *TestHooks) Hooks {
        return .{ .ctx = h, .redraw = noop, .open = text, .copy = text, .copy_private = text, .copy_file = file, .rescan = noop, .hide = noop, .paste = yes };
    }
};
test "native message submission waits for confirmation and cancellation sends nothing" {
    var kv: nanoui.kv.Memory = .{ .gpa = std.testing.allocator };
    defer kv.deinit();
    var ext: Ext = .{ .gpa = std.testing.allocator };
    defer ext.deinit();
    var h: TestHooks = .{};
    var runner: Runner = .{ .ext = &ext, .kv = kv.store(), .hooks = h.hooks() };
    defer runner.deinit();
    runner.start("native:messages:send", "Messages", null);
    runner.setField(0, "test@example.invalid");
    runner.setField(1, "Synthetic test only");
    runner.submit();
    try std.testing.expect(runner.awaiting and ext.asking and runner.job == null);
    Runner.said(&runner, "{\"type\":\"reply\",\"id\":\"native\",\"result\":false}");
    try std.testing.expect(!runner.awaiting and runner.job == null);
}
test "vault secrets stay out of panel views and lock on hide" {
    var kv: nanoui.kv.Memory = .{ .gpa = std.testing.allocator };
    defer kv.deinit();
    var ext: Ext = .{ .gpa = std.testing.allocator };
    defer ext.deinit();
    var h: TestHooks = .{};
    var runner: Runner = .{ .ext = &ext, .kv = kv.store(), .hooks = h.hooks() };
    defer runner.deinit();
    runner.start("native:bitwarden:unlock", "Vault", null);
    try std.testing.expectEqualStrings("password", ext.view.?.fields[0].type);
    try std.testing.expectEqualStrings("configure", ext.view.?.actions[1].id);
    var arena = std.heap.ArenaAllocator.init(t.secure_allocator);
    const a = arena.allocator();
    runner.data = .{ .arena = arena, .output = .{ .items = try a.dupe(t.Item, &.{ .{ .title = "A", .password = "test-hidden-password" }, .{ .title = "B", .password = "another-test-password" } }) } };
    runner.screen = .list;
    runner.form = .none;
    runner.render();
    runner.ext.sel = 1;
    try runner.query.appendSlice(t.secure_allocator, "A");
    runner.render();
    try std.testing.expectEqual(@as(usize, 0), runner.ext.sel);
    const encoded = try std.json.Stringify.valueAlloc(std.testing.allocator, ext.view.?, .{});
    defer std.testing.allocator.free(encoded);
    try std.testing.expect(std.mem.indexOf(u8, encoded, "test-hidden-password") == null);
    runner.setField(0, "test-master-password");
    runner.hidden();
    try std.testing.expect(!runner.active and runner.data == null and !ext.open);
    try std.testing.expectEqual(@as(usize, 0), runner.fields[0].items.len);
    try std.testing.expect(std.mem.indexOf(u8, runner.fields[0].allocatedSlice(), "test-master-password") == null);
}
test "late native completion cannot update an abandoned panel" {
    var ext: Ext = .{ .gpa = std.testing.allocator };
    defer ext.deinit();
    var kv: nanoui.kv.Memory = .{ .gpa = std.testing.allocator };
    defer kv.deinit();
    var h: TestHooks = .{};
    var runner: Runner = .{ .ext = &ext, .kv = kv.store(), .hooks = h.hooks() };
    defer runner.deinit();
    const job = try mem.create(Job);
    job.* = .{ .owner = &runner, .input = .{ .provider = .github } };
    runner.job = job;
    runner.stop();
    try std.testing.expect(job.cancel.load(.acquire));
    delivered(job);
    try std.testing.expect(!ext.open and runner.data == null and h.calls == 0);
}

test "native panel handles detail, back and long form input between frames" {
    const ui = nanoui.ui;
    const view = @import("view.zig");
    var kv: nanoui.kv.Memory = .{ .gpa = std.testing.allocator };
    defer kv.deinit();
    var ix = @import("apps.zig").Index.init(std.testing.allocator);
    defer ix.deinit();
    var state: view.Nanolight = .{ .index = &ix };
    defer state.query.deinit();
    var ext: Ext = .{ .gpa = std.testing.allocator, .back = &state.query };
    defer ext.deinit();
    state.ext = &ext;
    var h: TestHooks = .{};
    var runner: Runner = .{ .ext = &ext, .kv = kv.store(), .hooks = h.hooks(), .active = true, .provider = .reminders };
    defer runner.deinit();
    ext.start("Reminders", null, .{ .ctx = &runner, .func = Runner.said });
    var arena = std.heap.ArenaAllocator.init(t.secure_allocator);
    const a = arena.allocator();
    runner.data = .{ .arena = arena, .output = .{ .items = try a.dupe(t.Item, &.{.{ .id = "synthetic", .title = "Synthetic reminder", .body = "Read these details" }}) } };
    runner.render();
    var tester: ui.Tester = undefined;
    try tester.init(std.testing.allocator, .init(&state, view.Nanolight.view), .{ .width = view.width, .height = view.max_height, .dark = true });
    defer tester.deinit();
    tester.settle(0.2);
    tester.key(.enter);
    tester.settle(0.2);
    try std.testing.expectEqualStrings("detail", ext.view.?.kind);
    try std.testing.expect(tester.hasText("Read these details"));
    _ = tester.shortcut(.{ .key = ui.Shortcut.escape });
    tester.settle(0.2);
    try std.testing.expectEqualStrings("list", ext.view.?.kind);
    runner.start("native:messages:send", "Messages", null);
    tester.settle(0.2);
    ext.fields[1].focus();
    const long_body = try std.testing.allocator.alloc(u8, 6000);
    defer std.testing.allocator.free(long_body);
    @memset(long_body, 97);
    tester.typeText(long_body);
    tester.settle(0.2);
    try std.testing.expectEqualStrings(long_body, runner.fields[1].items);
    _ = tester.shortcut(.{ .key = ui.Shortcut.escape });
    tester.settle(0.2);
    try std.testing.expect(!ext.open and !runner.active);
}
const TestCredentialFailure = struct {
    fn save(_: t.Provider, _: []const u8, _: []const u8) bool {
        return false;
    }
};
test "failed credential saves retry configuration and failed clears stay visible" {
    var kv: nanoui.kv.Memory = .{ .gpa = std.testing.allocator };
    defer kv.deinit();
    var ext: Ext = .{ .gpa = std.testing.allocator };
    defer ext.deinit();
    var h: TestHooks = .{};
    var runner: Runner = .{ .ext = &ext, .kv = kv.store(), .hooks = h.hooks(), .save_credentials = TestCredentialFailure.save };
    defer runner.deinit();
    runner.start("native:bitwarden:unlock", "Vault", null);
    Runner.said(&runner, "{\"type\":\"action\",\"id\":\"configure\"}");
    runner.setField(0, "synthetic@example.invalid");
    runner.setField(1, "test-client");
    runner.submit();
    try std.testing.expectEqualStrings("detail", ext.view.?.kind);
    Runner.said(&runner, "{\"type\":\"action\",\"id\":\"retry\"}");
    try std.testing.expectEqualStrings("Account Email", ext.view.?.fields[0].title.?);
    try std.testing.expectEqualStrings("text", ext.view.?.fields[0].type);
    try std.testing.expectEqualStrings("synthetic@example.invalid", runner.fields[0].items);
    Runner.said(&runner, "{\"type\":\"action\",\"id\":\"clear-config\"}");
    Runner.said(&runner, "{\"type\":\"reply\",\"id\":\"clear-config\",\"result\":true}");
    try std.testing.expect(std.mem.startsWith(u8, ext.view.?.markdown.?, "Some saved credentials could not be removed"));
    try std.testing.expect(runner.job == null);
}

fn overwriteReturnedStack() void {
    var bytes: [65536]u8 = undefined;
    @memset(&bytes, 0xa5);
    std.mem.doNotOptimizeAway(&bytes);
}
test "Bitwarden command actions survive the command startup stack returning" {
    const ui = nanoui.ui;
    const view = @import("view.zig");
    var kv: nanoui.kv.Memory = .{ .gpa = std.testing.allocator };
    defer kv.deinit();
    var index = @import("apps.zig").Index.init(std.testing.allocator);
    defer index.deinit();
    var state: view.Nanolight = .{ .index = &index };
    defer state.query.deinit();
    var ext: Ext = .{ .gpa = std.testing.allocator, .back = &state.query };
    defer ext.deinit();
    state.ext = &ext;
    var hooks_state: TestHooks = .{};
    var runner: Runner = .{ .ext = &ext, .kv = kv.store(), .hooks = hooks_state.hooks() };
    defer runner.deinit();
    @call(.never_inline, Runner.start, .{ &runner, "native:bitwarden:unlock", "Bitwarden", @as(?[]const u8, null) });
    @call(.never_inline, overwriteReturnedStack, .{});
    const actions = ext.view.?.actions;
    try std.testing.expectEqual(@as(usize, 2), actions.len);
    try std.testing.expectEqual(@as(usize, 6), actions[0].title.len);
    try std.testing.expectEqualStrings("Unlock", actions[0].title);
    try std.testing.expectEqualStrings("run", actions[0].id);
    try std.testing.expectEqualStrings("Configure", actions[1].title);
    var tester: ui.Tester = undefined;
    try tester.init(std.testing.allocator, .init(&state, view.Nanolight.view), .{ .width = view.width, .height = view.max_height, .dark = true });
    defer tester.deinit();
    tester.settle(0.2);
    try std.testing.expect(tester.hasText("Master Password"));
    _ = tester.shortcut(.{ .key = 'k', .cmd = true });
    tester.settle(0.2);
    try std.testing.expect(tester.hasText("Unlock"));
    try std.testing.expect(tester.hasText("Configure"));
}

test "native command forms retain their actions after startup returns" {
    var kv: nanoui.kv.Memory = .{ .gpa = std.testing.allocator };
    defer kv.deinit();
    var ext: Ext = .{ .gpa = std.testing.allocator };
    defer ext.deinit();
    var hooks_state: TestHooks = .{};
    var runner: Runner = .{ .ext = &ext, .kv = kv.store(), .hooks = hooks_state.hooks() };
    defer runner.deinit();
    const Case = struct { path: []const u8, button: []const u8, count: usize };
    for ([_]Case{
        .{ .path = "native:bitwarden:unlock", .button = "Unlock", .count = 2 },
        .{ .path = "native:github:create", .button = "Continue", .count = 2 },
        .{ .path = "native:notes:create", .button = "Continue", .count = 1 },
        .{ .path = "native:reminders:create", .button = "Continue", .count = 1 },
        .{ .path = "native:music:volume", .button = "Continue", .count = 1 },
        .{ .path = "native:messages:send", .button = "Continue", .count = 1 },
        .{ .path = manage_path, .button = "Save", .count = 1 },
    }) |case| {
        @call(.never_inline, Runner.start, .{ &runner, case.path, "Native", @as(?[]const u8, null) });
        @call(.never_inline, overwriteReturnedStack, .{});
        const actions = ext.view.?.actions;
        try std.testing.expectEqual(case.count, actions.len);
        try std.testing.expectEqual(case.button.len, actions[0].title.len);
        try std.testing.expectEqualStrings(case.button, actions[0].title);
        try std.testing.expectEqualStrings("run", actions[0].id);
    }
}

test "Back exits an integration error without restarting its command" {
    var kv: nanoui.kv.Memory = .{ .gpa = std.testing.allocator };
    defer kv.deinit();
    var ext: Ext = .{ .gpa = std.testing.allocator };
    defer ext.deinit();
    var h: TestHooks = .{};
    var runner: Runner = .{ .ext = &ext, .kv = kv.store(), .hooks = h.hooks() };
    defer runner.deinit();
    runner.start("native:bitwarden:unlock", "Vault", null);
    runner.errorView("Synthetic service rate limit");
    Runner.said(&runner, "{\"type\":\"pop\"}");
    try std.testing.expect(!runner.active and !ext.open and runner.job == null);
}

test "all provider error screens leave through Back without a new job" {
    var kv: nanoui.kv.Memory = .{ .gpa = std.testing.allocator };
    defer kv.deinit();
    var ext: Ext = .{ .gpa = std.testing.allocator };
    defer ext.deinit();
    var h: TestHooks = .{};
    var runner: Runner = .{ .ext = &ext, .kv = kv.store(), .hooks = h.hooks() };
    defer runner.deinit();
    for ([_]t.Provider{ .github, .notes, .reminders, .gifs, .music, .bitwarden, .messages }) |provider| {
        runner.active = true;
        runner.provider = provider;
        runner.operation = if (provider == .github) .repos else .search;
        ext.start(provider.title(), null, .{ .ctx = &runner, .func = Runner.said });
        const job = try mem.create(Job);
        job.* = .{ .owner = &runner, .input = .{ .provider = provider }, .failure = error.PermissionOrRateLimit };
        runner.job = job;
        delivered(job);
        try std.testing.expectEqualStrings("back", ext.view.?.actions[0].id);
        Runner.said(&runner, "{\"type\":\"pop\"}");
        try std.testing.expect(!runner.active and !ext.open and runner.job == null);
    }
}
test "GitHub rate-limit header Back returns to the launcher" {
    const ui = nanoui.ui;
    const view = @import("view.zig");
    var kv: nanoui.kv.Memory = .{ .gpa = std.testing.allocator };
    defer kv.deinit();
    var index = @import("apps.zig").Index.init(std.testing.allocator);
    defer index.deinit();
    var state: view.Nanolight = .{ .index = &index };
    defer state.query.deinit();
    var ext: Ext = .{ .gpa = std.testing.allocator, .back = &state.query };
    defer ext.deinit();
    state.ext = &ext;
    var h: TestHooks = .{};
    var runner: Runner = .{ .ext = &ext, .kv = kv.store(), .hooks = h.hooks() };
    defer runner.deinit();
    runner.start("native:github:create", "GitHub", null);
    runner.operation = .repos;
    runner.errorView(c.problem(error.PermissionOrRateLimit));
    var tester: ui.Tester = undefined;
    try tester.init(std.testing.allocator, .init(&state, view.Nanolight.view), .{ .width = view.width, .height = view.max_height, .dark = true });
    defer tester.deinit();
    tester.settle(0.2);
    tester.click(34, view.header_h / 2);
    tester.settle(0.2);
    try std.testing.expect(!runner.active and !ext.open and runner.job == null);
    try std.testing.expect(tester.hasText("Search apps, files, settings…"));
}
test "recalling cancels old commands and rejects late completion" {
    const view = @import("view.zig");
    var kv: nanoui.kv.Memory = .{ .gpa = std.testing.allocator };
    defer kv.deinit();
    var index = @import("apps.zig").Index.init(std.testing.allocator);
    defer index.deinit();
    var state: view.Nanolight = .{ .index = &index };
    defer state.query.deinit();
    state.query.set("old search");
    var ext: Ext = .{ .gpa = std.testing.allocator, .back = &state.query };
    defer ext.deinit();
    state.ext = &ext;
    var h: TestHooks = .{};
    var live: @import("main.zig").Live = .{
        .app = undefined,
        .s = &state,
        .o = undefined,
        .kv = kv.store(),
        .keep_open = true,
        .runner = .{ .ext = &ext, .kv = kv.store(), .hooks = h.hooks() },
        .scripts = .{ .gpa = std.testing.allocator, .io = std.Io.Threaded.global_single_threaded.io(), .ext = &ext, .shown = true, .hooks = .{ .ctx = &h, .hide = TestHooks.noop, .redraw = TestHooks.noop, .copy = TestHooks.text, .footer = TestHooks.text } },
    };
    defer live.runner.deinit();
    defer live.scripts.deinit();
    live.runner.start("native:bitwarden:unlock", "Vault", null);
    const job = try mem.create(Job);
    job.* = .{ .owner = &live.runner, .input = .{ .provider = .github } };
    live.runner.job = job;
    @import("command_live.zig").reveal(&live);
    try std.testing.expect(!live.runner.active and live.runner.job == null and !live.scripts.shown and !live.keep_open and !ext.open);
    try std.testing.expectEqualStrings("", state.query.text());
    try std.testing.expect(job.owner == null and job.cancel.load(.acquire));
    delivered(job);
    try std.testing.expect(!ext.open and live.runner.data == null);
}
test "unchanged integration search input does not start a request" {
    var kv: nanoui.kv.Memory = .{ .gpa = std.testing.allocator };
    defer kv.deinit();
    var ext: Ext = .{ .gpa = std.testing.allocator };
    defer ext.deinit();
    var h: TestHooks = .{};
    var runner: Runner = .{ .ext = &ext, .kv = kv.store(), .hooks = h.hooks(), .active = true, .provider = .github, .screen = .list };
    defer runner.deinit();
    try runner.query.appendSlice(t.secure_allocator, "same query");
    Runner.said(&runner, "{\"type\":\"search\",\"text\":\"same query\"}");
    try std.testing.expect(runner.job == null);
}
