# Native integrations

These commands are compiled into Nanolight in Zig. Building needs Zig 0.17 and the macOS SDK; running needs macOS 14 or later. There is no Node, npm, Swift helper, Bitwarden CLI, or Raycast runtime. Arbitrary Raycast Store packages are no longer installed or executed. Optional user script commands remain separate and use whatever interpreter their author specifies.

Search the launcher for a provider name and press Return. Within its panel, type to filter, use arrows to select and Cmd+K for actions. Search **Native Integrations** to enable or disable providers on this Mac.

Back or Escape from an error returns to the main launcher without sending another request. Retry is an explicit action. Reopening the hidden panel with its hotkey starts at the main launcher with an empty query; previous commands and their pending work are cancelled. Settings, folder browsing and web previews are also dismissed. GitHub searches wait for a 400 ms typing pause and unchanged queries do not trigger duplicate requests. GitHub's service limits still apply.

| Provider | Commands and actions | Setup |
| --- | --- | --- |
| GitHub | Search repositories; issues; your open pull requests; notifications; details; create issue after confirmation; open in browser | Public repository and issue search work anonymously. Cmd+K → Configure accepts a personal access token for private resources, notifications and writes. Grant only the repository/issue/notification permissions you use. |
| Apple Notes | Search note titles, read plaintext, create a note, append text | Allow Nanolight under Privacy & Security → Automation → Notes. Locked notes remain subject to Notes permissions. Searches examine up to 20,000 names and return 100 matches. |
| Reminders | Search incomplete reminders, inspect details, create with optional YYYY-MM-DD due date, mark complete | Accept the Reminders access prompt. Enable Privacy & Security → Reminders if previously denied. New reminders use your default calendar. |
| GIF Search | Search, preview the first frame, copy GIF file contents, open original | Wikimedia Commons is the default public source. Configure an optional GIPHY API key to use GIPHY search/trending instead. Downloads are limited to 32 MiB, with at most eight cached GIF files retained. Search queries go to the selected provider. |
| Music | Search Apple Music library titles, play selected track, play/pause, next, previous, set volume | Allow Automation → Music. Searches your local Music library, up to 30,000 titles and 100 matches; it does not search the subscription streaming catalog. |
| Bitwarden Vault | Unlock and search login items, copy username/password, paste password, open website, lock, generate password | Configure account email, personal API client ID and client secret from Bitwarden account security settings. A persistent local device UUID identifies this Nanolight installation. Set a custom HTTPS vault server or leave blank for the US service; `https://vault.bitwarden.eu` selects EU. Enter the master password separately at each unlock. |
| Messages | Search recent text history, read a message, reply to its chat, compose a new iMessage | Reading requires Privacy & Security → Full Disk Access → Nanolight and an app restart. Sending requires Automation → Messages and an enabled iMessage account. Every send has an explicit confirmation. |

GitHub tokens, GIPHY keys and Bitwarden account/API credentials are stored in the system Keychain on this Mac. Configure uses masked secret fields; a blank field keeps its existing value. **Clear Saved Credentials** removes that provider's saved credentials. Provider choices and credentials are excluded from private sync. There is no browser OAuth flow.

Bitwarden signs in using its personal API credentials and downloads the encrypted vault directly. The master password never leaves the process or goes to Keychain. Zig performs PBKDF2 or Argon2id derivation and authenticated decryption locally; Security.framework handles organization RSA key unwrapping. Personal and organization login items, item keys, and supported modern COSE cipher strings are handled. Unreadable items are counted visibly; an entirely unreadable vault produces an error. Legacy unauthenticated encryption, passwordless/SSO-only unlock and account-management operations are unsupported. Argon2 memory is capped at 256 MiB and the vault response at 32 MiB.

Decrypted vault contents are held in memory for the current command session and erased when leaving the command, hiding the panel, losing focus or locking. Passwords are never included in panel view data. Copy Password uses macOS concealed-clipboard markers; clipboard contents remain until replaced. Paste uses the normal clipboard and requires Accessibility permission; if unavailable, copy then Cmd+V in the target app.

Messages opens `~/Library/Messages/chat.db` read-only with bound search parameters. Searches inspect at most 5,000 recent candidate rows and show up to 100 results. Common attributed-text archives are parsed with bounded byte reads, without object deserialization. Attachments and unsupported archive formats are omitted. New messages use iMessage; replies target the original chat.

Workers run away from the UI thread. Escape cancels outstanding searches and stale completions cannot replace a newer command. A write already submitted to another app or service may still complete after closing the panel; check there before retrying. HTTP uses ephemeral system sessions with TLS verification, timeouts and response limits. Redirects are refused to keep credentials at the configured endpoint.

## Verification

`zig build test` checks the registry, forms, confirmations, vault locking, stale completions, independent vault fixtures, authentication failures, KDF limits, Messages database access and Foundation attributed-text archives. Run `NANOLIGHT_NATIVE_NETWORK=1 zig build test` to include public GitHub and GIF search/download checks; this opt-in test does not read stored account credentials.

Authenticated requests and reading/writing personal Notes, Reminders, Music and Messages are not exercised automatically. Validate those after granting permissions on your Mac. The test installer is ad hoc signed; macOS may require Open from its context menu on first launch.

The cryptography follows the [Bitwarden SDK's symmetric formats](https://sdk-api-docs.bitwarden.com/src/bitwarden_crypto/cose/symmetric.rs.html), its [key encodings](https://sdk-api-docs.bitwarden.com/src/bitwarden_crypto/keys/symmetric_crypto_key.rs.html), and the [XAES-256-GCM specification](https://c2sp.org/XAES-256-GCM@v1.0.1). These tests do not establish compatibility with every Bitwarden account configuration.

Bitwarden setup uses a [personal API key](https://bitwarden.com/help/personal-api-key/), not an organization API key. KDF response handling accepts the [current server settings and salt fields](https://github.com/bitwarden/server/blob/main/src/Identity/Models/Response/Accounts/PasswordPreloginResponseModel.cs) as well as the legacy fields.

Detail text is currently limited to the panel renderer's first 8 KiB. Notes append reads and replaces the note body; avoid editing the same note elsewhere during that action.
