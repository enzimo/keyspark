# Deferred Work and Decisions

## Open Decisions
- **Upstream speed test (`networkQuality`)**: Upstream v0.2.18–v0.2.19 added an on-demand macOS speed test. Deferred until needed.
- **14-day frequency decay for app ranking**: Upstream `12bef0f` added time decay for launch counts alongside query learning. Query learning is already covered more richly by `src/abbreviations.zig`; decay can be evaluated separately later.

## Deferred Work
- **Custom app icon for Keyspark**: Currently reuses the existing icon pipeline (`tools/icon.py` / `macos/AppIcon.icns`). Revisit if a distinct Keyspark mark is desired.
- **Signed release manifests for self-updater**: `src/main.zig` points the updater at `enzimo/keyspark` releases. Configure Apple Developer ID signing and notarization secrets when ready to publish signed release manifests.
