//! The panel's window on the Mac: a popover the shadow's margin bigger than
//! the panel, never resized (a window resized as it searched shook:
//! AppKit's new frame and Metal's next drawable don't land together);
//! only the system's vibrancy under the panel follows its height. A menu
//! bar app: no Dock icon.
const std = @import("std");
const nanoui = @import("nanoui");
const objc = nanoui.objc;
const view = @import("view.zig");
const prefs = @import("prefs.zig");
const Preview = @import("preview.zig").Preview;

/// The system's glass under the panel, which the window's views keep.
var glass: ?objc.Object = null;
/// What moves with the next frame shown: the height the glass and the page
/// go to, whether the page comes (true) or goes, and the page.
var wanted: ?f32 = null;
var page_to: ?bool = null;
var page: ?*Preview = null;

pub fn adjust(o: *nanoui.WindowOptions, hidden: bool, h: f32) void {
    o.width = if (hidden) view.width else view.width + 2 * view.shadow_margin;
    o.height = if (hidden) h else view.max_height + 2 * view.shadow_margin;
    o.title_bar = .popover;
}

pub fn setup(app: *nanoui.App, w: *nanoui.Window, s: *view.Nanolight, h: f32) void {
    // A menu bar app: no Dock icon, no menu bar of its own.
    _ = objc.msg(objc.BOOL, app.nsapp, "setActivationPolicy:", .{@as(objc.NSInteger, 1)});
    // The panel's own shadow, not the system's: a shadowed window in dark
    // mode gets a hard black outline round its pixels.
    s.margin = view.shadow_margin;
    s.window_fades = true;
    if (s.kv) |kv| anchor = Anchor.load(kv, app.gpa);
    panel_height = h;
    w.on_move = .{ .ctx = s, .func = moved };
    objc.msg(void, w.nswindow, "setHasShadow:", .{objc.NO});
    glass = backdrop(w, 18, h);
    watchAppearance(app, w);
    if (w.surface) |surface| {
        surface.after_frame = afterFrame;
        // Pinyin's candidates over the panel, not behind it (#39).
        _ = @import("ime_level.zig").answerWindowLevel(surface.nsview);
    }
}

/// The glass's corners to the theme's, as the panel's follow it.
pub fn corners(radius: f32) void {
    const g = glass orelse return;
    const layer = objc.msg(?objc.Object, g, "layer", .{}) orelse return;
    objc.msg(void, layer, "setCornerRadius:", .{@as(f64, radius)});
}

/// Save the panel's top left relative to its display, not the transparent
/// window around it. The position belongs to this Mac, not account sync.
const Anchor = struct {
    display: u32,
    x: i32,
    y: i32,

    const key = prefs.panel_position;

    fn load(kv: nanoui.kv.Store, gpa: std.mem.Allocator) ?Anchor {
        const data = (kv.get(gpa, key) catch return null) orelse return null;
        defer gpa.free(data);
        var parts = std.mem.splitScalar(u8, data, ' ');
        const a: Anchor = .{
            .display = std.fmt.parseInt(u32, parts.next() orelse return null, 10) catch return null,
            .x = std.fmt.parseInt(i32, parts.next() orelse return null, 10) catch return null,
            .y = std.fmt.parseInt(i32, parts.next() orelse return null, 10) catch return null,
        };
        return if (parts.next() == null) a else null;
    }

    fn save(a: Anchor, kv: nanoui.kv.Store) void {
        var buf: [48]u8 = undefined;
        const data = std.fmt.bufPrint(&buf, "{d} {d} {d}", .{ a.display, a.x, a.y }) catch unreachable;
        kv.set(key, data) catch {};
    }
};

var anchor: ?Anchor = null;
var display: ?nanoui.Screen = null;
var panel_height: f32 = 0;
var placing = false;

/// Until dragged (or if its display is unplugged), center a fifth of the
/// way down. Move up only as far as taller content needs, never changing
/// the saved spot: a shorter list can return to it.
fn origin(screen: nanoui.Screen, saved: ?Anchor, h: f32) objc.CGPoint {
    const f = screen.frame;
    const v = screen.visible;
    var x = f.x + (f.width - view.width) / 2;
    var y = f.y + f.height * 0.2;
    if (saved) |a| if (a.display == screen.id) {
        x = f.x + @as(f64, @floatFromInt(a.x));
        y = f.y + @as(f64, @floatFromInt(a.y));
    };
    return .{
        .x = std.math.clamp(x, v.x, v.x + @max(0, v.width - view.width)) - view.shadow_margin,
        .y = std.math.clamp(y, v.y, v.y + @max(0, v.height - h)) - view.shadow_margin,
    };
}

fn position(w: *nanoui.Window) void {
    const screen = display orelse return;
    const at = origin(screen, anchor, panel_height);
    const frame = w.frame();
    if (@abs(frame.x - at.x) < 1 and @abs(frame.y - at.y) < 1) return;
    placing = true;
    defer placing = false;
    w.setPosition(at.x, at.y);
}

