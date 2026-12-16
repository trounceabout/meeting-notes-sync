#!/usr/bin/env bash
# bin/schedule.sh
# Turns the automatic schedule on and off. This is the ONLY script that touches launchd (the macOS
# scheduler) or ~/Library/LaunchAgents, and it only ever touches ITS OWN job (the label in your config).
#
#   bin/schedule.sh status                  # is it scheduled? when did it last run? what did the log say?
#   bin/schedule.sh enable    [--dry-run]   # install the job and start it (it also runs once right away)
#   bin/schedule.sh pause     [--dry-run]   # stop the job but keep it installed
#   bin/schedule.sh resume    [--dry-run]   # start a paused job again
#   bin/schedule.sh uninstall [--dry-run]   # stop it and remove the job file
#
# --dry-run prints every command it WOULD run and changes nothing.
# Uninstall never deletes your notes, your config, or your sync history (last_run).

set -euo pipefail

# Show the help text without needing a config file yet (a new user will try -h first).
case " $* " in *" -h "*|*" --help "*) sed -n '2,13p' "$0"; exit 0 ;; esac

# shellcheck source=../lib/common.sh
source "$(dirname "$0")/../lib/common.sh"

ACTION="${1:-}"; [ $# -gt 0 ] && shift
DRYRUN=0
for arg in "$@"; do
  case "$arg" in
    --dry-run) DRYRUN=1 ;;
    -h|--help) sed -n '2,13p' "$0"; exit 0 ;;
    *) die "Unknown option: $arg" ;;
  esac
done

LABEL="$SYNC_LAUNCHD_LABEL"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
DOMAIN="gui/$(id -u)"
RENDERED="$MNS_CONFIG_DIR/rendered"

# run <command...>: prints the command; actually runs it unless --dry-run.
run() {
  if [ "$DRYRUN" -eq 1 ]; then echo "[dry-run] would run: $*"; else echo "+ $*"; "$@"; fi
}
is_loaded() { launchctl print "$DOMAIN/$LABEL" >/dev/null 2>&1; }

case "$ACTION" in
  status)
    if is_loaded; then echo "Schedule: ON (loaded as $LABEL)"; else echo "Schedule: OFF"; fi
    [ -f "$PLIST" ] && echo "Job file: $PLIST" || echo "Job file: not installed"
    if [ -f "$SYNC_STATE_DIR/last_run" ]; then echo "Last successful run covered up to: $(cat "$SYNC_STATE_DIR/last_run")"; else echo "No successful run yet."; fi
    [ -d "$SYNC_STATE_DIR/lock" ] && echo "A run is in progress right now (or crashed: see the log)."
    if [ -f "$SYNC_LOG_FILE" ]; then echo "--- last log lines ($SYNC_LOG_FILE)"; tail -n 5 "$SYNC_LOG_FILE"; fi
    ;;

  enable)
    # 1. Render the job file from your config (writes only into the config folder).
    if [ "$DRYRUN" -eq 1 ]; then
      echo "[dry-run] would render templates into $RENDERED and copy $LABEL.plist to $PLIST"
    else
      "$(dirname "$0")/render-templates.sh" --out "$RENDERED" >/dev/null
      [ -f "$RENDERED/$LABEL.plist" ] || die "The renderer did not produce $LABEL.plist"
      plutil -lint "$RENDERED/$LABEL.plist" >/dev/null || die "The generated job file is not valid"
    fi
    [ -f "$MNS_RULES_FILE" ] || die "No filing rules at $MNS_RULES_FILE. Copy $RENDERED/filing-rules.md there first (the setup does this)."
    # 2. Put it in place and start it. bootout first so enabling twice is harmless.
    run mkdir -p "$HOME/Library/LaunchAgents" "$(dirname "$SYNC_LOG_FILE")"
    if [ "$DRYRUN" -eq 1 ]; then
      echo "[dry-run] would run: cp $RENDERED/$LABEL.plist $PLIST"
    else
      is_loaded && launchctl bootout "$DOMAIN/$LABEL" 2>/dev/null || true
      cp "$RENDERED/$LABEL.plist" "$PLIST"
    fi
    run launchctl bootstrap "$DOMAIN" "$PLIST"
    echo "Enabled. It runs now and then every $SYNC_POLL_MINUTES minutes (only ${SYNC_HOURS_START}:00-${SYNC_HOURS_END}:00$([ "$SYNC_WEEKDAYS_ONLY" = 1 ] && echo ", weekdays"))."
    ;;

  pause)
    is_loaded || { echo "Already paused (not loaded)."; exit 0; }
    run launchctl bootout "$DOMAIN/$LABEL"
    echo "Paused. Resume with: bin/schedule.sh resume"
    ;;

  resume)
    [ -f "$PLIST" ] || die "Not installed yet. Use: bin/schedule.sh enable"
    is_loaded && { echo "Already running."; exit 0; }
    run launchctl bootstrap "$DOMAIN" "$PLIST"
    ;;

  uninstall)
    is_loaded && run launchctl bootout "$DOMAIN/$LABEL"
    [ -f "$PLIST" ] && run rm -f "$PLIST"
    echo "Uninstalled the schedule. Kept: your notes, $MNS_CONFIG_DIR (settings) and $SYNC_STATE_DIR (history)."
    ;;

  *)
    echo "Usage: bin/schedule.sh {status|enable|pause|resume|uninstall} [--dry-run]" >&2
    exit 2
    ;;
esac
