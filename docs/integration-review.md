# Native integration review

Reviewed 6 November 2026 using the project-review-process implementation guide.

The change replaces the JavaScript extension host with nineteen native commands across GitHub, Notes, Reminders, GIF Search, Music, Bitwarden Vault and Messages. Each provider is a Zig module; macOS frameworks and HTTPS supply the external services. Existing folder navigation, abbreviations, app shortcuts and private sync are preserved. Arbitrary Raycast Store packages are no longer supported.

The pre-native baseline is `0a6b82a9385b343402cf8da379b0152ef418b50a`. Independent source reviews used frozen snapshot `ae0005e72ec63bbf79008981abe687ef96b80b14`. General, failure and data passes completed. The concurrency pass returned a source finding; its subsequent critique and the evidence worker were terminated by the agent service. The lead completed source critique and regression verification. These service failures limit the independent evidence coverage; they do not establish runtime failures in Nanolight. Review observations and decisions were recorded with Critic observer.

Four supported defects were fixed after the frozen review:

| Severity | Trigger and failure | Correction and evidence |
| --- | --- | --- |
| Blocking | A synchronous command callback replaces a view while its frame still holds references into it. | UI events are copied into a secure queue and delivered before the next frame borrows view data. View/session generations reject obsolete actions, and current search text is resent after intervening worker results. Native detail/back/form tests exercise the real controller through the UI tester. |
| Should fix | A valid GIF over 4 MiB downloads but fails the shared preview reader's smaller limit. | Preview reads accept the downloader's 32 MiB limit and show read failures. A 5 MiB fixture verifies the corrected reader. |
| Should fix | Retrying a failed credential save executes the command with configuration fields still present. | Retry returns to configuration and preserves its field types. An injected credential-store failure verifies that a Bitwarden email stays in the account field. |
| Should fix | Keychain deletion fails but the panel announces success. | Keychain deletion now returns status; partial failures remain visible. A failed-store test verifies the error screen and absence of a command job. |

Follow-up checks also added bounded atomic GIF cache writes, current Bitwarden KDF settings/salt handling, and the device identity fields required by Bitwarden's sign-in validator. These changes have targeted regression tests. No personal credentials, app databases, notes, reminders or messages were used for verification.

## Evidence and limits

The native test suite covers command registration, credential forms, explicit send confirmation, secret masking, hidden-panel vault locking, stale worker delivery, independent personal/organization vault fixtures, authentication failures, modern COSE cipher strings, KDF bounds, synthetic Messages SQL queries, macOS-generated attributed-text archives, large form input, GIF cache eviction and preview size. The optional network test uses anonymous GitHub repository search and Wikimedia Commons GIF search/download, with credential access disabled.

Authenticated GitHub and Bitwarden sessions, permission prompts, and actual Notes/Reminders/Music/Messages reads and writes remain unverified on a user's account. Crypto fixtures and protocol inspection support implementation correctness but do not prove every Bitwarden account configuration works. The implementation deliberately reports unsupported encryption and unreadable items.

Notes append uses the application's read/replace interface, so concurrent external editing remains a limitation. Long details use the existing renderer's first 8 KiB. Messages searches bounded recent text history and skips attachments/unsupported attributed encodings. Writes already submitted to an app or service may finish after cancellation; the loading panel states this.

The verdict is suitable for a local test build after the fixes, with moderate consequence risk around authenticated APIs and macOS permissions. Account validation remains necessary. See [setup and supported commands](native-integrations.md).

## Final validation, test build 2

- Debug suite: 108 passed, 2 skipped (110 total). The skips are the PC-only keyboard case and the opt-in network check.
- ReleaseSafe suite with public network checks: 109 passed, 1 PC-only case skipped, 0 failed. GitHub repository search and Commons GIF search/download exercised real system HTTPS with credential access disabled.
- Private sync server: all 7 tests passed.
- Windows and Linux executables cross-compiled; the Windows test binary also compiled during this work. Those binaries were not run on their target systems.
- `zig fmt --check` and `git diff --check` passed.
- Installer `0.1.0-test.20261106.2`: disk-image integrity and SHA-256 verified; app signature verified both before and after mounting; mounted executable reports the expected version and arm64 architecture. Mach-O minimum OS and bundle minimum OS are macOS 14.
- Bundle contains the executable, icon, plist and signature. Dynamic dependencies are macOS system frameworks, system SQLite and system runtime libraries. No JavaScript host or helper executable is bundled. Signing is ad hoc; notarization was not performed.

Installer SHA-256: `ae84f360ee27a5bdd09aee50f9a2380ece018817068daf471b9359b528443c6b`.

## Bitwarden form crash, test build 3

The user reported that opening Bitwarden Search Vault crashed test build 2. Two local crash reports showed invalid stack reads on the main thread during UI rendering. A deterministic test reproduced expired form-action data without account access: start the command through a non-inlined call, overwrite the returned stack, then inspect the Unlock button. Its expected six-character title length became `0xa5a5a5a5a5a5a5a5`.

The form had stored a temporary action array containing a runtime-selected button title. The fix copies those action records into the view's arena before returning. All action strings are static literals, so their references remain valid. The previous tests started and inspected the form without forcing its startup stack to be overwritten, leaving this defect undetected.

The regression failed before the allocation change and passed afterward. Additional tests draw the unlock form and its action menu, and check action storage for all seven native command forms after startup returns. The bounded fix received a lead-only ownership and evidence review; no concurrency or persistence behavior changed. Account authentication remains outside this crash fix's verification scope.

Debug and ReleaseSafe suites each passed 110 tests with two expected skips, the PC-only keyboard case and optional public-network check. Test build `0.1.0-test.20261106.3` passed signature, disk-image integrity, checksum and mounted-version checks. Its installer SHA-256 is `16c2c6aee76a041eae4122248013c5f5b45217f6362dccc4a428d90acee6eb42`.

## Error navigation and launcher recall, test build 4

The user reported an endless GitHub rate-limit screen after pressing Back, and requested a fresh main screen whenever the hidden launcher is recalled. Before the fix, error Back discarded provider data and started another search. Reopening hid settings and previews but retained the command screen, folder context and query. Both behaviors were reproduced by failing tests.

Error Back now exits directly to the launcher and never reloads the failed request. Return also defaults to Back to Launcher; Try Again remains an explicit action. This shared rule covers all seven providers. GitHub query jobs wait for a 400 ms typing pause, and identical search events no longer start duplicate requests. Service rate limits still apply.

Hotkey reopening stops native and script command owners before clearing their UI. It also closes settings, preview and folder navigation, clears the query and old result rows, resets selection, and focuses the main search field. Clearing old rows avoids carrying folder-specific item indexes into the global catalog. Cancelled late results cannot reopen the command.

Tests cover injected failures for every provider, the actual GitHub header Back button, nested-screen reset, cancelled late completion and duplicate-query suppression. The browser shortcut test now re-enters its query after recall because the requested behavior intentionally clears it. A bounded lead-only source and evidence review found no further material defect in these changed paths. No real account requests or personal data were needed to reproduce or verify these fixes.

Debug and ReleaseSafe suites each passed 116 tests with two expected skips. Windows and Linux executables cross-compiled. Build `0.1.0-test.20261106.4` passed installer integrity, checksum and app-signature checks. Installer SHA-256: `20b8102fcbd5aa79861143974c9d5dff18190f0b464b6a47f07e078384edd541`.
