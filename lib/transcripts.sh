#!/usr/bin/env bash
# lib/transcripts.sh
# Writes transcripts into their pages WITH THE SCRIPT, not the model, so the words are copied exactly.
# Sourced by bin/sync.sh (needs lib/common.sh loaded first: SYNC_* settings, MNS_ADAPTER_DIR, log).
#
# How it fits together (auto transcript mode, write mode only):
#   1. The headless Claude run is started with --output-format stream-json, which records every
#      connector result byte for byte.
#   2. The model makes the usual stub page and prints a line  TRANSCRIPT <page path> <source id>.
#      It never sees or types the transcript.
#   3. finish_transcripts (below) takes the saved connector result for that id, runs the adapter's
#      extractor (sources/<name>/transcript.pl), and writes the page itself. It checks the page is
#      still an untouched stub first, and checks the written text against the extraction afterwards.

# Claude Code parks big connector results (and the session log) under ~/.claude/projects. They contain
# the full transcript, so remove exactly what THIS run created, and nothing else:
# only paths of the exact shape Claude Code uses, only for a session id we read from the run's own output.
cleanup_run_leftovers() {
  local sid="$1" list="$2" p dir
  if [ -n "$list" ] && [ -f "$list" ]; then
    while IFS= read -r p; do
      case "$p" in
        "$HOME"/.claude/projects/*/*/tool-results/toolu_*.txt) ;;
        *) continue ;;
      esac
      case "$p" in *..*) continue ;; esac
      [ -f "$p" ] && [ ! -L "$p" ] && rm -f -- "$p"
    done < "$list"
  fi
  case "$sid" in
    [0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]-[0-9a-f][0-9a-f][0-9a-f][0-9a-f]-[0-9a-f][0-9a-f][0-9a-f][0-9a-f]-[0-9a-f][0-9a-f][0-9a-f][0-9a-f]-[0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]) ;;
    *) return 0 ;;
  esac
  [ -d "$HOME/.claude/projects" ] || return 0
  # <projects>/<encoded cwd>/<session>.jsonl and the <session>/ folder next to it
  find "$HOME/.claude/projects" -maxdepth 2 -type f -name "$sid.jsonl" -exec rm -f {} + 2>/dev/null || true
  while IFS= read -r dir; do
    [ -n "$dir" ] && [ ! -L "$dir" ] && rm -rf -- "$dir"
  done < <(find "$HOME/.claude/projects" -maxdepth 2 -type d -name "$sid" 2>/dev/null)
}

# finish_transcripts <run output text> <folder with the saved connector results>
finish_transcripts() {
  local text="$1" docdir="$2" line rel sid reason
  while IFS= read -r line; do
    [[ "$line" =~ ^TRANSCRIPT\ (.+\.md)\ ([A-Za-z0-9_-]{6,200})$ ]] || continue
    rel="${BASH_REMATCH[1]}"; sid="${BASH_REMATCH[2]}"
    if reason="$(write_one_transcript "$rel" "$sid" "$docdir")"; then
      log "TRANSCRIPT_WRITTEN $rel ($reason)"
    else
      log "WARN transcript not written $rel: $reason (the page stays a stub)"
    fi
  done <<<"$text"
}

# Prints a short reason on stdout; exit status 0 = page written and verified.
write_one_transcript() {
  local rel="$1" sid="$2" docdir="$3"
  local root full dir base doc tr tmp n
  # The page must be a plain relative .md path inside the transcripts folder.
  case "$rel" in
    "$SYNC_TRANSCRIPTS_DIR"/*.md) ;;
    *) echo "path is outside $SYNC_TRANSCRIPTS_DIR"; return 1 ;;
  esac
  case "/$rel/" in */../*|*/./*|*//*) echo "path has dot segments"; return 1 ;; esac
  full="$SYNC_VAULT_PATH/$rel"
  { [ -f "$full" ] && [ ! -L "$full" ]; } || { echo "page does not exist"; return 1; }
  # After resolving symlinks it must still be under the transcripts folder.
  root="$(cd "$SYNC_VAULT_PATH/$SYNC_TRANSCRIPTS_DIR" 2>/dev/null && pwd -P)" || { echo "no transcripts folder"; return 1; }
  dir="$(cd "$(dirname "$full")" && pwd -P)" || { echo "bad folder"; return 1; }
  case "$dir/" in "$root"/*) ;; *) echo "path escapes the transcripts folder"; return 1 ;; esac
  base="$(basename "$full")"; full="$dir/$base"

  # Only an untouched stub may be filled: frontmatter says "Needs transcript", and below it there is
  # nothing but blank lines and the "> ..." callout box. Anything the user typed or pasted stops us.
  if ! awk '
      NR==1 { if ($0 != "---") bad=1; next }
      !done && $0=="---" { done=1; next }
      !done { if ($0=="Status: Needs transcript") st=1; next }
      $0 !~ /^[[:space:]]*$/ && $0 !~ /^>/ { bad=1 }
      END { exit (bad || !done || !st) ? 1 : 0 }' "$full"; then
    echo "page is not an untouched \"Needs transcript\" stub"; return 1
  fi

  doc="$docdir/$sid.txt"
  [ -s "$doc" ] || { echo "no connector result saved for $sid"; return 1; }
  tr="$(mktemp "${TMPDIR:-/tmp}/mns-tr.XXXXXX")"
  if ! perl "$MNS_ADAPTER_DIR/transcript.pl" < "$doc" > "$tr" 2>/dev/null || [ ! -s "$tr" ]; then
    rm -f "$tr"; echo "the document has no transcript"; return 1
  fi

  # New page = the same frontmatter with Status: Done, then the transcript. Built next to the page
  # (hidden name, Obsidian ignores it) and moved into place only after it checks out.
  tmp="$(mktemp "$dir/.mns-tmp.XXXXXX")"
  {
    awk '
      NR==1 { print; next }
      !done && $0=="---" { done=1; print; exit }
      $0=="Status: Needs transcript" { print "Status: Done"; next }
      { print }' "$full"
    cat "$tr"
  } > "$tmp"
  n="$(wc -c < "$tr" | tr -d ' ')"
  if ! tail -c "$n" "$tmp" | cmp -s - "$tr" || ! head -n 1 "$tmp" | grep -qx -- '---'; then
    rm -f "$tmp" "$tr"; echo "check after writing failed"; return 1
  fi
  mv -f "$tmp" "$full" || { rm -f "$tmp" "$tr"; echo "could not move the page into place"; return 1; }
  echo "$(wc -l < "$tr" | tr -d ' ') lines, $n bytes"
  rm -f "$tr"
}
