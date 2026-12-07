# GOTCHAS

Repo-specific lessons learned from failures, side effects, and root-cause discoveries.

## 2026-12-07 — Competing Launchers Stealing `⌘Space` at Login
- **Area touched**: macOS Login Items (`src/login.zig`) and Carbon global hotkeys (`src/hotkey_mac.zig`).
- **What was observed**: After restarting macOS with **Open at Login** enabled, pressing `⌘Space` did not open the launcher, making it appear that Open at Login had failed.
- **Root cause**: `loginwindow` did auto-launch the app via `SMAppService`, and the process was running continuously. However, another launcher (Quicksilver) was also in Login Items and launched 180 ms later with the same `⌘Space` shortcut. Carbon `RegisterEventHotKey` routes the shortcut to the last app that registers it.
- **Fix or mitigation**: Remove competing launchers from **System Settings → General → Login Items & Extensions → Open at Login** (or assign them a different shortcut). When diagnosing startup issues on macOS, check `pgrep`, `sfltool dumpbtm`, and `/usr/bin/log show` for `loginwindow` before assuming `SMAppService` failed.
- **Follow-up guardrail**: When renaming or reinstalling the `.app` bundle, unregister the old bundle's login item and register the new bundle so stale login entries do not linger.
