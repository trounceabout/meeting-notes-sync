#!/usr/bin/env bash
# bin/apply-refile.sh
# Applies a re-file proposal made by bin/propose-refile.sh (after a human has reviewed/edited it).
#
#   bin/apply-refile.sh [proposal-file]            -> PLAN only: prints what it would do, changes nothing
#   bin/apply-refile.sh [proposal-file] --apply    -> really move the notes
#   (add --dry-run to any call to force plan-only; it wins over --apply)
#
# What it does for each "MOVE" line:
#   - notes the sync created (they have a source_id, or the older granola_id): sets their Type (and Project) properties, then moves them
#   - notes written by hand: MOVES ONLY. Their text and properties are never edited.
# Moves go through the Obsidian CLI so links to the note stay valid. Nothing is deleted or overwritten.
# To change a decision, edit that line in the proposal file before applying.

set -euo pipefail

# Show the help text without needing a config file yet (a new user will try -h first).
case " $* " in *" -h "*|*" --help "*) sed -n '2,14p' "$0"; exit 0 ;; esac

# shellcheck source=../lib/common.sh
source "$(dirname "$0")/../lib/common.sh"

VAULT="$SYNC_VAULT_NAME"
PROPOSAL=""
APPLY=0
DRYRUN=0
for arg in "$@"; do
  case "$arg" in
    --apply) APPLY=1 ;;
    --dry-run) DRYRUN=1 ;;
    -h|--help) sed -n '2,14p' "$0"; exit 0 ;;
    *) PROPOSAL="$arg" ;;
  esac
done
[ "$DRYRUN" -eq 1 ] && APPLY=0   # --dry-run beats --apply, whatever the order
PROPOSAL="${PROPOSAL:-$MNS_CONFIG_DIR/rendered/refile_proposal.txt}"
[ -f "$PROPOSAL" ] || die "No proposal file at $PROPOSAL (run bin/propose-refile.sh first)"

trim() { sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//'; }

# The proposal file was written by a model from meeting-derived text, so its paths are UNTRUSTED.
# Accept a path only if it is a .md file inside the notes folder with no hidden or ".." segments
# (a segment starting with a dot covers "..", "." and ".obsidian" in one rule) and no line breaks.
safe_note_path() {
  local p="$1"
  case "$p" in "$SYNC_NOTES_DIR"/*.md) ;; *) return 1 ;; esac
  case "/$p/" in */.*) return 1 ;; esac
  case "$p" in *$'\n'*|*$'\r'*) return 1 ;; esac
  return 0
}

moved=0; skipped=0; failed=0
while IFS= read -r line; do
  case "$line" in MOVE\ \|*) ;; *) continue ;; esac
  cur="$(printf '%s' "$line" | awk -F' \\| ' '{print $2}' | trim)"
  new="$(printf '%s' "$line" | awk -F' \\| ' '{print $3}' | trim)"
  typ="$(printf '%s' "$line" | awk -F' \\| ' '{print $4}' | trim)"
  prj="$(printf '%s' "$line" | awk -F' \\| ' '{print $5}' | trim)"

  if ! safe_note_path "$cur" || ! safe_note_path "$new"; then
    echo "SKIP (unsafe path) $cur -> $new"; skipped=$((skipped+1)); continue
  fi

  # Never trust a "hand-written/synced" label from the proposal: a source_id (or legacy granola_id) means the sync made it.
  if grep -q -E '^(source_id|granola_id):' "$SYNC_VAULT_PATH/$cur" 2>/dev/null; then origin=synced; else origin=hand; fi

  if [ ! -f "$SYNC_VAULT_PATH/$cur" ]; then echo "SKIP (missing)     $cur"; skipped=$((skipped+1)); continue; fi
  if [ -e "$SYNC_VAULT_PATH/$new" ];   then echo "SKIP (dest exists) $new"; skipped=$((skipped+1)); continue; fi

  printf '%-6s %s -> %s  [%s%s]\n' "$origin" "${cur#"$SYNC_NOTES_DIR"/}" "${new#"$SYNC_NOTES_DIR"/}" "$typ" "$([ "$prj" != "-" ] && echo ", Project: $prj" || true)"
  [ "$APPLY" -eq 1 ] || continue

  # The destination folder may not exist yet (the vault is a normal local folder).
  mkdir -p "$SYNC_VAULT_PATH/$(dirname "$new")"
  out=""
  if [ "$origin" = synced ]; then
    out+="$(obsidian vault="$VAULT" property:set name="Type" value="$typ" type=list path="$cur" 2>&1 </dev/null)"
    if [ "$prj" != "-" ]; then
      out+="$(obsidian vault="$VAULT" property:set name="Project" value="$prj" type=text path="$cur" 2>&1 </dev/null)"
    fi
  fi
  # NOTE: every Obsidian CLI call gets </dev/null, because the CLI reads standard input and would
  # otherwise swallow the rest of the proposal file that this loop is reading.
  out+="$(obsidian vault="$VAULT" move path="$cur" to="$new" 2>&1 </dev/null)"
  case "$out" in *Error*) echo "   FAILED: $out"; failed=$((failed+1)) ;; *) moved=$((moved+1)) ;; esac
done < "$PROPOSAL"

echo "----"
if [ "$APPLY" -eq 1 ]; then echo "moved=$moved skipped=$skipped failed=$failed"; else echo "PLAN ONLY. skipped=$skipped (nothing changed). Add --apply to do it."; fi
