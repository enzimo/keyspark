# Upstream integration, 6 November 2026

Compared the customized launcher with [upstream b7ebecd](https://github.com/justrach/nanolight/commit/b7ebecde2f3cc6be4650e8bc446b35a02e695b18). The local changes were checkpointed before integration under the Git backup ref recorded in `.git/nanolight-integration/checkpoint.ref`; the main branch and existing staging selections were preserved.

Adopted:

- nanoui 0.12.0, including upstream input and display fixes.
- macOS input-method candidate window positioning.
- Native glass and embedded web pages move with the frame being presented.
- Wayland minimum-size handling when the panel changes height.
- Unicode-aware matching, preserving local manual and learned abbreviation ordering.
- System shortcut defaults, including Spotlight conflicts on Macs without an explicit defaults entry.
- Search words for installed System Settings panes, plus discovery inside the System Settings app's PlugIns folder.

The existing private sync service, app shortcuts, folder scan limits, explicit folder browsing, symlink exclusions, and abbreviation learning remain in place. Pane keywords enrich dynamically discovered panes; they do not add a second static catalog. Shared usage records still exclude local file paths and extension data.

Optional upstream themes, currency conversion, Claude actions, and the separate file-search implementation were left out of this integration so the work could focus on usable Raycast extensions. Original-repository release and Homebrew publishing changes were also left out.

The JavaScript extension host was subsequently replaced by compiled-in Zig integrations for GitHub, Notes, Reminders, GIF Search, Music, Bitwarden and Messages. See [native integration setup](native-integrations.md).

# Upstream integration and rename to Keyspark, 7 December 2026

Compared against [upstream 6b02a32 (v0.2.19)](https://github.com/justrach/nanolight/commit/6b02a322d1fb1ea06062ddb467c65965d57e0fcd) and renamed the fork to **Keyspark** (`com.enzimo.keyspark`, published at `enzimo/keyspark`).

Adopted:

- Faster panel open and ranking (`4714004`): directory/file mtime, size, and inode tracking to skip unchanged app rescans on panel open, periodic background recheck, icon preservation across rescans, single startup scan, prepared-query + byte-set prefiltering + banded typo matching, and `nanoui 0.14.13` motion tokens (`src/motions.zig`).
- Offline unit conversions and percentages in the calculator (`2d2ef80`: `src/units.zig`, `src/calc.zig`, `src/calc_card.zig`, `src/tests_units.zig`).
- Calculator answer carry-over (`9c645c2`: `src/carry.zig`, `src/tests_carry.zig`), guarded against folder-routing collisions (e.g., `/ 4` and `km/h`).
- System commands (`6bff68e`: `src/system_commands.zig`, `src/system_actions.zig`, `src/system_view.zig`, `src/tests_system.zig`).
- Bundled Nanosans 0.0.3 typeface (`74d45c9`, `4e7fad1`: `src/font.zig`, `src/fonts/`, macOS `effectiveAppearance` observer).

Deferred:

- On-demand macOS `networkQuality` speed test (`4e7fad1`, `902a338`).
- Upstream query-learning ranking (`12bef0f`), superseded locally by scoped abbreviation learning and manual pinning in `src/abbreviations.zig`.
- `justrach/browse` companion integration (`c7b910e`), upstream Homebrew cask, and promo launch film.

