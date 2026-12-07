//! The menu bar's sync rows: which server it syncs with, or how to start.
//! The clicks stay on Live (main.zig); this only names the items. The
//! server's address is typed in Settings, which the second item opens.
const std = @import("std");
const nanoui = @import("nanoui");
const account = @import("account.zig");

pub fn items(a: ?*account.Account, label: []u8, click: nanoui.menu.Click, settings: nanoui.menu.Click) [2]nanoui.menu.MenuItem {
    const acct = a orelse return .{ .{ .label = "Sync Across Macs…", .disabled = true }, .separator };
    return switch (acct.state) {
        .signed_out => if (acct.base().len == 0)
            .{ .{ .label = "Sync Across Macs…", .click = settings }, .separator }
        else
            .{ .{ .label = std.fmt.bufPrint(label, "Connect to {s}", .{acct.base()}) catch "Connect to Sync Server", .click = click }, .{ .label = "Sync Settings…", .click = settings } },
        .starting => .{ .{ .label = "Connecting…", .disabled = true }, .{ .label = "Sync Settings…", .click = settings } },
        .waiting => .{ .{ .label = "Approve in Your Browser… (Click to Cancel)", .click = click }, .{ .label = "Sync Settings…", .click = settings } },
        .signed_in => .{
            .{ .label = std.fmt.bufPrint(label, "Synced with {s}", .{acct.name()}) catch "Synced", .disabled = true },
            .{ .label = "Stop Syncing", .click = click },
        },
    };
}
