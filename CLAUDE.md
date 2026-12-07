# CLAUDE.md

Follow [AGENTS.md](AGENTS.md) as the top-level operating contract for this repository.

## Key Reminders
- Read `AGENTS.md`, `README.md`, `QUICKSTART.md`, `GOTCHAS.md`, `CONTRIBUTING.md`, and `ui/DESIGN.md` before making non-trivial edits.
- Keep `AGENTS.md`, `README.md`, and `CLAUDE.md` synchronized whenever architecture, behavior, build steps, or workflows change.
- Run `git config core.hooksPath .githooks` and verify `git config user.email` is a GitHub noreply address before committing.
- Run `zig build test` and `python3 scripts/check_personal_details.py` before pushing.
