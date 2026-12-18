# UI Design System

This file captures the visual design system for the launcher panel, Settings, onboarding, and native command views.

## Agent Workflow for UI Work

Before creating or changing UI elements, agents must:

- Read this file and use it as the source of truth for visual design choices.
- Tell the user that `ui/DESIGN.md` is the project's design reference before starting UI implementation.
- Update this file in the same change when durable design direction changes.
- Call out conflicts before introducing a one-off visual style.

## Visual Theme and Atmosphere
- **Personality**: Fast, quiet, native macOS utility — stays out of the way until summoned by a single keystroke.
- **Surface**: Translucent system vibrancy glass (`NSVisualEffectView` on macOS, rounded dark/light translucent panel on Windows/Linux), no Dock icon (`LSUIElement`), minimal visual noise.
- **Density**: Compact single-column search bar + list rows (`40 px` rows, `24 px` section headers) with a single-line keyboard-hint footer showing result count, `Actions ⌘K`, primary action, and `Clear`/`Close esc`.

## Color Palette and Roles
- Palette is defined centrally in `src/palette.zig` and follows the macOS system appearance (light/dark) automatically.
- Selection highlight (`resultSelection`), accent-tinted matched letters (`matchColor`), secondary text, dividers, and badge fills use semantic tokens from `Palette` rather than hardcoded one-off colors.

## Typography
- **Primary UI typeface**: Bundled `Nanosans` 0.0.4 (four upright weights: Regular, Medium, SemiBold, Bold; OFL 1.1) registered process-locally via `src/font.zig`.
- **Key symbols**: macOS modifier and arrow symbols (`⌘ ⌥ ⌃ ⇧ ↩ ⌫ ↑ ↓ →`) stay in the system font so shortcuts render crisply beside labels.
- **Monospace**: System monospace font for code, hex outputs, and raw command output.

## Layout and Spacing
- Fixed-width floating panel (`680 px`) centered horizontally near the upper third of the active display by default; on macOS, dragging the header or footer remembers the anchor per display (`keyspark.panel_position`) and double-clicking resets it.
- Instant panel height transitions fitted to visible results up to `rows_height`; long lists scroll cleanly by whole row heights (`src/row_window.zig`).
- Reserved right-side action column (`minW(72)`) keeps row titles steady while moving selection.

## Motion
- Motion tokens live in `src/motions.zig` (using `nanoui`'s motion catalog).
- Subtle motion on panel open (`menu_in`), ephemeral chips/toasts (`fade_quick`), switches (`hover_fade`), and command view transitions (`tab_slide`).
- Typing, row filtering, selection movement, and panel hiding remain instant (zero animation lag).
- System **Reduce Motion** preference disables non-essential motion immediately.

## Do's and Don'ts
- Do keep typing and selection strictly zero-latency.
- Do use `Palette`, `src/font.zig`, and `src/motions.zig` tokens consistently across all views.
- Do not introduce blocking work on the UI thread during keystrokes.
