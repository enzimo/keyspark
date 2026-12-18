<p align="center"><img src="src/icon-256.png" alt="Keyspark's icon" width="96" height="96"></p>

<h1 align="center">Keyspark</h1>
<p align="center"><b>A fast keyboard launcher for macOS, Windows, and Linux, built with Zig and <a href="https://github.com/justrach/nanoui">nanoui</a>.</b><br>
Apps, folders, abbreviations, math & unit conversions, system commands, and compiled-in native integrations — one keystroke away.</p>

<p align="center">Forked from <a href="https://github.com/justrach/nanolight">justrach/nanolight</a> and maintained by <a href="https://github.com/enzimo">Enzimo</a>.</p>

<p align="center"><img src="docs/images/keyspark.jpg" alt="Keyspark's panel has found Safari from &quot;saf&quot;" width="760"></p>

## What it does

- **Finds apps as you type**: whole names, starts of words, initials (`ss` is System Settings), letters in order, and typos (`chorme` is Chrome). Directory stamps (`mtime`/size/inode) skip unchanged app rescans when opening the panel, with periodic background rechecks.
- **Searches folders and files**: Settings → **Folders to Search** → **Add Folders…** opens a folder picker with multiple selection. On a Mac, the usual Applications folders are included by default. Each selected folder, its immediate children, and their children are searchable; Return opens the selected item. Symbolic links, hidden entries, and package contents are skipped.
- **Browses folders from the keyboard**: select Applications from `app`, press Tab to complete its name, then type `/hel` and press Tab to complete a matching child. Slash enters the selected folder; typing filters only that folder's immediate contents. `⌘↑` goes to the parent folder, and Esc clears the current filter before going back. `/` starts at the filesystem root and `~/` at your home folder.
- **Learns abbreviations**: Tab completion, opening a result, and entering a selected folder remember that query's target per scope. Pin a choice with **Abbreviation…** or `⌘⇧A` (or in Settings → **Abbreviations**). Manual assignments are global and always take priority. All abbreviation data stays local.
- **Opens System Settings panes** (Mac): search for a pane such as Keyboard, Network, or Bluetooth and press Return. Keyspark reads installed Settings extensions and third-party preference panes directly.
- **Calculator, unit conversions, percentages, and answer carry-over**:
  - Math: `2^10 * 3` answers `3,072` (and `0xC00`). Percentages: `20% of 50`, `50 + 10%`, `200 * 15%`.
  - Offline unit conversions: `5 km to miles`, `72 f in c`, `5 ft 3 in to cm`, `1.5 gb to mb` (length, mass, US volume, area, speed, temperature, data, time, pressure, energy).
  - Answer carry-over: Return copies the answer and keeps it in memory so the next query can chain with `* 2`, `+ 5`, `ans`, or `to ft`. Tab or `→` at the end inserts the answer into the search field.
