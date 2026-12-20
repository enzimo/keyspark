# Contributing

This file holds the rules that apply to everything committed here. See
`README.md` for the development workflow.

## Personal details

Assume everything tracked here will be read by other people. A private
repository can become public, release archives and container images copy
tracked files, and Git history keeps old versions of every file. Removing a
personal detail later means deleting and recreating the repository (see
`docs/personal-details-cleanup.md`). Keep these out of code, tests,
documentation, examples, plans, handoff notes, commit messages, commit
metadata, pull requests and issues:

- Real names, nicknames, handles, email addresses, phone numbers and chat or
  account IDs of maintainers, users or their assistants. This includes the
  names people give their own assistant or bot, team, instance or company.
- Real domain names, server addresses, machine names, runner names, host
  accounts, hardware details and host folder paths from anyone's own setup.
- Real IDs from a running deployment (user, tenant, schedule, task, run or
  message IDs) and copied chat messages, emails, reports or logs from a
  person's real work.

What to do instead:

- Use made-up placeholders: `exampleuser` (valid as both a GitHub and an X
  login), `example-owner`, `alice`, `bob`, `jordan`, the assistant name `Nova`,
  the company `Acme`; domains under `example.com`, `example.net` or `.test`;
  phone numbers in the `+1555` range; chat IDs such as `123456789` or
  `100200300`; paths such as `/home/exampleuser/project`.
- Turn a real incident into a summary or a made-up equivalent before adding it
  to a test, note or fixture. Keep the behavior being tested, not the person's
  content.
- Describe machines generically (for example "one Windows host runs two Linux
  runners") and keep their exact names, accounts and paths in notes outside
  this repository.
- Commit with an anonymized email: your GitHub noreply address
  (`<id>+<login>@users.noreply.github.com`, shown at
  https://github.com/settings/emails). Any contributor may commit; the checks
  look only at the email, not the name. Use your login rather than your real
  name as `git config user.name`.
- Turn on GitHub's "Keep my email addresses private" and "Block command line
  pushes that expose my email" settings. GitHub records the signed-in account
  as the author of merges made on github.com or with `gh pr merge`, and no
  local hook sees that commit; with the setting on, it uses the noreply
  address. GitHub uses your profile name for those merges, so leave the
  profile name empty or set it to your login if you keep your real name out.
- Organization and repository names used in real addresses (download links,
  image names, the license holder) are public by design and may stay. So may an
  upstream author's published credit; list it in `.personal-details-allowlist`
  with a `text:` line.
- To use another made-up account name in example paths, add an `account:`
  line to `.personal-details-allowlist`.
- When you need a list of real values to search for, keep it in a file outside
  the repository. Files named `LOCAL-ONLY*` are ignored by Git as a backstop.

### Automated checks

`scripts/check_personal_details.py` catches what a machine can recognize
without a list of real values. It needs only Python 3.9+ and Git, so it works
in projects in any language. It reports:

- email addresses outside the reserved example domains (`example.com`,
  `example.net`, `example.org`, and the `.example`, `.test`, `.invalid`,
  `.localhost`, `.internal` and `.local` top-level domains), except service
  mailboxes such as `noreply@...` and image names such as `icon@2x.png`
- phone numbers outside the fictional 555 ranges
- home folder paths (`/home/<name>`, `/Users/<name>`, `C:\Users\<name>`) whose
  account is not a placeholder such as `exampleuser`, `alice`, `me` or
  `YOUR_USER`, or a container or CI account such as `node` or `runner`
- commit author and committer emails that are not anonymized. GitHub noreply
  addresses (`<id>+<login>@users.noreply.github.com`, the older
  `<login>@users.noreply.github.com`, and GitHub apps such as Dependabot) and
  service mailboxes such as `noreply@github.com` pass, and may also appear in
  files and commit messages, for example in `Co-authored-by:` lines. Names are
  not checked

It skips generated lock files such as `package-lock.json` and `Cargo.lock`,
which repeat third-party package metadata. It cannot recognize names, handles,
machine names or copied chats without listing them, so those still depend on
review.

`.personal-details-allowlist` holds the project's decisions: `text:` lines for
real values that may appear (such as an upstream author's credit), and
`account:` lines for made-up account names the project uses in example paths.
It does not list who may commit, so new contributors need no entry.

| Where it runs | What it checks |
|---|---|
| `python3 scripts/check_personal_details.py` | Tracked files, and every commit reachable from `HEAD`: emails, messages and every line each commit added, including lines a later commit deleted |
| `.githooks/pre-commit` (`--staged`) | Staged files and the email the commit will use |
| `.githooks/commit-msg` (`--message`) | The commit message |
| `.githooks/pre-push` (`--pushed`) | Every commit the push would upload, the same way as the full check |
| `.github/workflows/personal-details.yml` | The checker's own tests, then tracked files and only the commits the push or pull request adds (`--github-event`): a pull request's commits after its base, a push's commits after the branch's previous tip, or a new branch's commits that are not on the default branch. A manual run checks every commit. If the starting commit is missing, for example after a force push, it checks every commit and prints a warning. `--redact` prints where each finding is but not its value |
| `tests/test_check_personal_details.py` | The checker's behavior, and this repository's tracked files. Runs with `python3 -m unittest discover -s tests -p "test_check_personal_details.py"`, and pytest collects it too |

The hooks stop a detail before it reaches GitHub; the workflow is the backstop
for clones without the hooks. When the check fails, fix the detail rather
than adding it to the allowlist. A commit that is not pushed yet can be fixed
with `git commit --amend` or `git rebase`; once pushed, follow
`docs/personal-details-cleanup.md`.

Projects may also port the checks into their own test suite, so the usual
test command runs them. Keep the same patterns, and assemble sample values at
run time (for example `f"pat{AT}mailbox.co"`) so the test file passes its own
scan.

### Setting up a new project from this template

1. Copy the files without the template's history, then start a new history:

   ```sh
   mkdir ../new-project
   git -C ../agentic_project_template archive --format=tar main | tar -x -C ../new-project
   cd ../new-project
   git init -b main
   ```

   Do not clone the template and keep its commits: they would become part of
   the new project's history.
2. Check the email Git will commit with, and make sure it is your GitHub
   noreply address:

   ```sh
   git config user.name
   git config user.email
   ```

3. Turn on the hooks. Git does not do this on clone, so repeat it in every new
   clone and worktree checkout of the project:

   ```sh
   git config core.hooksPath .githooks
   ```

4. Make the first commit and run the full check before the first push:

   ```sh
   python3 scripts/check_personal_details.py
   ```

5. On GitHub, keep the `Personal details` workflow required for merging if
   the repository uses branch protection or rulesets.

## Template versioning and updates

This repository tracks its template version in `.template-version.json` and
records upstream template changes in `TEMPLATE_CHANGELOG.md`. Check for updates
with `python3 scripts/template_version.py check` (cached every 48 hours; use
`--force` to check immediately) and apply approved updates with
`python3 scripts/template_version.py apply`. See `docs/template-versioning.md`
for details.
