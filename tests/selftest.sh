#!/usr/bin/env bash
# tests/selftest.sh
# Checks the package without touching any real vault, connector or schedule. It uses FAKE `claude`
# and `obsidian` commands, so it is safe to run anywhere:
#   1. every script passes a syntax check (and shellcheck, if installed)
#   2. nothing personal leaked into the package (home paths, email addresses, and any words you
#      list in the file named by $MNS_DENYLIST_FILE, one per line)
#   3. every template renders with no leftover {{placeholders}}, and the settings change the output
#   4. the prompt the sync would send contains the configured values
#
#   tests/selftest.sh

set -euo pipefail

PKG="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
pass=0; fail=0

ok()   { pass=$((pass+1)); printf '  ok    %s\n' "$1"; }
bad()  { fail=$((fail+1)); printf '  FAIL  %s\n' "$1"; }
check() { # check "<description>" <command...>
  local d="$1"; shift
  if "$@" >/dev/null 2>&1; then ok "$d"; else bad "$d"; fi
}
has()    { grep -q -F -- "$2" "$1"; }          # file contains text
hasnt()  { ! grep -q -F -- "$2" "$1"; }        # file does not contain text
expect_empty() {                               # expect_empty "<description>" "<text that should be empty>"
  if [ -z "$2" ]; then ok "$1"; else bad "$1"; printf '%s\n' "$2" | head -5; fi
}

