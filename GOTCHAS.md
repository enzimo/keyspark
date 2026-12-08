# GOTCHAS

Repo-specific lessons learned from failures, side effects, and root-cause discoveries.

## 2026-12-07 — Competing Launchers Stealing `⌘Space` at Login
- **Area touched**: macOS Login Items (`src/login.zig`) and Carbon global hotkeys (`src/hotkey_mac.zig`).
- **What was observed**: After restarting macOS with **Open at Login** enabled, pressing `⌘Space` did not open the launcher, making it appear that Open at Login had failed.
- **Root cause**: `loginwindow` did auto-launch the app via `SMAppService`, and the process was running continuously. However, another launcher (Quicksilver) was also in Login Items and launched 180 ms later with the same `⌘Space` shortcut. Carbon `RegisterEventHotKey` routes the shortcut to the last app that registers it.
- **Fix or mitigation**: Remove competing launchers from **System Settings → General → Login Items & Extensions → Open at Login** (or assign them a different shortcut). When diagnosing startup issues on macOS, check `pgrep`, `sfltool dumpbtm`, and `/usr/bin/log show` for `loginwindow` before assuming `SMAppService` failed.
- **Follow-up guardrail**: When renaming or reinstalling the `.app` bundle, unregister the old bundle's login item and register the new bundle so stale login entries do not linger.

## 2026-12-07 — `nanoui 0.14.13` `c.print("{d}", ...)` Panics on `u64` Values with Bit 63 Set
- **Area touched**: Panel list highlight motion key in `src/view.zig` and `nanoui` 0.14.13's `Context.print`.
- **What was observed**: The installed `ReleaseSafe` `Keyspark.app` crashed with `SIGABRT` (`integer does not fit in destination type`) while typing queries, even though `zig build test` passed 100%.
- **Root cause**: `nanoui` 0.14.13's `Context.print` has a runtime fast path (`nanoui_rt_ctx_print_i64`) when `fmt == "{d}"` with a single integer argument that does `@intCast(args[0])` to `i64`. `rt.enabled` is disabled under `builtin.is_test`, so tests never executed that branch. `src/view.zig` passed `s.built` (a `u64` `Wyhash` hash, which has bit 63 set ~50% of the time) to `c.print("{d}", .{s.built})`.
- **Fix or mitigation**: Changed `c.print("{d}", .{s.built})` to `c.print("{d}y", .{s.built})` (matching `"{d}h"` on the next line) so it uses the general `std.fmt.allocPrint` path.
- **Follow-up guardrail**: Never pass a `u64` (or `usize` that may exceed `i64`) to bare `c.print("{d}", .{x})`; include a prefix/suffix or format as hex. Also clean stale `zig-out/package/*.app` bundles so macOS LaunchServices cannot launch an older build after a crash or rename.
