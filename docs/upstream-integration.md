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