echo "== 1. syntax and lint"
for f in "$PKG"/bin/*.sh "$PKG"/lib/common.sh "$PKG"/tests/selftest.sh; do
  check "bash -n $(basename "$f")" bash -n "$f"
done
if command -v shellcheck >/dev/null 2>&1; then
  check "shellcheck (all scripts)" bash -c "cd '$PKG' && shellcheck bin/*.sh lib/common.sh tests/selftest.sh"
else
  echo "  skip  shellcheck not installed"
fi

echo "== 2. nothing personal in the package"
# Scan every file in the package except this test (it names the patterns it looks for).
# (find, not grep -r: BSD grep on macOS did not honour --exclude-dir=.git, so it read git's own files.
#  LICENSE is skipped because it names the public GitHub handle on purpose.)
scan() { find "$PKG" -type f -not -path '*/.git/*' -not -name selftest.sh -not -name LICENSE -not -name .DS_Store -print0 | xargs -0 grep -n -E -- "$1" 2>/dev/null || true; }
expect_empty "no absolute home paths" "$(scan '/Users/[A-Za-z0-9._-]+')"
expect_empty "no email addresses" "$(scan '[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}')"
if [ -n "${MNS_DENYLIST_FILE:-}" ] && [ -f "$MNS_DENYLIST_FILE" ]; then
  while IFS= read -r word; do
    [ -n "$word" ] || continue
    expect_empty "no '$word'" "$(scan "$word")"
  done < "$MNS_DENYLIST_FILE"
else
  echo "  skip  no \$MNS_DENYLIST_FILE given (point it at a file of names/words that must never appear)"
fi

echo "== 3. templates render"
# Fake tools so the test works on any machine and never touches the real ones.
mkdir -p "$TMP/fakebin" "$TMP/vault" "$TMP/state"
cat > "$TMP/fakebin/obsidian" <<'EOF'
#!/bin/sh
echo "1.0.0 (fake)"
EOF
cat > "$TMP/fakebin/claude" <<'EOF'
#!/bin/sh
# Saves the prompt it was given (the argument after -p) plus the --allowedTools value, and pretends
# the sync succeeded.
printf '%s' "$2" > "$FAKE_PROMPT_OUT"
while [ $# -gt 0 ]; do
  [ "$1" = "--allowedTools" ] && printf '%s' "$2" > "$FAKE_PROMPT_OUT.tools"
  [ "$1" = "--disallowedTools" ] && printf '%s' "$2" > "$FAKE_PROMPT_OUT.denied"
  shift
done
[ -n "${FAKE_STRAY:-}" ] && echo x > "$FAKE_STRAY"
if [ -n "${FAKE_OUTPUT:-}" ]; then printf '%b' "$FAKE_OUTPUT"; exit 0; fi
printf 'NOTHING_NEW\nSYNC_OK\n'
EOF
chmod +x "$TMP/fakebin/obsidian" "$TMP/fakebin/claude"
export PATH="$TMP/fakebin:$PATH"
export FAKE_PROMPT_OUT="$TMP/prompt.txt"

make_config() { # make_config <dir> <extra config lines...>
  local d="$1"; shift
  mkdir -p "$d"
  {
    echo "SYNC_VAULT_NAME=\"Test Vault\""
    echo "SYNC_VAULT_PATH=\"$TMP/vault\""
    echo "SYNC_USER_NAME=\"Jane Doe\""
    echo "SYNC_STATE_DIR=\"$TMP/state\""
    echo "SYNC_LOG_FILE=\"$TMP/sync.log\""
    for l in "$@"; do echo "$l"; done
  } > "$d/config.env"
}

# 3a. Minimal config: defaults only.
make_config "$TMP/cfgA"
MNS_CONFIG_DIR="$TMP/cfgA" "$PKG/bin/render-templates.sh" --out "$TMP/outA" >/dev/null
for f in "filing-rules.md" "com.meeting-notes-sync.plist" "Transcripts to paste.base"; do
  check "rendered: $f" test -f "$TMP/outA/$f"
done
expect_empty "no leftover {{placeholders}}" "$(grep -r -n '{{' "$TMP/outA" || true)"
check "plist is valid" plutil -lint "$TMP/outA/com.meeting-notes-sync.plist"
if command -v ruby >/dev/null 2>&1; then
  check "base is valid YAML" ruby -ryaml -e 'YAML.load_file(ARGV[0])' "$TMP/outA/Transcripts to paste.base"
fi
check "defaults: no Linear step in rules"       has "$TMP/outA/filing-rules.md" "Linear is not connected"
check "defaults: 1:1s described as rare"        has "$TMP/outA/filing-rules.md" "comparatively rare"
check "defaults: base has no expiry"            hasnt "$TMP/outA/Transcripts to paste.base" "Expired"

# 3b. Every setting changes the output.
make_config "$TMP/cfgB" 'SYNC_ONE_ON_ONE_PEOPLE="Alex Smith, Sam Lee"' 'SYNC_USE_LINEAR=1' \
  'SYNC_TRANSCRIPT_RETENTION_DAYS=7' 'SYNC_NOTES_DIR="Notes/Meetings"' 'SYNC_POLL_MINUTES=15' 'SYNC_LAUNCHD_LABEL="com.example.sync"'
MNS_CONFIG_DIR="$TMP/cfgB" "$PKG/bin/render-templates.sh" --out "$TMP/outB" >/dev/null
check "people: named in the rules"              has "$TMP/outB/filing-rules.md" "mostly with Alex Smith, Sam Lee"
check "linear: step enabled"                    has "$TMP/outB/filing-rules.md" "LINEAR HINT"
check "folders: custom notes dir used"          has "$TMP/outB/filing-rules.md" "Notes/Meetings/Projects"
check "retention: base has Expired state"       has "$TMP/outB/Transcripts to paste.base" "Expired"
check "schedule: 15 minutes = 900 seconds"      has "$TMP/outB/com.example.sync.plist" "<integer>900</integer>"
check "label: custom launchd label"             has "$TMP/outB/com.example.sync.plist" "com.example.sync"
expect_empty "no leftover placeholders (custom config)" "$(grep -r -n '{{' "$TMP/outB" || true)"

# 3c. A bad value is rejected, not ignored.
make_config "$TMP/cfgC" 'SYNC_TRANSCRIPT_MODE="sometimes"'
check "bad SYNC_TRANSCRIPT_MODE is rejected"    bash -c "! MNS_CONFIG_DIR='$TMP/cfgC' '$PKG/bin/render-templates.sh' --out '$TMP/outC'"

echo "== 4. the prompt the sync sends"
cp "$TMP/outB/filing-rules.md" "$TMP/cfgB/filing-rules.md"
printf 'Always file client calls under Clients.\n' > "$TMP/cfgB/extra-instructions.md"
MNS_CONFIG_DIR="$TMP/cfgB" "$PKG/bin/sync.sh" --force >/dev/null 2>&1 || true
check "prompt was produced"                     test -s "$TMP/prompt.txt"
check "prompt: user's name"                     has "$TMP/prompt.txt" "Jane Doe"
check "prompt: vault name"                      has "$TMP/prompt.txt" "obsidian vault=Test Vault"
check "prompt: custom notes folder"             has "$TMP/prompt.txt" "Notes/Meetings"
check "prompt: extra instructions included"     has "$TMP/prompt.txt" "client calls under Clients"
check "prompt: filing rules included"           has "$TMP/prompt.txt" "ONE ON ONE"
check "prompt: quoting rule tells how to escape \$" has "$TMP/prompt.txt" 'a dollar sign
as \$, and a backtick as \`'
check "prompt: quoting rule forbids single quotes"  has "$TMP/prompt.txt" "DOUBLE quotes, never"
check "prompt: transcript page step present"    has "$TMP/prompt.txt" "TRANSCRIPT PAGE"
# shellcheck disable=SC2016  # the single quotes are deliberate: we search for the literal text '$SYNC_'
expect_empty "prompt: no unexpanded SYNC_ variables" "$(grep -n -E '\$SYNC_|\$\{SYNC_' "$TMP/prompt.txt" || true)"

make_config "$TMP/cfgD" 'SYNC_TRANSCRIPT_MODE="none"'
cp "$TMP/outA/filing-rules.md" "$TMP/cfgD/filing-rules.md"
rm -rf "$TMP/state/lock"
MNS_CONFIG_DIR="$TMP/cfgD" "$PKG/bin/sync.sh" --force >/dev/null 2>&1 || true
check "transcripts off: page step removed"      has "$TMP/prompt.txt" "Transcript pages are turned off"
check "transcripts off: no extra block"         hasnt "$TMP/prompt.txt" "ADDITIONAL INSTRUCTIONS"

echo "== 5. --dry-run beats --write, in either order"
for args in "--write" "--write --dry-run" "--dry-run --write" "--dry-run"; do
  rm -rf "$TMP/state/lock"; : > "$TMP/prompt.txt"
  # shellcheck disable=SC2086  # $args is deliberately split into separate flags
  MNS_CONFIG_DIR="$TMP/cfgB" "$PKG/bin/sync.sh" --force $args >/dev/null 2>&1 || true
  case "$args" in
    "--write") want="MODE: write" ;;
    *)         want="MODE: dry-run" ;;
  esac
  check "sync.sh $args -> $want" has "$TMP/prompt.txt" "$want"
done
check "sync.sh rejects unknown flags"            bash -c "! MNS_CONFIG_DIR='$TMP/cfgB' '$PKG/bin/sync.sh' --bogus >/dev/null 2>&1"
check "backfill rejects unknown flags"           bash -c "! MNS_CONFIG_DIR='$TMP/cfgB' '$PKG/bin/backfill-transcript-stubs.sh' --bogus >/dev/null 2>&1"
check "backfill accepts --apply --dry-run"       bash -c "MNS_CONFIG_DIR='$TMP/cfgB' '$PKG/bin/backfill-transcript-stubs.sh' --apply --dry-run 2>&1 | grep -qi 'plan'"

echo "== 5a. success decides whether last_run moves"
LR="$TMP/state/last_run"
rm -rf "$TMP/state/lock"; rm -f "$LR"
FAKE_OUTPUT='CREATED x.md\nSYNC_OK\n' MNS_CONFIG_DIR="$TMP/cfgB" "$PKG/bin/sync.sh" --force --write >/dev/null 2>&1 || true
check "SYNC_OK advances last_run"                test -s "$LR"
echo "2020-01-01T00:00:00Z" > "$LR"; rm -rf "$TMP/state/lock"
FAKE_OUTPUT='CREATED x.md\nSYNC_FAILED\n' MNS_CONFIG_DIR="$TMP/cfgB" "$PKG/bin/sync.sh" --force --write >/dev/null 2>&1 || true
check "SYNC_FAILED leaves last_run alone"        has "$LR" "2020-01-01T00:00:00Z"
rm -rf "$TMP/state/lock"
FAKE_OUTPUT='SYNC_OK\nSYNC_FAILED\n' MNS_CONFIG_DIR="$TMP/cfgB" "$PKG/bin/sync.sh" --force --write >/dev/null 2>&1 || true
check "OK plus FAILED counts as failed"          has "$LR" "2020-01-01T00:00:00Z"
rm -rf "$TMP/state/lock"
FAKE_OUTPUT='SYNC_OK\nsome trailing commentary\n' MNS_CONFIG_DIR="$TMP/cfgB" "$PKG/bin/sync.sh" --force --write >/dev/null 2>&1 || true
check "trailing commentary after SYNC_OK is fine" hasnt "$LR" "2020-01-01T00:00:00Z"
rm -f "$LR"; rm -rf "$TMP/state/lock"

echo "== 5b. transcript modes"
make_config "$TMP/cfgH" 'SYNC_TRANSCRIPT_MODE="auto"'
cp "$TMP/outA/filing-rules.md" "$TMP/cfgH/filing-rules.md"
rm -rf "$TMP/state/lock"; : > "$TMP/prompt.txt"
MNS_CONFIG_DIR="$TMP/cfgH" "$PKG/bin/sync.sh" --force >/dev/null 2>&1 || true
check "auto: page-filling instructions present"  has "$TMP/prompt.txt" "AUTO MODE"
check "auto: stub fallback still present"        has "$TMP/prompt.txt" "make the normal empty stub"
check "auto: path-first append shape"            has "$TMP/prompt.txt" 'append path="<page path>"'
check "auto: never alter transcript words"       has "$TMP/prompt.txt" "NEVER change the words"
check "auto: page starts as Needs transcript"    has "$TMP/prompt.txt" '"Status: Needs transcript" (NOT Done)'
rm -rf "$TMP/state/lock"; : > "$TMP/prompt.txt"
MNS_CONFIG_DIR="$TMP/cfgB" "$PKG/bin/sync.sh" --force >/dev/null 2>&1 || true
check "stub: no auto-fill instructions"          hasnt "$TMP/prompt.txt" "AUTO MODE"

echo "== 6. adapters"
rm -rf "$TMP/state/lock"; : > "$TMP/prompt.txt"
MNS_CONFIG_DIR="$TMP/cfgB" "$PKG/bin/sync.sh" --force --write >/dev/null 2>&1 || true
check "granola adapter: tools passed to claude"   has "$TMP/prompt.txt.tools" "mcp__claude_ai_Granola__get_meetings"
check "write mode: create is allowed"              has "$TMP/prompt.txt.tools" "create *"
check "write mode: append is allowed"              has "$TMP/prompt.txt.tools" "append *"
rm -rf "$TMP/state/lock"; rm -f "$TMP/prompt.txt.tools"
MNS_CONFIG_DIR="$TMP/cfgB" "$PKG/bin/sync.sh" --force --dry-run >/dev/null 2>&1 || true
check "dry-run mode: tools were passed at all"     test -s "$TMP/prompt.txt.tools"
check "dry-run mode: no write tools"               hasnt "$TMP/prompt.txt.tools" "create"

# The after-run check: a run that touches a file outside the notes/transcripts folders is reported.
mkdir -p "$TMP/vault/Notes/Meetings"
: > "$TMP/sync.log"
rm -rf "$TMP/state/lock"
FAKE_STRAY="$TMP/vault/stray.md" MNS_CONFIG_DIR="$TMP/cfgB" "$PKG/bin/sync.sh" --force --write >/dev/null 2>&1 || true
check "stray write outside folders is reported"    has "$TMP/sync.log" "NOTICE: files outside"
check "...and names the stray file"                has "$TMP/sync.log" "stray.md"
rm -f "$TMP/vault/stray.md"; : > "$TMP/sync.log"; rm -rf "$TMP/state/lock"
FAKE_STRAY="$TMP/vault/Notes/Meetings/ok.md" MNS_CONFIG_DIR="$TMP/cfgB" "$PKG/bin/sync.sh" --force --write >/dev/null 2>&1 || true
check "write inside the notes folder is not flagged" hasnt "$TMP/sync.log" "NOTICE"
rm -f "$TMP/vault/Notes/Meetings/ok.md"
# Plugin code/snippets inside .obsidian are reported; Obsidian's own bookkeeping is not.
mkdir -p "$TMP/vault/.obsidian/plugins/x" "$TMP/vault/.obsidian/snippets"
: > "$TMP/sync.log"; rm -rf "$TMP/state/lock"
FAKE_STRAY="$TMP/vault/.obsidian/plugins/x/main.js" MNS_CONFIG_DIR="$TMP/cfgB" "$PKG/bin/sync.sh" --force --write >/dev/null 2>&1 || true
check "plugin code change under .obsidian is reported" has "$TMP/sync.log" "main.js"
: > "$TMP/sync.log"; rm -rf "$TMP/state/lock"
FAKE_STRAY="$TMP/vault/.obsidian/workspace.json" MNS_CONFIG_DIR="$TMP/cfgB" "$PKG/bin/sync.sh" --force --write >/dev/null 2>&1 || true
check "Obsidian's own workspace.json is not flagged"  hasnt "$TMP/sync.log" "NOTICE"
rm -rf "$TMP/vault/.obsidian"
check "overwrite and ../ are denied"               has "$TMP/prompt.txt.denied" 'overwrite'
check "../ is denied"                              has "$TMP/prompt.txt.denied" '../'
check ".obsidian is denied"                        has "$TMP/prompt.txt.denied" '.obsidian'
check "prompt: new notes use source_id"           has "$TMP/prompt.txt" "source_id:"
check "prompt: new notes record the source name"  has "$TMP/prompt.txt" "source: granola"
check "prompt: legacy granola_id still honoured"  has "$TMP/prompt.txt" "or as granola_id"
check "prompt: adapter list text is included"     has "$TMP/prompt.txt" "FIND MEETINGS (Granola)"
check "prompt: updated_after placeholder filled"  has "$TMP/prompt.txt" 'updated_after="20'
check "prompt: skips meetings filed from another source" has "$TMP/prompt.txt" "from a DIFFERENT note taker"
expect_empty "prompt: no raw {{placeholders}}"    "$(grep -n '{{' "$TMP/prompt.txt" || true)"

# A user's own adapter wins, and a write-capable tool is refused.
mkdir -p "$TMP/cfgE/sources/demo"
make_config "$TMP/cfgE" 'SYNC_SOURCE="demo"'
cp "$TMP/outA/filing-rules.md" "$TMP/cfgE/filing-rules.md"
printf 'ADAPTER_LABEL="Demo"\nADAPTER_TOOLS="mcp__demo__list_notes,mcp__demo__get_note"\n' > "$TMP/cfgE/sources/demo/adapter.env"
printf 'List demo notes since {{UPDATED_AFTER}}.\n' > "$TMP/cfgE/sources/demo/list.md"
printf 'Read one demo note.\n' > "$TMP/cfgE/sources/demo/read.md"
rm -rf "$TMP/state/lock"; : > "$TMP/prompt.txt"
MNS_CONFIG_DIR="$TMP/cfgE" "$PKG/bin/sync.sh" --force >/dev/null 2>&1 || true
check "custom adapter: its text is used"          has "$TMP/prompt.txt" "List demo notes since 20"
check "custom adapter: label shown"               has "$TMP/prompt.txt" "FIND MEETINGS (Demo)"

printf 'ADAPTER_LABEL="Demo"\nADAPTER_TOOLS="mcp__demo__list_notes,mcp__demo__delete_note"\n' > "$TMP/cfgE/sources/demo/adapter.env"
check "adapter with a delete tool is refused"     bash -c "! MNS_CONFIG_DIR='$TMP/cfgE' '$PKG/bin/sync.sh' --force >/dev/null 2>&1"
printf 'ADAPTER_LABEL="Demo"\nADAPTER_TOOLS="Bash(rm *)"\n' > "$TMP/cfgE/sources/demo/adapter.env"
check "adapter with a Bash tool is refused"       bash -c "! MNS_CONFIG_DIR='$TMP/cfgE' '$PKG/bin/sync.sh' --force >/dev/null 2>&1"
printf 'List {{TYPO}}\n' > "$TMP/cfgE/sources/demo/list.md"
printf 'ADAPTER_LABEL="Demo"\nADAPTER_TOOLS="mcp__demo__list_notes"\n' > "$TMP/cfgE/sources/demo/adapter.env"
check "unknown {{placeholder}} in adapter is refused" bash -c "! MNS_CONFIG_DIR='$TMP/cfgE' '$PKG/bin/sync.sh' --force >/dev/null 2>&1"
make_config "$TMP/cfgF" 'SYNC_SOURCE="../etc"'
check "path-like SYNC_SOURCE is refused"          bash -c "! MNS_CONFIG_DIR='$TMP/cfgF' '$PKG/bin/sync.sh' --force >/dev/null 2>&1"
make_config "$TMP/cfgG" 'SYNC_SOURCE="nonesuch"'
check "unknown adapter is refused"                bash -c "! MNS_CONFIG_DIR='$TMP/cfgG' '$PKG/bin/sync.sh' --force >/dev/null 2>&1"

for f in sync apply-refile backfill-transcript-stubs render-templates schedule propose-refile; do
  check "help works with no config: $f"            bash -c "env -i PATH='$PATH' HOME='$TMP/nohome' bash '$PKG/bin/$f.sh' -h | grep -q 'bin/'"
done

echo "== 6b. apply-refile refuses unsafe paths"
make_config "$TMP/cfgR"
mkdir -p "$TMP/vault/Meetings/Meeting notes"
printf -- '---\nDate: 2026-01-01\n---\nhand written\n' > "$TMP/vault/Meetings/Meeting notes/a.md"
cat > "$TMP/proposal.txt" <<'EOP'
MOVE | Meetings/Meeting notes/a.md | Meetings/Meeting notes/../../escape.md | Team meeting | -
MOVE | Meetings/Meeting notes/a.md | .obsidian/plugins/x.md | Team meeting | -
MOVE | Meetings/Meeting notes/a.md | Meetings/Meeting notes/.hidden/x.md | Team meeting | -
MOVE | /etc/hosts | Meetings/Meeting notes/Team meetings/x.md | Team meeting | -
MOVE | Meetings/Meeting notes/a.md | Meetings/Meeting notes/Team meetings/a.txt | Team meeting | -
MOVE | Meetings/Meeting notes/a.md | Meetings/Meeting notes/Team meetings/a.md | Team meeting | -
EOP
REFILE_OUT="$(MNS_CONFIG_DIR="$TMP/cfgR" "$PKG/bin/apply-refile.sh" "$TMP/proposal.txt" 2>&1 || true)"
check "refile: 5 unsafe lines rejected"          bash -c "[ \$(printf '%s\n' '$REFILE_OUT' | grep -c 'unsafe path') -eq 5 ]"
check "refile: the legitimate move is planned"   bash -c "printf '%s\n' '$REFILE_OUT' | grep -q 'Team meetings/a.md'"
check "refile: nothing was written outside"      test ! -e "$TMP/escape.md"

echo "== 6c. release tooling"
check "VERSION is MAJOR.MINOR.PATCH"             bash -c "tr -d '[:space:]' < '$PKG/VERSION' | grep -Eq '^[0-9]+\\.[0-9]+\\.[0-9]+\$'"
check "release.sh: no version is refused"        bash -c "! '$PKG/bin/release.sh' >/dev/null 2>&1"
check "release.sh: bad version is refused"       bash -c "! '$PKG/bin/release.sh' 1.0 >/dev/null 2>&1"
check "release.sh: unknown flag is refused"      bash -c "! '$PKG/bin/release.sh' 1.0.1 --bogus >/dev/null 2>&1"
check "release.sh -h works"                      bash -c "'$PKG/bin/release.sh' -h | grep -q 'bin/release.sh'"
for w in ci release; do
  check "workflow $w.yml exists"                 test -s "$PKG/.github/workflows/$w.yml"
done
check "release workflow checks tag vs VERSION"   has "$PKG/.github/workflows/release.yml" "does not match VERSION"
check "release workflow requires tag on main"    has "$PKG/.github/workflows/release.yml" "Tag is not on main"

echo "== 7. schedule helper (fake launchctl, fake HOME)"
cat > "$TMP/fakebin/launchctl" <<'EOF2'
#!/bin/sh
# Records what it was asked to do. "print" reports loaded only if a marker file exists.
echo "$*" >> "$FAKE_LAUNCHCTL_LOG"
case "$1" in
  print) [ -f "$FAKE_LAUNCHCTL_LOG.loaded" ] || exit 1 ;;
  bootstrap) : > "$FAKE_LAUNCHCTL_LOG.loaded" ;;
  bootout) rm -f "$FAKE_LAUNCHCTL_LOG.loaded" ;;
esac
EOF2
chmod +x "$TMP/fakebin/launchctl"
export FAKE_LAUNCHCTL_LOG="$TMP/launchctl.log"; : > "$FAKE_LAUNCHCTL_LOG"
mkdir -p "$TMP/home"
make_config "$TMP/cfgS" 'SYNC_LAUNCHD_LABEL="com.example.test"'
cp "$TMP/outA/filing-rules.md" "$TMP/cfgS/filing-rules.md"
sched() { HOME="$TMP/home" MNS_CONFIG_DIR="$TMP/cfgS" "$PKG/bin/schedule.sh" "$@"; }

sched enable --dry-run >/dev/null 2>&1
check "enable --dry-run installs nothing"        test ! -e "$TMP/home/Library/LaunchAgents/com.example.test.plist"
check "enable --dry-run runs no launchctl"       test ! -s "$FAKE_LAUNCHCTL_LOG"
sched enable >/dev/null 2>&1
check "enable installs the job file"             test -f "$TMP/home/Library/LaunchAgents/com.example.test.plist"
check "enable bootstraps its own label only"     has "$FAKE_LAUNCHCTL_LOG" "bootstrap gui/"
check "installed job file is valid"              plutil -lint "$TMP/home/Library/LaunchAgents/com.example.test.plist"
sched pause >/dev/null 2>&1
check "pause boots the job out"                  has "$FAKE_LAUNCHCTL_LOG" "bootout gui/"
check "pause keeps the job file"                 test -f "$TMP/home/Library/LaunchAgents/com.example.test.plist"
sched resume >/dev/null 2>&1
check "status says ON after resume"              bash -c "HOME='$TMP/home' MNS_CONFIG_DIR='$TMP/cfgS' '$PKG/bin/schedule.sh' status | grep -q 'Schedule: ON'"
sched uninstall >/dev/null 2>&1
check "uninstall removes the job file"           test ! -e "$TMP/home/Library/LaunchAgents/com.example.test.plist"
check "uninstall keeps the config"               test -f "$TMP/cfgS/config.env"
check "unknown action is refused"                bash -c "! HOME='$TMP/home' MNS_CONFIG_DIR='$TMP/cfgS' '$PKG/bin/schedule.sh' bogus >/dev/null 2>&1"

echo
echo "passed: $pass   failed: $fail"
[ "$fail" -eq 0 ]