fn moved(ctx: *anyopaque, w: *nanoui.Window) void {
    if (placing or !w.isVisible()) return;
    const s: *view.Nanolight = @ptrCast(@alignCast(ctx));
    const screen = nanoui.screens.byId(w.screenId() orelse return) orelse return;
    const frame = w.frame();
    const at = origin(screen, anchor, panel_height);
    if (@abs(frame.x - at.x) < 1 and @abs(frame.y - at.y) < 1) return;
    display = screen;
    anchor = .{
        .display = screen.id,
        .x = @intFromFloat(@round(frame.x + view.shadow_margin - screen.frame.x)),
        .y = @intFromFloat(@round(frame.y + view.shadow_margin - screen.frame.y)),
    };
    if (s.kv) |kv| anchor.?.save(kv);
}

pub fn recenter(w: *nanoui.Window, kv: nanoui.kv.Store, h: f32) void {
    anchor = null;
    kv.remove(Anchor.key);
    display = nanoui.screens.mainScreen();
    panel_height = h;
    position(w);
}

pub fn place(w: *nanoui.Window) void {
    display = if (anchor) |a| nanoui.screens.byId(a.display) else null;
    if (display == null) display = nanoui.screens.mainScreen();
    position(w);
    // Unseen as it orders in: it still holds the frame it hid with, until
    // the next one is drawn (issue #9). `shown` fades it in.
    objc.msg(void, w.nswindow, "setAlphaValue:", .{@as(f64, 0)});
}

/// The glass and the page to the panel's height, in the frame that shows
/// it: a key's frame only builds the panel, and its pixels come with the
/// display's next refresh. Moved sooner, the glass stood a frame or two
/// without the panel, or the panel's rows hung off the glass.
pub fn resize(w: *nanoui.Window, h: f32, p: *Preview) void {
    panel_height = h;
    if (w.isVisible()) position(w);
    wanted = h;
    page = p;
}

/// The page, loading now and seen with the frame that makes room for it;
/// shown sooner, it stood over the rows.
pub fn showPage(p: *Preview, w: *nanoui.Window, url: []const u8, h: f32) void {
    page = p;
    p.load(w, url, h);
    page_to = true;
    requestFrame(w);
}

/// The page, gone with the frame that replaces it: gone sooner, the last
/// frame under it ("Searching Google…") showed for a refresh.
pub fn hidePage(p: *Preview, w: *nanoui.Window) void {
    page = p;
    page_to = false;
    requestFrame(w);
}

/// Not while hidden: a showing draws everything anyway.
fn requestFrame(w: *nanoui.Window) void {
    if (w.isVisible()) if (w.surface) |surface| surface.requestFrame();
}

const Step = enum { wait, ask, move };

/// What a built frame does about a height still wanted: a frame with a
/// drawable is shown now, so everything moves with it; a visible one
/// without asks for one; a hidden window waits, drawing nothing, to show.
fn stepFor(has_drawable: bool, visible: bool) Step {
    if (has_drawable) return .move;
    return if (visible) .ask else .wait;
}

/// True when native views moved: nanoui then presents this frame in the
/// same transaction as they move.
fn afterFrame(_: ?*anyopaque, s: *nanoui.Surface) bool {
    if (wanted == null and page_to == null) return false;
    switch (stepFor(s.renderer.given_drawable != null, s.visible())) {
        .wait => return false,
        .ask => {
            s.requestFrame();
            return false;
        },
        .move => {},
    }
    // The glass's own layers would otherwise ease to their new size.
    objc.msg(void, objc.class("CATransaction"), "setDisableActions:", .{objc.YES});
    if (wanted) |h| {
        if (glass) |g| objc.msg(void, g, "setFrame:", .{glassFrame(h)});
        if (page) |p| p.fit(h);
    }
    if (page) |p| if (page_to) |on| if (on) p.uncover() else p.hide();
    wanted = null;
    page_to = null;
    return true;
}

/// The window the system's light or dark mode redraws.
var themed_window: ?*nanoui.Window = null;

/// Watches NSApplication.effectiveAppearance via KVO so switching macOS light/dark
/// redraws the Nanosans-themed panel immediately.
fn watchAppearance(app: *nanoui.App, w: *nanoui.Window) void {
    themed_window = w;
    const pool = objc.Pool.push();
    defer pool.pop();
    const cls = objc.defineClass(.{
        .name = "KeysparkAppearanceWatch",
        .methods = &.{.{ .name = "observeValueForKeyPath:ofObject:change:context:", .imp = &appearanceChanged, .types = "v@:@@@^v" }},
    });
    const watcher = objc.msg(objc.Object, cls, "new", .{});
    objc.msg(void, app.nsapp, "addObserver:forKeyPath:options:context:", .{ watcher, objc.nsString("effectiveAppearance"), @as(objc.NSUInteger, 0), @as(?*anyopaque, null) });
}

