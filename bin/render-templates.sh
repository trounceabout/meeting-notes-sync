#!/usr/bin/env bash
# bin/render-templates.sh
# Turns the templates in templates/ into ready-to-use files, filling in the values from the
# user's config. It only WRITES INTO AN OUTPUT FOLDER. It never touches the vault, your
# ~/Library/LaunchAgents folder, or your existing filing-rules.md; copying files into place is a
# separate, visible step done by the installer.
#
#   bin/render-templates.sh                 # writes to  <config dir>/rendered/
#   bin/render-templates.sh --out /some/dir # writes there instead
#
# Output files:
#   filing-rules.md                  -> the user's editable copy of the filing rules
#   <launchd label>.plist            -> the scheduled job
#   Transcripts to paste.base        -> the Obsidian base that lists transcripts still to paste

set -euo pipefail

# Show the help text without needing a config file yet (a new user will try -h first).
case " $* " in *" -h "*|*" --help "*) sed -n '2,15p' "$0"; exit 0 ;; esac

# shellcheck source=../lib/common.sh
source "$(dirname "$0")/../lib/common.sh"

OUT_DIR="$MNS_CONFIG_DIR/rendered"
while [ $# -gt 0 ]; do
  case "$1" in
    --out) OUT_DIR="${2:?--out needs a folder}"; shift ;;
    -h|--help) sed -n '2,15p' "$0"; exit 0 ;;
    *) die "Unknown option: $1" ;;
  esac
  shift
done
mkdir -p "$OUT_DIR"

# --- Work out the values that go into the templates ---------------------------
# Each R_<NAME> environment variable fills the matching {{NAME}} placeholder.
export R_VAULT="$SYNC_VAULT_NAME"
export R_NOTES_DIR="$SYNC_NOTES_DIR"
export R_TRANSCRIPTS_DIR="$SYNC_TRANSCRIPTS_DIR"
export R_ONE_ON_ONE_DIR="$SYNC_ONE_ON_ONE_DIR"
export R_USER_FIRST="$SYNC_USER_FIRST"

# A sentence about who the user's real 1:1s are. (Kept free of pronouns on purpose.)
if [ -n "$SYNC_ONE_ON_ONE_PEOPLE" ]; then
  R_ONE_ON_ONE_SENTENCE="real 1:1s are mostly with $SYNC_ONE_ON_ONE_PEOPLE, rarely with others"
else
  R_ONE_ON_ONE_SENTENCE="real 1:1s are comparatively rare"
fi
export R_ONE_ON_ONE_SENTENCE

# Optional Linear hint (a whole block of text, or a one-line "skip").
if [ "$SYNC_USE_LINEAR" = "1" ]; then
  R_LINEAR_STEP='     b) LINEAR HINT: call Linear list_projects ONCE per run (state="started", member="me",
        fields=["name"]) and remember the names. If the meeting is clearly about one of
        those projects, use its Linear name.'
else
  R_LINEAR_STEP='     b) (Linear is not connected; skip this step.)'
fi
export R_LINEAR_STEP

# launchd job values.
export R_LAUNCHD_LABEL="$SYNC_LAUNCHD_LABEL"
export R_SYNC_SCRIPT="$MNS_HOME/bin/sync.sh"
export R_CONFIG_DIR="$MNS_CONFIG_DIR"
export R_INTERVAL_SECONDS=$((SYNC_POLL_MINUTES * 60))
export R_LAUNCHD_LOG="${SYNC_LOG_FILE%.log}.launchd.log"

# launchd starts jobs with a tiny PATH, so list the folders holding the tools we need.
tool_dir() { local p; p="$(command -v "$1" 2>/dev/null || true)"; [ -n "$p" ] && dirname "$p"; }
claude_dir="$(tool_dir claude)";   [ -n "$claude_dir" ]   || die "Can't find the 'claude' command on your PATH"
obsidian_dir=""
if [ "$SYNC_VAULT_BACKEND" = "obsidian" ]; then   # only the CLI backend needs the obsidian command
  obsidian_dir="$(tool_dir obsidian)"; [ -n "$obsidian_dir" ] || die "Can't find the 'obsidian' command on your PATH (turn on the Obsidian CLI)"
fi
R_PATH_VALUE="$(printf '%s\n' "$claude_dir" "$obsidian_dir" /opt/homebrew/bin /usr/local/bin /usr/bin /bin /usr/sbin /sbin | awk '!seen[$0]++' | paste -sd: -)"
export R_PATH_VALUE

# Base formulas depend on how long the note taker keeps transcripts.
# (The quote characters inside these formulas are meant literally: they go into a YAML file.)
# shellcheck disable=SC2089,SC2090
if [ "$SYNC_TRANSCRIPT_RETENTION_DAYS" -gt 0 ]; then
  R_STATE_FORMULA="if(file.size > 1000, \"Pasted\", if(Date && (today() - date(Date)).days > $SYNC_TRANSCRIPT_RETENTION_DAYS, \"Expired\", \"Needs transcript\"))"
  R_DAYS_LEFT_FORMULA="if(Date, $SYNC_TRANSCRIPT_RETENTION_DAYS - (today() - date(Date)).days, \"\")"
else
  R_STATE_FORMULA='if(file.size > 1000, "Pasted", "Needs transcript")'
  R_DAYS_LEFT_FORMULA='""'
fi
# shellcheck disable=SC2090
export R_STATE_FORMULA R_DAYS_LEFT_FORMULA

# --- Fill one template. Any {{PLACEHOLDER}} we don't know is an error, not silently blank. ----
render() {
  perl -pe 's/\{\{(\w+)\}\}/exists $ENV{"R_$1"} ? $ENV{"R_$1"} : die "Unknown placeholder {{$1}} in $ARGV\n"/ge' "$1" > "$2"
}

T="$MNS_HOME/templates"
render "$T/filing-rules.md.tmpl"             "$OUT_DIR/filing-rules.md"
render "$T/launchd.plist.tmpl"               "$OUT_DIR/$SYNC_LAUNCHD_LABEL.plist"
render "$T/transcripts-to-paste.base.tmpl"   "$OUT_DIR/Transcripts to paste.base"

echo "Rendered into: $OUT_DIR"
ls -1 "$OUT_DIR"