- **System commands**: built-in rows under apps for Sleep, Sleep Displays, Show Screen Saver, Mute, Volume Up, and Volume Down on macOS (plus Lock, Restart, Shut Down, Log Out, and Empty Trash/Recycle Bin with confirmation on Windows and Linux).
- **Bundled Nanosans typeface & motion polish**: drawn in Nanosans 0.0.4 (OFL 1.1) with crisp system keycap symbols (`⌘ ⌥ ⌃ ⇧ ↩ ⌫ ⇥`), accent-tinted matched-letter and selection contrast in light and dark mode, macOS light/dark appearance observation, and subtle `nanoui 0.14.15` motion tokens that respect Reduce Motion while keeping typing and panel sizing instant.
- **Dynamic panel height & whole-row scrolling**: the launcher fits its height cleanly to suggestions, calculator answers, and short lists, caps long lists at a comfortable height, and scrolls by whole rows.
- **Actions (`⌘K` / `Ctrl+K`), Favorites, Aliases, and Quicklinks**: press `⌘K` (`Ctrl+K` on PC) or click **Actions** in the footer for secondary actions on the selected result — copy paths or URLs, reveal files in Finder / file manager, open a new Chrome window or quit a running app on Mac, pin up to six favorites above Suggestions, assign exact-match app aliases (e.g., `gc`), or create custom quicklinks (`gh nanoui`, `yt jazz`, or `https://example.org/search?q={query}`). Saved locally under `keyspark.favorites.v1` and never synced; recognized quicklink and alias queries are never sent to Google Suggestions.
- **Move the launcher** (Mac): drag the search bar or footer to reposition the panel; Keyspark remembers the position per display on this Mac (`keyspark.panel_position`), and double-clicking either bar resets it.
- **Google suggestions & in-panel results** (Mac): optional Google completions, with Return showing results in the panel (`WKWebView`) or opening your browser (**Open Searches in Browser** in Settings).
- **Ask Grok, search X**, a row away.
- **Native integrations** (Mac): GitHub repositories, issues, pull requests, and notifications; Apple Notes search, read, create, and append; Reminders search, create, and complete; GIF search, preview, and copy; Music library search and playback; Bitwarden vault search, concealed password copy, and password generation; Messages history search and sending with confirmation. Compiled into the Zig executable with no Node.js, npm, Swift helper, or Raycast installation. See [setup and limits](docs/native-integrations.md).
- **Raycast script commands** ([raycast/script-commands](https://github.com/raycast/script-commands), MIT): drop any `@raycast.*` script in the Script Commands folder (`~/Library/Application Support/Keyspark/script-commands`) and Keyspark runs it directly.
- **App shortcuts** (Mac): assign any app its own global shortcut (e.g., `⌃⌘W`) in Settings → **Add App Shortcut…**.
- **Settings in the panel**: `⌘,` (`Ctrl+,` on PC), the gear icon, or type `settings`.
- **Upgrading from Nanolight**: on startup, Keyspark automatically migrates existing `dev.nanoui.nanolight` defaults and legacy `nanolight.*` keys (shortcuts, app keys, learned and manual abbreviations, folders, launch counts, and toggles) to `keyspark.*` keys in `com.enzimo.keyspark`.

## Sync across computers (optional)

Off until you turn it on, and routed only through a sync server you run yourself (`server/keyspark_sync.py`, one Python file with zero dependencies). Syncs only the launcher shortcut, Google suggestions preference, and app launch counts; local folder paths, local file usage counts, abbreviations, and native integration credentials never leave your computer. See [`server/README.md`](server/README.md).

## Build

Requires Zig 0.17.0 and Xcode or Command Line Tools (macOS 14+).

```sh
zig build test      # unit, ranking, calculator/units/carry, system commands, folder/nav, native, and panel tests
zig build run       # build and open directly
zig build app       # zig-out/Keyspark.app, for /Applications
VERSION=0.3.1 sh macos/package.sh   # Mac release: signed app, disk image, update zip, manifest.json
VERSION=0.3.1 sh pc/package.sh      # Windows zip and Linux tarballs
python3 server/test_keyspark_sync.py    # optional sync server tests
```

See [QUICKSTART.md](QUICKSTART.md), [AGENTS.md](AGENTS.md), and [CONTRIBUTING.md](CONTRIBUTING.md) for setup, Git hooks, and personal-details hygiene checks.

## Architecture

| File | Responsibility |
| --- | --- |
| `src/main.zig` | App lifecycle, window, hotkeys, menu bar icon, legacy preference migration, updates |
| `src/view.zig`, `src/results.zig`, `src/row_window.zig` | Launcher panel UI, dynamic height fitting, whole-row scrolling, deterministic row ordering, keyboard navigation |
| `src/action_menu.zig`, `src/personal.zig`, `src/quicklinks.zig`, `src/app_actions.zig` | `⌘K` Actions menu, local favorites, app aliases, quicklink validation/expansion, native app actions |
| `src/search.zig`, `src/text.zig` | Allocation-free Unicode-aware fuzzy matching, byte-set prefiltering, banded typo matching |
| `src/calc.zig`, `src/units.zig`, `src/carry.zig`, `src/calc_card.zig` | Calculator, percentages, offline unit conversions, answer carry-over |
| `src/system_commands.zig`, `src/system_actions.zig`, `src/system_view.zig` | Built-in OS system commands and confirmation flow |
| `src/font.zig`, `src/fonts/`, `src/motions.zig`, `src/palette.zig` | Bundled Nanosans 0.0.4 font, keycap typography, motion tokens, light/dark palette & contrast |
| `src/apps.zig`, `src/apps_*.zig`, `src/folders.zig`, `src/folder_scan.zig` | App discovery with mtime/inode caching, local folder scanning |
| `src/navigation.zig`, `src/abbreviations.zig` | Keyboard folder browsing, scoped abbreviation learning, manual pinning |
| `src/system_settings.zig`, `src/settings_panes.zig` | Installed macOS Settings panes and keywords |
| `src/native_commands.zig`, `src/integrations/` | Compiled-in Zig integrations and Bitwarden vault cryptography |
| `src/command_model.zig`, `src/command_view.zig`, `src/command_live.zig` | Command lists, details, forms, confirmations, and runners |
| `src/script_commands.zig`, `src/script_run.zig` | Raycast script commands run in Zig |
| `src/prefs.zig`, `src/settings.zig`, `src/settings_*.zig`, `src/account*.zig`, `server/` | Centralized `keyspark.*` preference keys, legacy migration, in-panel Settings, and optional self-hosted sync |
| `src/hotkey*.zig`, `src/app_keys.zig`, `src/login.zig`, `src/single*.zig`, `src/keychain*.zig` | Platform hotkeys, app shortcuts, login item, single-instance, Keychain |

## License

MIT (see [LICENSE](LICENSE); bundled Nanosans font is licensed under the SIL Open Font License 1.1 in [`src/fonts/OFL.txt`](src/fonts/OFL.txt)).

## Credits

Keyspark is a fork of [Nanolight](https://github.com/justrach/nanolight), originally created by **Rach Pradhan** ([@justrach](https://github.com/justrach)). It is also built on [nanoui](https://github.com/justrach/nanoui) and uses the [Nanosans](https://github.com/justrach/nanofont) typeface by the same author. Full credit for the original launcher, UI framework, and typeface goes to Rach Pradhan and the upstream contributors.
