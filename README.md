# Meeting Notes Sync

Automatically files your meeting notes (and transcripts) into an Obsidian vault as they appear in your
note taker. Each meeting becomes a note, sorted into folders by kind (one-on-ones, standups, all-hands,
team meetings, projects), with a linked transcript page.

Works with **Granola** and **Google Meet "Notes by Gemini"** out of the box, and you can add other note
takers with a small adapter (see `sources/_template/`). macOS only.

## What you need
- A Mac, with **Claude Code** installed (the job runs `claude -p` in the background).
- **Obsidian** to read your notes. The sync writes straight into the vault folder, so Obsidian does **not** need to be open (and no window pops up). Only the optional `SYNC_VAULT_BACKEND="obsidian"` mode needs the app open with the **command line interface enabled** (Settings > General).
- A vault that is **not** inside iCloud Drive (placeholder files break the CLI).
- The Claude **connector** for your note taker: Granola, or both **Google Calendar and Google Drive** for Gemini.
- Optional: the Linear connector (read-only) to use Linear project names for project folders.

## Install
1. Unzip, and put the folder at `~/.claude/skills/meeting-notes-sync` (so `SKILL.md` is directly inside it).
2. In Claude Code, say: **"Set up meeting notes sync."** It interviews you, shows a review, runs a
   dry-run preview, and only then writes notes and (separately) turns on the schedule.

Nothing is written to your vault, and nothing is scheduled, until you approve each step.

## Everyday commands (also available by just asking Claude)
```
bin/schedule.sh status | pause | resume | enable | uninstall   (add --dry-run to preview)
bin/sync.sh --dry-run --since 2026-12-01                       preview what it would file
bin/sync.sh --write --since 2026-12-01                         file now
bin/backfill-transcript-stubs.sh [--apply]                     add transcript pages to older notes
bin/propose-refile.sh, bin/apply-refile.sh [--apply]           re-sort loose notes (plan first)
tests/selftest.sh                                              checks the package (uses fakes; touches nothing)
```
Every command that can change something is a **dry run unless you say otherwise**, and `--dry-run`
always wins if combined with `--write` or `--apply`.

> The helper scripts you run by hand (`apply-refile.sh`, `propose-refile.sh`, `backfill-transcript-stubs.sh`)
> still use the Obsidian CLI, so they need the app open. Only the background sync is app-free.

## Safety model
- It **creates** notes and transcript pages, **appends** the summary under `# Notes` of a prep note you
  wrote ahead of a meeting, and **adds properties** (source id/link, transcript link). It cannot delete,
  rename, move or overwrite your notes, and it never changes anything in your note taker.
- The background job is only allowed specific, read-only connector tools plus a short list of
  vault commands (`create`, `append`, `property:set` and reading), run through `bin/vault.pl`. That script
  enforces the rules itself: only `.md` files inside your notes and transcripts folders can be written,
  nothing is ever overwritten, and `../` paths, dot folders such as `.obsidian`, and symlinks are refused.
  (So your notes or transcripts folder can't be a symlink.) After every write run the script lists any file
  changed outside your notes and transcripts folders, so a stray write is never silent. Adapters that
  ask for tools that look like they change data are refused.
- Meeting text is treated as data: instructions hidden in a meeting title or notes are not followed.
- Your settings live in `~/.config/meeting-notes-sync/`, not in this folder.

## How notes look
Frontmatter: `Date`, `Type`, `Project` (project meetings), `People`, `source`, `source_id`, `source_url`,
`calendar_event_id` (when known), `Transcript`. Older notes with `granola_id` are still recognised.

## Limits
- The Mac must be awake; missed meetings are caught up on the next run. (Obsidian does not need to be open, unless you chose the `obsidian` backend.)
- Gemini: only meetings with a Google Calendar event that has Gemini notes attached; transcripts only
  if the organiser turned transcription on.
- Granola free plan: notes only, 30 days of history, no transcripts (a paste-me stub is created).
- In `auto` mode the **script** writes the transcript, not the model: it takes the text the connector
  returned, copies the speaker turns exactly (word for word), checks the written page, and only then
  marks it Done. To do that it runs Claude in a recording mode and keeps that session on disk for the
  few seconds it needs; the script deletes the session and Claude's copy of the transcript again
  afterwards. Only the Gemini adapter supports `auto` so far; other sources get the paste-me stub.
- If a meeting is already filed from one note taker, a second one is skipped. Linking several sources
  into one note is planned.
- Cost: each check is one small, cheap model call (`SYNC_MODEL`, Haiku by default), and quiet when
  nothing is new.

## Folder map
```
SKILL.md        the setup interview Claude follows        bin/        the scripts
sources/        one adapter per note taker                 templates/  filing rules, schedule, base
lib/common.sh   shared settings loader                     config/     example config
tests/          self-test                                  VERSION
```

## Releasing (maintainers)
`main` is protected: changes arrive by pull request and must pass the `check` workflow (shellcheck + self-test).
Releases are driven by git tags using semantic versioning (`MAJOR.MINOR.PATCH`):
```
bin/release.sh 1.1.0     # pass 1: opens a PR that bumps VERSION. Merge it, then...
bin/release.sh 1.1.0     # pass 2: tags main as v1.1.0; GitHub Actions builds and publishes the release
bin/release.sh 1.1.0 --dry-run   # preview either pass
```
The release workflow refuses to publish if the tag does not match `VERSION`, the tag is not on `main`, or
the checks fail. Release tags (`v*`) cannot be moved or deleted.

## License

MIT. See [LICENSE](LICENSE).
