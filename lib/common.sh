#!/usr/bin/env bash
# shellcheck disable=SC2034  # these variables are used by the scripts that source this file
# lib/common.sh
# Shared by every script in this package. It does three things:
#   1. finds and loads the user's config file,
#   2. fills in sensible defaults for anything the config leaves out,
#   3. provides a few small helpers (die, log).
#
# Nothing personal lives in the package. Everything that is specific to a person (vault, name,
# folders, schedule...) comes from their config file, which lives OUTSIDE the package:
#   ~/.config/meeting-notes-sync/config.env        (or the folder named by $MNS_CONFIG_DIR)
#
# This file is meant to be `source`d, not run.

# Where the package itself is (so scripts can find templates etc., wherever it's installed).
MNS_HOME="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

# Where the user's own files live: config.env, filing-rules.md, extra-instructions.md.
MNS_CONFIG_DIR="${MNS_CONFIG_DIR:-$HOME/.config/meeting-notes-sync}"
MNS_CONFIG_FILE="$MNS_CONFIG_DIR/config.env"

die() { echo "ERROR: $*" >&2; exit 1; }

[ -f "$MNS_CONFIG_FILE" ] || die "No config file at $MNS_CONFIG_FILE. Copy config/config.example.env there and edit it (or run the setup skill)."

# The config is a plain shell file (KEY="value" lines), so we can simply `source` it.
# shellcheck disable=SC1090
source "$MNS_CONFIG_FILE"

# --- Required settings --------------------------------------------------------
for required in SYNC_VAULT_NAME SYNC_VAULT_PATH SYNC_USER_NAME; do
  [ -n "${!required:-}" ] || die "$required is not set in $MNS_CONFIG_FILE"
done
[ -d "$SYNC_VAULT_PATH" ] || die "SYNC_VAULT_PATH ($SYNC_VAULT_PATH) is not a folder"

# --- Optional settings, with defaults -----------------------------------------
# Names and places
: "${SYNC_USER_FIRST:=${SYNC_USER_NAME%% *}}"          # first word of the full name
: "${SYNC_TIMEZONE:=$(readlink /etc/localtime 2>/dev/null | sed 's|.*/zoneinfo/||')}"
: "${SYNC_TIMEZONE:=UTC}"
# Folder layout inside the vault (all relative to the vault root)
: "${SYNC_NOTES_DIR:=Meetings/Meeting notes}"
: "${SYNC_VAULT_BACKEND:=files}"   # files = write the vault folder directly (no Obsidian window); obsidian = use the Obsidian CLI
: "${SYNC_TRANSCRIPTS_DIR:=Meetings/Transcripts}"
: "${SYNC_PEOPLE_DIR:=People}"
: "${SYNC_ONE_ON_ONE_DIR:=One on Ones}"                 # folder (under SYNC_NOTES_DIR) for 1:1s
: "${SYNC_ONE_ON_ONE_TRANSCRIPTS_DIR:=$SYNC_ONE_ON_ONE_DIR}"   # same, under SYNC_TRANSCRIPTS_DIR
: "${SYNC_ONE_ON_ONE_PEOPLE:=}"                         # comma-separated names; may be empty
# Behaviour
: "${SYNC_MODEL:=haiku}"                                 # model for the unattended sync
: "${SYNC_SOURCE:=granola}"                              # which note taker adapter to use (sources/<name>)
: "${SYNC_TRANSCRIPT_MODE:=stub}"                        # stub = empty linked page to paste into; auto = fill it when the source has a transcript, else stub; none = skip
: "${SYNC_TRANSCRIPT_RETENTION_DAYS:=0}"                 # 0 = the note taker keeps transcripts forever
: "${SYNC_USE_LINEAR:=0}"                                # 1 = use read-only Linear project names as a hint
# Schedule
: "${SYNC_POLL_MINUTES:=10}"
: "${SYNC_HOURS_START:=7}"
: "${SYNC_HOURS_END:=19}"
: "${SYNC_WEEKDAYS_ONLY:=1}"
# Where the job keeps its bookkeeping
: "${SYNC_STATE_DIR:=$HOME/.local/state/meeting-notes-sync}"
: "${SYNC_LOG_FILE:=$HOME/Library/Logs/meeting-notes-sync.log}"
: "${SYNC_LAUNCHD_LABEL:=com.meeting-notes-sync}"

# The user's own copy of the filing rules (edited freely by them) and optional extra instructions.
MNS_RULES_FILE="$MNS_CONFIG_DIR/filing-rules.md"
MNS_EXTRA_FILE="$MNS_CONFIG_DIR/extra-instructions.md"

