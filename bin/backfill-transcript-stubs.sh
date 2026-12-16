#!/usr/bin/env bash
# bin/backfill-transcript-stubs.sh
# For every note the sync created (it has a source_id, or the older granola_id) that doesn't have a "Transcript:" link yet,
# create an EMPTY linked transcript page to paste into later, and add the link to the note.
#
#   bin/backfill-transcript-stubs.sh          -> PLAN only (changes nothing)
#   bin/backfill-transcript-stubs.sh --apply  -> create the pages
#   (add --dry-run to force plan-only; it wins over --apply)
#
# Safe to re-run: it skips notes that already have a Transcript link, and never overwrites.

set -euo pipefail

# Show the help text without needing a config file yet (a new user will try -h first).
case " $* " in *" -h "*|*" --help "*) sed -n '2,10p' "$0"; exit 0 ;; esac

# shellcheck source=../lib/common.sh
source "$(dirname "$0")/../lib/common.sh"

case "$SYNC_TRANSCRIPT_MODE" in stub|auto) ;; *) die "SYNC_TRANSCRIPT_MODE is '$SYNC_TRANSCRIPT_MODE'; nothing to do (set it to 'stub' or 'auto' to use this).";; esac

VAULT="$SYNC_VAULT_NAME"
APPLY=0; DRYRUN=0
for arg in "$@"; do
  case "$arg" in
    --apply) APPLY=1 ;;
    --dry-run) DRYRUN=1 ;;
    -h|--help) sed -n '2,10p' "$0"; exit 0 ;;
    *) die "Unknown option: $arg" ;;
  esac
done
[ "$DRYRUN" -eq 1 ] && APPLY=0   # --dry-run beats --apply, whatever the order
made=0; skipped=0; failed=0

# The "while read" loop below reads file names from find. The Obsidian CLI also reads standard
# input, which would swallow the rest of the list, so every CLI call gets </dev/null.
while IFS= read -r -d '' f; do
  rel="${f#"$SYNC_VAULT_PATH"/}"                       # e.g. Meetings/Meeting notes/Projects/X/Note.md
  grep -q -E '^(source_id|granola_id):' "$f" || continue                # only notes the sync created
  if grep -q '^Transcript:' "$f"; then skipped=$((skipped+1)); continue; fi

  name="$(basename "$f" .md)"
  sub="$(dirname "${rel#"$SYNC_NOTES_DIR"/}")"          # e.g. "Projects/X", "All-hands", "." for none
  [ "$sub" = "." ] && sub=""
  case "$sub" in "$SYNC_ONE_ON_ONE_DIR"*) sub="$SYNC_ONE_ON_ONE_TRANSCRIPTS_DIR" ;; esac   # 1:1s: no year folder
  stub_name="$name - Transcript"
  stub_rel="$SYNC_TRANSCRIPTS_DIR${sub:+/$sub}/$stub_name.md"
  date="$(grep -m1 '^Date:' "$f" | sed 's/^Date: *//')"

  if [ -e "$SYNC_VAULT_PATH/$stub_rel" ]; then echo "SKIP (page exists) $stub_rel"; skipped=$((skipped+1)); continue; fi
  echo "page: ${stub_rel#"$SYNC_TRANSCRIPTS_DIR"/}"
  [ "$APPLY" -eq 1 ] || continue

  body="---\nDate: $date\nType:\n  - Transcript\nMeeting: \"[[$name]]\"\nStatus: Needs transcript\n---\n> [!todo] Paste the transcript here\n> Transcripts can't be exported automatically. Open this meeting in your note taker, copy the transcript, paste it below this box, then change Status above to Done.\n\n"
  out="$(obsidian vault="$VAULT" create path="$stub_rel" content="$body" 2>&1 </dev/null)"
  case "$out" in *Error*) echo "   FAILED create: $out"; failed=$((failed+1)); continue ;; esac
  # Link the note to its page only AFTER the page exists.
  out="$(obsidian vault="$VAULT" property:set name="Transcript" value="[[$stub_name]]" type=text path="$rel" 2>&1 </dev/null)"
  case "$out" in *Error*) echo "   FAILED link: $out"; failed=$((failed+1)) ;; *) made=$((made+1)) ;; esac
done < <(find "$SYNC_VAULT_PATH/$SYNC_NOTES_DIR" -type f -name '*.md' -print0 | sort -z)

echo "----"
if [ "$APPLY" -eq 1 ]; then echo "created=$made skipped=$skipped failed=$failed"; else echo "PLAN ONLY (nothing changed). already-linked/skipped=$skipped"; fi
