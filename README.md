<p align="center"><img src="src/icon-256.png" alt="Nanolight's icon" width="96" height="96"></p>

<h1 align="center">Nanolight</h1>
<p align="center"><b>A launcher for the Mac, Windows and Linux, drawn by <a href="https://github.com/justrach/nanoui">nanoui</a>.</b><br>
Apps, folders, math and native integrations: one keystroke away. Built with Zig.</p>

<p align="center"><img src="docs/images/nanolight.jpg" alt="Nanolight's panel has found Safari from &quot;saf&quot;" width="760"></p>

## What it does

- **Finds apps as you type**: whole names, starts of words, initials (`ss` is System Settings), letters in order, and typos (`chorme` is Chrome). What you open often climbs.
- **Searches folders and files**: Settings → **Folders to Search** → **Add Folders…** opens a folder picker with multiple selection. On a Mac, the usual Applications folders are included by default. Each selected folder, its immediate children and their children are searchable; Return opens the selected item. Symbolic links, hidden entries and package contents are skipped. Same-named files in different folders remain separate results, with their containing paths shown. **Remove** stops indexing that root; standard app discovery continues independently.
- **Browses folders from the keyboard**: select Applications from `app`, press Tab to complete its name, then type `/hel` and press Tab to complete a matching child such as `Applications/Helium`. Slash enters the selected folder; typing filters only that folder's immediate contents. Pasted paths such as `applications/hel` work too. ⌘↑ goes to the parent folder, and Esc clears the current filter before going back. `/` starts at the filesystem root and `~/` at your home folder. Explicit browsing can continue beyond catalog depth, one directory at a time, while skipping links, hidden entries and package internals.
- **Learns abbreviations**: Tab completion, opening a result and entering a selected folder remember that query's target. The next search for the same abbreviation gives those choices priority; usage frequency wins, with recency breaking ties. Each folder learns separately from global search. To pin a choice, select the result and click **Abbreviation…** or press ⌘⇧A, type the abbreviation and choose **Save Abbreviation**. Settings → **Abbreviations** also provides **Add Abbreviation…**, removal and **Forget Learned Abbreviations**. Manual assignments are global and always take priority, including abbreviations that do not match the target's name. All of this stays local to the computer.
- **Opens System Settings panes** (Mac): search for a pane such as Keyboard, Network or Bluetooth and press Return. Nanolight reads installed Settings extensions and their localized names, including third-party preference panes, and opens their System Settings links.
- **Completes inline**: the rest of the top app's name, or of Google's top suggestion, is drawn faintly after the caret. Tab or → takes it; Return never does.
- **Does math**: `2^10 * 3` answers 3,072 (and `0xC00`). Return copies it.
- **Google suggestions**: up to four, under the apps, the words you add in bold. On unless you turn them off in Settings. What you type is sent as you type it, but nothing that reads as an address (a dot, a slash, an @) is sent; the start of one, before its first dot or @, can be.
- **Results in the panel** (Mac): Return on a search shows Google's page in the panel itself. Esc goes back to the list, ⌘↩ opens it in your browser, ⌘[ goes back a page. Prefer the browser? Turn on **Open Searches in Browser** in Settings: Return opens your browser, and ⌘↩ shows the page in the panel.
- **Ask Grok, search X**, a row away.
- **Native integrations** (Mac): GitHub repositories, issues, pull requests and notifications; Apple Notes search, read, create and append; Reminders search, create and complete; GIF search, preview and copy; Music library search and playback; Bitwarden vault search, concealed password copy and password generation; Messages history search and sending with confirmation. Choose **Native Integrations** to enable or disable providers. Built into the Zig executable using system frameworks and HTTPS: no Node.js, npm, Swift helper, or Raycast installation. See [setup and limits](docs/native-integrations.md).
- **Raycast script commands** ([raycast/script-commands](https://github.com/raycast/script-commands), MIT): any script with `@raycast.*` comments, dropped in the Script Commands folder, is a row. Nanolight runs it itself, no Node needed: its arguments as a form, its output as it prints (`fullOutput`), its last line (`compact`), or nothing (`silent`).
- **App shortcuts** (Mac): give any app a key of its own, such as ⌃⌘W for Safari. Pressed from anywhere, it opens the app, or brings it to the front if it's already open. In Settings, choose **Add App Shortcut…**, pick the app in the panel, then press the keys. **Remove** takes one away.
- **Settings in the panel**: ⌘, (Ctrl+, on a PC), the gear in the footer, or type "settings".
- **⌘1–⌘9** run a row at once; ↑ ↓ and ⌃N ⌃P move.
- On the Mac it lives in the menu bar: no Dock icon, and nothing drawn while it's idle. **Show in Menu Bar** in Settings hides the icon; Settings stays a ⌘, away in the panel.

Folder scans run in the background when the panel opens, at most once per ten seconds. The list supports up to 32 roots and examines at most 20,000 entries per scan across them. Settings reports when a root is unreadable or the scan hits that limit. Removing a root discards any unfinished scan for the old list. Folder paths and file usage counts stay on this computer and are excluded from sync.

Browsing loads one directory in the background, with the same 20,000-entry limit, and reports unreadable folders. Late replies cannot change the folder you have moved to. Manual abbreviations support up to 64 assignments; an assignment to a deeper file adds that individual target to search without scanning its parent tree.

## Sync across computers (optional)

Off until you turn it on, and through a server of your own: nothing is sent anywhere else. Run the small sync server in [`server/`](server/README.md) (one Python file, no dependencies) somewhere your computers can reach, type its address under **Sync Across Macs** in Settings and choose **Connect**. Your browser opens the server's approval page, where the server's password lets that computer in. From then on every computer connected to the same server shares:

- the key that opens Nanolight,
- whether Google suggestions are on,
- how often you open each app (apps only, not script or extension commands), so an empty panel suggests the same apps everywhere.

Computers merge rather than overwrite: the key and the suggestions setting follow whichever computer changed them last, and each app keeps its higher count. A change is merged with what the server holds before it is written, and the server refuses a write made from an out-of-date copy, so two computers changing things at once don't undo each other. Nothing else is sent: no queries, no history, no files. The computer's key is kept in your Keychain (the Credential Manager on Windows, a private file on Linux), and **Sign Out** revokes it; `python3 server/nanolight_sync.py devices` and `revoke` do it from the server.

Versions before this one synced through Codegraff. That key is deleted from the Keychain the first time this version runs. To revoke it on Codegraff's side, sign in to codegraff.com.

## Install

From the [latest release](https://github.com/justrach/nanolight/releases/latest):

- **Mac**: `nanolight-macos-arm64.dmg`. Open it and drag Nanolight to Applications. macOS 14 or later, Apple silicon.
- **Windows**: `nanolight-windows-x86_64.zip`. Unzip it anywhere you can write and run `nanolight.exe`. Windows 10 or later.
- **Linux**: `nanolight-linux-x86_64.tar.gz` (or `aarch64`). Unpack it and run `nanolight`. It needs GTK 3 (or 4) and an X11 session for its key; on Wayland, bind `nanolight --toggle` to a key in your desktop's keyboard settings.

On first run a short welcome picks the key that opens it and says who else holds it. On the Mac that's ⌘Space, ⌥Space, ⌃Space or ⌥⌘Space (any other, such as ⌥X, can be recorded later in Settings; Spotlight gives up ⌘Space in System Settings → Keyboard → Keyboard Shortcuts → Spotlight); on a PC, Alt Space, Ctrl Alt Space, Ctrl Space or Ctrl Shift Space. Releases update themselves from this repository's releases, restarting into the new version while the panel is away.

## Build

You need Zig 0.17.0 and Xcode or the Command Line Tools.

```sh
zig build test      # search, math, suggestions and the panel, through nanoui's Tester
zig build run       # build and open it
zig build app       # zig-out/Nanolight.app, for /Applications
VERSION=0.1.0 sh macos/package.sh   # the Mac release: signed app, disk image, update zip, manifest.json
VERSION=0.1.0 sh pc/package.sh      # Windows' zip and Linux's tarballs, added to manifest.json
zig build -Dtarget=x86_64-windows-gnu   # any target from any machine
python3 server/test_nanolight_sync.py   # the sync server
```

`macos/package.sh` signs with `$CODESIGN_IDENTITY` and notarizes when notary credentials are set (see the script); otherwise it signs ad hoc. Pushing a `v*` tag runs `.github/workflows/release.yml`, which builds, signs and attaches the release.

## How it's made

| File | What |
| --- | --- |
| `src/main.zig` | The app: the window, the hot key, the menu bar icon, updates |
| `src/view.zig` | The panel: query, rows, footer, keys |
| `src/results.zig` | What a query lists, in order |
| `src/search.zig` | Fuzzy matching and ranking, allocation-free |
| `src/calc.zig` | The calculator |
| `src/suggest.zig` | Google's completions: the privacy guard, decoding, the cache (after [browse](https://github.com/justrach/browse)) |
| `src/preview.zig` | The results page in the panel (WKWebView, the Mac) |
| `src/panel_mac.zig`, `src/panel_pc.zig` | The panel's window on the Mac, and on Windows and Linux |
| `src/hotkey*.zig`, `src/apps_*.zig`, `src/single*.zig`, `src/login.zig`, `src/keychain*.zig` | Each platform's key, apps, single copy, login item and secret |
| `src/app_keys.zig` | Keys that open apps (App Shortcuts) |
| `src/folders.zig`, `src/folder_scan.zig` | Local folder preferences, depth and link limits, background scanning |
| `src/system_settings.zig` | Installed macOS Settings panes and their links |
| `src/navigation.zig`, `src/abbreviations.zig` | Folder navigation, scoped learning and manual abbreviations |
| `src/settings.zig`, `src/settings_*.zig`, `src/account*.zig` | Settings in the panel; the synced record, its merge, and signing in to the sync server |
| `server/` | The private sync server ([server/README.md](server/README.md)) |
| `src/update_pc.zig`, `src/win_msg.zig`, `src/pc_stubs.zig`, `src/palette.zig`, `src/calc_card.zig`, `src/clickthrough.zig` | Updates off the Mac, Windows' messages, PC stand-ins, colours, the calculator's card, clicks through the window's margin |
| `src/native_commands.zig`, `src/integrations/` | Native integration registry, workers, provider APIs and vault cryptography |
| `src/command_model.zig`, `src/command_view.zig`, `src/command_live.zig` | Command panel views, forms, confirmations and application hooks |
| `src/script_commands.zig`, `src/script_run.zig` | Raycast script commands, run in Zig |
| `src/onboard.zig`, `src/shortcut.zig`, `src/recorder.zig` | The welcome, which key is free, recording one's own |
| `src/film.zig`, `src/stage.zig`, `tools/film.sh` | The walkthrough, rendered offscreen |
| `src/promo.zig`, `src/promo_scene.zig`, `src/promo_camera.zig`, `tools/promo.sh`, `tools/promo/` | The promo: nanoui's shots, Blender's laptops, the Windows and Linux recordings ([docs/promo.md](docs/promo.md)) |

The icon is drawn by `tools/icon.py`. `src/backdrop.jpg` (the film's cover art) was made with OpenAI's image model.

## License

MIT