# Basic sanity checks so a typo in the config fails loudly, not silently.
case "$SYNC_TRANSCRIPT_MODE" in stub|auto|none) ;; *) die "SYNC_TRANSCRIPT_MODE must be 'stub', 'auto' or 'none'";; esac
case "$SYNC_USE_LINEAR" in 0|1) ;; *) die "SYNC_USE_LINEAR must be 0 or 1";; esac
case "$SYNC_WEEKDAYS_ONLY" in 0|1) ;; *) die "SYNC_WEEKDAYS_ONLY must be 0 or 1";; esac
# Folder settings end up inside permission patterns for the background job, so they must be plain
# relative folder names: no commas (they split the list), no quotes, no leading "/" or ".", no "..".
case "$SYNC_VAULT_BACKEND" in files|obsidian) ;; *) die "SYNC_VAULT_BACKEND must be files or obsidian (got '$SYNC_VAULT_BACKEND')";; esac
for n in SYNC_NOTES_DIR SYNC_TRANSCRIPTS_DIR SYNC_PEOPLE_DIR SYNC_ONE_ON_ONE_DIR SYNC_ONE_ON_ONE_TRANSCRIPTS_DIR; do
  v="${!n}"
  case "$v" in ''|/*|.*|*/|*:*|*,*|*\"*|*\'*|*..*|*$'\n'*) die "$n must be a plain relative folder name without a trailing / or : (got '$v')";; esac
done
for n in SYNC_POLL_MINUTES SYNC_HOURS_START SYNC_HOURS_END SYNC_TRANSCRIPT_RETENTION_DAYS; do
  case "${!n}" in ''|*[!0-9]*) die "$n must be a whole number";; esac
done

# --- Note-taker adapters -------------------------------------------------------
# An adapter is a folder with adapter.env, list.md and read.md (see sources/granola/).
# The user's own adapters (in their config folder) take precedence over the bundled ones.
# The name is restricted so it can never point outside those folders.
case "$SYNC_SOURCE" in ''|*[!a-z0-9_-]*|-*) die "SYNC_SOURCE must be lowercase letters, digits, - or _ (got '$SYNC_SOURCE')";; esac
MNS_PKG_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
if [ -d "$MNS_CONFIG_DIR/sources/$SYNC_SOURCE" ]; then
  MNS_ADAPTER_DIR="$MNS_CONFIG_DIR/sources/$SYNC_SOURCE"
elif [ -d "$MNS_PKG_DIR/sources/$SYNC_SOURCE" ]; then
  MNS_ADAPTER_DIR="$MNS_PKG_DIR/sources/$SYNC_SOURCE"
else
  die "No adapter named '$SYNC_SOURCE' (looked in $MNS_CONFIG_DIR/sources and $MNS_PKG_DIR/sources)"
fi
for f in adapter.env list.md read.md; do
  [ -f "$MNS_ADAPTER_DIR/$f" ] || die "Adapter '$SYNC_SOURCE' is missing $f (in $MNS_ADAPTER_DIR)"
done
ADAPTER_LABEL=""; ADAPTER_TOOLS=""; ADAPTER_TRANSCRIPTS="no"
ADAPTER_TRANSCRIPT_TOOL=""; ADAPTER_TRANSCRIPT_ID_FIELD=""   # optional: lets the SCRIPT write transcripts (see lib/transcripts.sh)
# shellcheck source=/dev/null
source "$MNS_ADAPTER_DIR/adapter.env"
[ -n "$ADAPTER_TOOLS" ] || die "Adapter '$SYNC_SOURCE' lists no ADAPTER_TOOLS"
# Guard: an adapter may only grant READ tools from connectors; no shell access and no write verbs.
case ",$ADAPTER_TOOLS," in *,Bash*|*"("*) die "Adapter '$SYNC_SOURCE': ADAPTER_TOOLS may only contain connector tool names";; esac
for t in ${ADAPTER_TOOLS//,/ }; do
  case "$t" in
    mcp__*__create*|mcp__*__update*|mcp__*__delete*|mcp__*__save*|mcp__*__send*|mcp__*__share*|mcp__*__trash*|mcp__*__remove*|mcp__*__add_*)
      die "Adapter '$SYNC_SOURCE' asks for a tool that looks like it can change data ($t). The sync is read-only on the source side." ;;
  esac
done

# Script-written transcripts (optional per adapter): the connector tool whose result holds the transcript,
# the name of its "which document" argument, and an extractor sources/<name>/transcript.pl.
if [ -n "$ADAPTER_TRANSCRIPT_TOOL" ]; then
  case ",$ADAPTER_TOOLS," in *",$ADAPTER_TRANSCRIPT_TOOL,"*) ;; *) die "Adapter '$SYNC_SOURCE': ADAPTER_TRANSCRIPT_TOOL must also be listed in ADAPTER_TOOLS";; esac
  case "$ADAPTER_TRANSCRIPT_ID_FIELD" in ''|*[!A-Za-z0-9_]*) die "Adapter '$SYNC_SOURCE': ADAPTER_TRANSCRIPT_ID_FIELD must be a plain argument name";; esac
  [ -f "$MNS_ADAPTER_DIR/transcript.pl" ] || die "Adapter '$SYNC_SOURCE' sets ADAPTER_TRANSCRIPT_TOOL but has no transcript.pl"
fi

# A timestamped message that goes to the screen and the log file.
# (MODE is set by the calling script, e.g. "dry-run" or "write".)
log() {
  mkdir -p "$(dirname "$SYNC_LOG_FILE")"
  printf '%s [%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "${MODE:-run}" "$*" | tee -a "$SYNC_LOG_FILE"
}