fn appearanceChanged(_: objc.Object, _: objc.SEL, _: objc.Object, _: objc.Object, _: ?objc.Object, _: ?*anyopaque) callconv(.c) void {
    if (themed_window) |w| requestFrame(w);
}

/// Whether the panel has the keys.
pub fn focused(w: *nanoui.Window) bool {
    return w.isFocused();
}

/// After `show`: the window fades in, the system's glass and the panel
/// together. The panel's entrance couldn't be drawn over that glass (it
/// is the system's, at full strength at once), so the window has it; the
/// fade also hides the frame left from the last showing while the panel
/// draws its new one.
pub fn shown(w: *nanoui.Window) void {
    const pool = objc.Pool.push();
    defer pool.pop();
    const cls = objc.class("NSAnimationContext");
    objc.msg(void, cls, "beginGrouping", .{});
    const anim = objc.msg(objc.Object, cls, "currentContext", .{});
    objc.msg(void, anim, "setDuration:", .{fade_s});
    // The token's curve, as nanoui draws it off the Mac.
    const k = fade.curve.bezier;
    const curve = objc.msg(objc.Object, objc.class("CAMediaTimingFunction"), "functionWithControlPoints::::", .{ k[0], k[1], k[2], k[3] });
    objc.msg(void, anim, "setTimingFunction:", .{curve});
    objc.msg(void, objc.msg(objc.Object, w.nswindow, "animator", .{}), "setAlphaValue:", .{@as(f64, 1)});
    objc.msg(void, cls, "endGrouping", .{});
    // Whole once the fade is over, whatever became of it: a launcher
    // left see-through would be worse than one that didn't fade.
    nanoui.App.after(@intFromFloat(fade_s * 1000 + 80), w, struct {
        fn f(ctx: ?*anyopaque) callconv(.c) void {
            const win: *nanoui.Window = @ptrCast(@alignCast(ctx.?));
            if (win.isVisible()) objc.msg(void, win.nswindow, "setAlphaValue:", .{@as(f64, 1)});
        }
    }.f);
}

/// The panel's showing (motions.panel_show). Kept under Reduce Motion: it
/// is a dissolve, not a movement, and it hides the frame left from the
/// last showing while the new one draws (issue #9).
const fade = @import("motions.zig").panel_show;
const fade_s: f64 = fade.total();

/// Puts the system's vibrancy under the panel (NSVisualEffectView, as
/// launchers use), `height` tall, the shadow's margin in. Not
/// NSGlassEffectView: on macOS 27 it draws an opaque 1-pixel black line
/// just outside its sides, which read as black edges round the panel.
fn backdrop(w: *nanoui.Window, radius: f64, height: f32) ?objc.Object {
    const surface = w.surface orelse return null;
    const pool = objc.Pool.push();
    defer pool.pop();
    const b = objc.msg(objc.CGRect, surface.nsview, "bounds", .{});
    const v = objc.msg(objc.Object, objc.alloc("NSVisualEffectView"), "initWithFrame:", .{b});
    // Popover: light or dark with the system, as the panel's colors are.
    objc.msg(void, v, "setMaterial:", .{@as(objc.NSInteger, 6)});
    objc.msg(void, v, "setBlendingMode:", .{@as(objc.NSInteger, 0)}); // behind the window
    objc.msg(void, v, "setState:", .{@as(objc.NSInteger, 1)}); // always active
    // Rounded as the panel is.
    objc.msg(void, v, "setWantsLayer:", .{objc.YES});
    if (objc.msg(?objc.Object, v, "layer", .{})) |layer| {
        objc.msg(void, layer, "setCornerRadius:", .{radius});
        objc.msg(void, layer, "setMasksToBounds:", .{objc.YES});
    }
    surface.attachBackdrop(v);
    objc.release(v);
    // In a flipped host view, from the top; the window never resizes.
    objc.msg(void, v, "setAutoresizingMask:", .{@as(objc.NSUInteger, 0)});
    objc.msg(void, v, "setFrame:", .{glassFrame(height)});
    return v;
}

/// Where the glass goes: under the panel, the shadow's margin in.
fn glassFrame(h: f32) objc.CGRect {
    const m = view.shadow_margin;
    return .{ .origin = .{ .x = m, .y = m }, .size = .{ .width = view.width, .height = h } };
}

test "the glass moves only with a frame that is being shown" {
    try std.testing.expectEqual(Step.move, stepFor(true, true));
    try std.testing.expectEqual(Step.ask, stepFor(false, true));
    // Hidden, nothing asks for frames: an idle Nanolight stays idle.
    try std.testing.expectEqual(Step.wait, stepFor(false, false));
}
