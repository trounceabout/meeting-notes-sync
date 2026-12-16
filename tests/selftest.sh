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
for f in "$PKG"/bin/*.sh "$PKG"/lib/*.sh "$PKG"/tests/selftest.sh; do
  check "bash -n $(basename "$f")" bash -n "$f"
done
for f in "$PKG"/bin/*.pl "$PKG"/lib/*.pl "$PKG"/sources/*/transcript.pl; do
  check "perl -c $(basename "$f")" perl -c "$f"
done
if command -v shellcheck >/dev/null 2>&1; then
  check "shellcheck (all scripts)" bash -c "cd '$PKG' && shellcheck bin/*.sh lib/*.sh tests/selftest.sh"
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
    echo "SYNC_VAULT_BACKEND=\"obsidian\""   # most tests exercise the CLI backend; later lines override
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
check "prompt: size rule (commands over ~9000 chars are refused)" has "$TMP/prompt.txt" "Keep EVERY vault command under 6000 characters"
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
# Auto mode needs an adapter that can hand over a transcript document (gemini); granola cannot.
make_config "$TMP/cfgH" 'SYNC_TRANSCRIPT_MODE="auto"' 'SYNC_SOURCE="gemini"'
cp "$TMP/outA/filing-rules.md" "$TMP/cfgH/filing-rules.md"
rm -rf "$TMP/state/lock"; : > "$TMP/prompt.txt"
MNS_CONFIG_DIR="$TMP/cfgH" "$PKG/bin/sync.sh" --force --write >/dev/null 2>&1 || true
check "auto: script-written instructions present" has "$TMP/prompt.txt" "AUTO MODE"
check "auto: stub is still made first"            has "$TMP/prompt.txt" "make the normal stub page"
check "auto: model reports the page by a TRANSCRIPT line" has "$TMP/prompt.txt" "TRANSCRIPT <page path> <source id>"
check "auto: model told never to type the transcript" has "$TMP/prompt.txt" "do NOT copy, type or"
check "auto: no chunked append any more"          hasnt "$TMP/prompt.txt" "one call per ~3000 characters"
check "auto: page starts as Needs transcript"     has "$TMP/prompt.txt" "Status: Needs transcript"
rm -rf "$TMP/state/lock"; : > "$TMP/prompt.txt"
MNS_CONFIG_DIR="$TMP/cfgH" "$PKG/bin/sync.sh" --force >/dev/null 2>&1 || true
check "auto: a dry run gets no TRANSCRIPT lines"  hasnt "$TMP/prompt.txt" "AUTO MODE"
make_config "$TMP/cfgG" 'SYNC_TRANSCRIPT_MODE="auto"'
cp "$TMP/outA/filing-rules.md" "$TMP/cfgG/filing-rules.md"
rm -rf "$TMP/state/lock"; : > "$TMP/prompt.txt"
MNS_CONFIG_DIR="$TMP/cfgG" "$PKG/bin/sync.sh" --force --write >/dev/null 2>&1 || true
check "auto + adapter without transcripts = stub" hasnt "$TMP/prompt.txt" "AUTO MODE"
rm -rf "$TMP/state/lock"; : > "$TMP/prompt.txt"
MNS_CONFIG_DIR="$TMP/cfgB" "$PKG/bin/sync.sh" --force >/dev/null 2>&1 || true
check "stub: no auto-fill instructions"          hasnt "$TMP/prompt.txt" "AUTO MODE"

echo "== 5c. script-written transcripts"
# The Gemini extractor, on a made-up document in the shape the Drive connector returns.
DOC="$TMP/doc.txt"
# shellcheck disable=SC2016  # the $ and backtick in the sample text are meant literally
printf '%s\n' \
  '# **Quick notes**  ' '' 'Some quick notes.' '' \
  '# **Full notes***' '' '### **Summary**' '' 'A summary.' '' \
  '# **Transcript***  ' '*' '' ' Dec 15, 2026' '' '## **Test meeting - Transcript**' '' '### **00:00:03**' '' '  ' '' \
  '**Ann Example:** Hello there.' '' \
  '**Bob Sample:** Oh s\*\*\*. Okay, yes: "quoted", $5 and `tick`.' '' \
  '### **00:00:55**' '' '**Ann Example:** Second block.' '' '  ' '  ' '' \
  '### **Transcription ended after 00:01:10**' '' '  ' '*This editable transcript was computer generated and might contain errors.*' > "$DOC"
# shellcheck disable=SC2016
printf '%s\n' 'Ann Example: Hello there.' 'Bob Sample: Oh s\*\*\*. Okay, yes: "quoted", $5 and `tick`.' '' 'Ann Example: Second block.' > "$TMP/expected-tr.txt"
perl "$PKG/sources/gemini/transcript.pl" < "$DOC" > "$TMP/got-tr.txt"
check "extractor: exact words, no headings or footer" cmp "$TMP/expected-tr.txt" "$TMP/got-tr.txt"
printf '# **Quick notes**\n\nOnly notes here.\n' | perl "$PKG/sources/gemini/transcript.pl" > "$TMP/none-tr.txt"
check "extractor: no Transcript tab = nothing"       test ! -s "$TMP/none-tr.txt"

# A fake `claude` that behaves like the recording run: writes the stub page, then emits stream-json
# whose Drive result is either inline or parked in a file (the way Claude Code parks big results).
mkdir -p "$TMP/fakebin2"
cat > "$TMP/fakebin2/claude" <<'EOF'
#!/bin/sh
SID=11111111-2222-3333-4444-555555555555
PERSIST_DIR="$HOME/.claude/projects/-fake/$SID/tool-results"
mkdir -p "$(dirname "$FAKE_VAULT/$FAKE_PAGE")"
printf '%b' "$FAKE_PAGE_TEXT" > "$FAKE_VAULT/$FAKE_PAGE"
export FAKE_SID="$SID" PERSIST_DIR
perl -MJSON::PP -e '
  local $/; open my $f, "<", $ENV{FAKE_DOCFILE} or die; my $doc = <$f>;
  my $j = JSON::PP->new->utf8;
  my $wrapped = $j->encode({fileContent => $doc});
  my $content = $wrapped;
  if ($ENV{FAKE_PERSIST}) {
    system("mkdir", "-p", $ENV{PERSIST_DIR});
    my $p = "$ENV{PERSIST_DIR}/toolu_FAKE1.txt";
    open my $o, ">", $p or die; print $o $wrapped; close $o;
    open my $s, ">", "$ENV{HOME}/.claude/projects/-fake/$ENV{FAKE_SID}.jsonl" or die; print $s "{}\n"; close $s;
    $content = "<persisted-output>\nOutput too large. Full output saved to: $p\n\nPreview (first 2KB):\n" . substr($wrapped, 0, 100);
  }
  my @ev = (
    {type=>"system", subtype=>"init", session_id=>$ENV{FAKE_SID}},
    {type=>"assistant", message=>{content=>[{type=>"tool_use", id=>"toolu_X1", name=>"mcp__claude_ai_Google_Drive__read_file_content", input=>{fileId=>$ENV{FAKE_ID}}}]}},
    {type=>"user", message=>{content=>[{type=>"tool_result", tool_use_id=>"toolu_X1", content=>$content}]}},
    {type=>"result", subtype=>"success", result=>$ENV{FAKE_RESULT}},
  );
  print $j->encode($_), "\n" for @ev;
'
EOF
chmod +x "$TMP/fakebin2/claude"
STUB='---\nDate: 2026-12-15\nType:\n  - Transcript\nMeeting: "[[Test meeting]]"\nStatus: Needs transcript\n---\n> [!todo] Paste the transcript here\n> Transcripts cannot be exported automatically.\n\n'
PAGE="Meetings/Transcripts/Test meeting - Transcript.md"
make_config "$TMP/cfgT" 'SYNC_TRANSCRIPT_MODE="auto"' 'SYNC_SOURCE="gemini"'
cp "$TMP/outA/filing-rules.md" "$TMP/cfgT/filing-rules.md"
run_auto() {   # run_auto <persist 0|1> <page text> <TRANSCRIPT line>; leaves the vault page and log to inspect
  rm -rf "$TMP/state/lock" "$TMP/vault/Meetings" "$TMP/home2"; mkdir -p "$TMP/home2"; : > "$TMP/sync.log"
  PATH="$TMP/fakebin2:$PATH" HOME="$TMP/home2" MNS_CONFIG_DIR="$TMP/cfgT" FAKE_VAULT="$TMP/vault" FAKE_PAGE="$PAGE" \
    FAKE_PAGE_TEXT="$2" FAKE_DOCFILE="$DOC" FAKE_ID="DOCID123456" FAKE_PERSIST="$1" \
    FAKE_RESULT="$(printf 'CREATED x.md\n%s\nSYNC_OK' "$3")" "$PKG/bin/sync.sh" --force --write >/dev/null 2>&1 || true
}
body_after_frontmatter() { awk 'f{print} /^---$/{n++; if(n==2)f=1}' "$1"; }

for persist in 0 1; do
  run_auto "$persist" "$STUB" "TRANSCRIPT $PAGE DOCID123456"
  P="$TMP/vault/$PAGE"
  check "persist=$persist: transcript is word-for-word the extraction" bash -c "$(declare -f body_after_frontmatter); body_after_frontmatter '$P' | cmp - '$TMP/expected-tr.txt'"
  check "persist=$persist: status flipped to Done"       has "$P" "Status: Done"
  check "persist=$persist: no Needs transcript left"     hasnt "$P" "Needs transcript"
  check "persist=$persist: paste box removed"            hasnt "$P" "Paste the transcript here"
  check "persist=$persist: frontmatter kept"             has "$P" 'Meeting: "[[Test meeting]]"'
  check "persist=$persist: log says written"             has "$TMP/sync.log" "TRANSCRIPT_WRITTEN"
  check "persist=$persist: last_run advanced"            test -s "$TMP/state/last_run"
  rm -f "$TMP/state/last_run"
  expect_empty "persist=$persist: Claude's copy of the transcript is deleted" "$(find "$TMP/home2/.claude" -type f 2>/dev/null)"
  expect_empty "persist=$persist: no temp files left"    "$(find "$TMP/state" -name 'stream.*' -o -name 'docs.*' -o -name 'persisted.*' 2>/dev/null; find "$TMP/vault/Meetings" -name '.mns-tmp*' 2>/dev/null)"
done

# Cleanup must only remove what this run made.
run_auto 1 "$STUB" "TRANSCRIPT $PAGE DOCID123456"   # (creates $TMP/home2 fresh, so plant the decoy first below)
mkdir -p "$TMP/home2/.claude/projects/-fake/99999999-8888-7777-6666-555555555555/tool-results"
echo keep > "$TMP/home2/.claude/projects/-fake/99999999-8888-7777-6666-555555555555/tool-results/toolu_OTHER.txt"
rm -rf "$TMP/state/lock" "$TMP/vault/Meetings"
PATH="$TMP/fakebin2:$PATH" HOME="$TMP/home2" MNS_CONFIG_DIR="$TMP/cfgT" FAKE_VAULT="$TMP/vault" FAKE_PAGE="$PAGE" FAKE_PAGE_TEXT="$STUB" \
  FAKE_DOCFILE="$DOC" FAKE_ID="DOCID123456" FAKE_PERSIST=1 FAKE_RESULT="$(printf 'TRANSCRIPT %s DOCID123456\nSYNC_OK' "$PAGE")" "$PKG/bin/sync.sh" --force --write >/dev/null 2>&1 || true
check "cleanup leaves other sessions alone"        test -f "$TMP/home2/.claude/projects/-fake/99999999-8888-7777-6666-555555555555/tool-results/toolu_OTHER.txt"
check "cleanup removes this run's session folder"  test ! -e "$TMP/home2/.claude/projects/-fake/11111111-2222-3333-4444-555555555555"
rm -f "$TMP/state/last_run"

# Safety: pages the script must refuse to touch.
run_auto 0 "$STUB" "TRANSCRIPT Meetings/Notes/x.md DOCID123456"
check "refuses a page outside the transcripts folder" has "$TMP/sync.log" "outside Meetings/Transcripts"
run_auto 0 "$STUB" "TRANSCRIPT Meetings/Transcripts/../Notes/x.md DOCID123456"
check "refuses dot segments in the page path"        has "$TMP/sync.log" "dot segments"
USERPAGE="${STUB}Something I pasted myself.\n"
run_auto 0 "$USERPAGE" "TRANSCRIPT $PAGE DOCID123456"
check "refuses a page the user has already edited"   has "$TMP/sync.log" "not an untouched"
check "the edited page is left exactly as it was"    has "$TMP/vault/$PAGE" "Something I pasted myself."
check "the edited page keeps Needs transcript"       has "$TMP/vault/$PAGE" "Status: Needs transcript"
run_auto 0 "$STUB" "TRANSCRIPT $PAGE OTHERDOC9999"
check "no saved result for that id = stays a stub"   has "$TMP/vault/$PAGE" "Needs transcript"
printf '# **Quick notes**\n\nno transcript here\n' > "$TMP/doc-none.txt"
SAVE_DOC="$DOC"; DOC="$TMP/doc-none.txt"
run_auto 0 "$STUB" "TRANSCRIPT $PAGE DOCID123456"
DOC="$SAVE_DOC"
check "doc without transcript = stub stays"          has "$TMP/vault/$PAGE" "Needs transcript"
check "doc without transcript = warning logged"      has "$TMP/sync.log" "has no transcript"
rm -f "$TMP/state/last_run"; rm -rf "$TMP/vault/Meetings" "$TMP/home2"

echo "== 5d. file-based vault backend (no Obsidian app, no window)"
make_config "$TMP/cfgF" 'SYNC_VAULT_BACKEND="files"'
cp "$TMP/outA/filing-rules.md" "$TMP/cfgF/filing-rules.md"
rm -rf "$TMP/state/lock"; : > "$TMP/prompt.txt"
MNS_CONFIG_DIR="$TMP/cfgF" "$PKG/bin/sync.sh" --force --write >/dev/null 2>&1 || true
check "files: prompt calls vault.pl"             has "$TMP/prompt.txt" "$PKG/bin/vault.pl create"
check "files: prompt never mentions the CLI"     hasnt "$TMP/prompt.txt" "obsidian vault="
check "files: only vault.pl commands allowed"    has "$TMP/prompt.txt.tools" "Bash($PKG/bin/vault.pl create *)"
check "files: no obsidian tool allowed"          hasnt "$TMP/prompt.txt.tools" "Bash(obsidian"
rm -rf "$TMP/state/lock"; : > "$TMP/prompt.txt"
cat > "$TMP/fakebin/obsidian" <<'EOF'
#!/bin/sh
echo "obsidian was called" >> "$FAKE_OBSIDIAN_LOG"
exit 1
EOF
FAKE_OBSIDIAN_LOG="$TMP/obsidian-called" MNS_CONFIG_DIR="$TMP/cfgF" "$PKG/bin/sync.sh" --force >/dev/null 2>&1 || true
check "files: the Obsidian CLI is never started"  test ! -e "$TMP/obsidian-called"
check "files: sync still runs with Obsidian closed" has "$TMP/prompt.txt" "MODE: dry-run"
printf '#!/bin/sh\necho "1.0.0 (fake)"\n' > "$TMP/fakebin/obsidian"
# A filing-rules.md rendered by an older version still names the CLI; the files backend must rewrite it.
cp "$TMP/cfgF/filing-rules.md" "$TMP/cfgF/filing-rules.md.keep"
printf '%s\n' 'a) REUSE: list folders with' '   obsidian vault=Test Vault files folder="Meetings/Projects"' >> "$TMP/cfgF/filing-rules.md"
rm -rf "$TMP/state/lock"; : > "$TMP/prompt.txt"
MNS_CONFIG_DIR="$TMP/cfgF" "$PKG/bin/sync.sh" --force >/dev/null 2>&1 || true
check "files: old rules file is adapted to vault.pl" has "$TMP/prompt.txt" "$PKG/bin/vault.pl files folder=\"Meetings/Projects\""
check "files: old rules file leaves no CLI mention"  hasnt "$TMP/prompt.txt" "obsidian vault="
mv "$TMP/cfgF/filing-rules.md.keep" "$TMP/cfgF/filing-rules.md"
make_config "$TMP/cfgSl" 'SYNC_NOTES_DIR="Meetings/Notes/"'
check "trailing slash in a folder setting is refused" bash -c "! MNS_CONFIG_DIR='$TMP/cfgSl' '$PKG/bin/sync.sh' --force >/dev/null 2>&1"
make_config "$TMP/cfgCo" 'SYNC_NOTES_DIR="Meetings: Notes"'
check "colon in a folder setting is refused"          bash -c "! MNS_CONFIG_DIR='$TMP/cfgCo' '$PKG/bin/sync.sh' --force >/dev/null 2>&1"
# schedule setup must not demand the Obsidian CLI when the files backend is used
mkdir -p "$TMP/nocli"; ln -s "$TMP/fakebin/claude" "$TMP/nocli/claude"
check "files backend: templates render without the obsidian command" bash -c "PATH='$TMP/nocli:/usr/bin:/bin' MNS_CONFIG_DIR='$TMP/cfgF' '$PKG/bin/render-templates.sh' --out '$TMP/outF' >/dev/null 2>&1"
check "obsidian backend: still needs the obsidian command"          bash -c "! PATH='$TMP/nocli:/usr/bin:/bin' MNS_CONFIG_DIR='$TMP/cfgB' '$PKG/bin/render-templates.sh' --out '$TMP/outF2' >/dev/null 2>&1"
make_config "$TMP/cfgBad" 'SYNC_VAULT_BACKEND="bogus"'
check "bad backend name is refused"              bash -c "! MNS_CONFIG_DIR='$TMP/cfgBad' '$PKG/bin/sync.sh' --force >/dev/null 2>&1"

# vault.pl itself, on a throwaway vault. Expected bytes were measured against the real Obsidian CLI.
VT="$TMP/vt"; mkdir -p "$VT/Notes" "$VT/Other" "$VT/.obsidian"; echo '{}' > "$VT/.obsidian/app.json"
V() { MNS_VAULT_ROOT="$VT" MNS_VAULT_WRITE_DIRS="Notes" "$PKG/bin/vault.pl" "$@"; }
V create path="Notes/Sub Dir/One.md" content='---\nDate: 2026-01-02\nType:\n  - Standup\n---\nHello\tTab' >/dev/null
printf -- '---\nDate: 2026-01-02\nType:\n  - Standup\n---\nHello\tTab' > "$TMP/exp1"
check "create: same bytes as the Obsidian CLI (\\n and \\t expanded)" cmp "$VT/Notes/Sub Dir/One.md" "$TMP/exp1"
check "create: an existing note is an error, not a copy"  bash -c "! MNS_VAULT_ROOT='$VT' MNS_VAULT_WRITE_DIRS=Notes '$PKG/bin/vault.pl' create path='Notes/Sub Dir/One.md' content=x | grep -q Created"
check "create: the existing note is untouched"           cmp "$VT/Notes/Sub Dir/One.md" "$TMP/exp1"
V append path="Notes/Sub Dir/One.md" content='\nsecond' >/dev/null
V append path="Notes/Sub Dir/One.md" content='+tail' inline >/dev/null
printf -- '---\nDate: 2026-01-02\nType:\n  - Standup\n---\nHello\tTab\n\nsecond+tail' > "$TMP/exp2"
check "append: newline first, none with inline"          cmp "$VT/Notes/Sub Dir/One.md" "$TMP/exp2"
V property:set name=source_id value=abc type=text path="Notes/Sub Dir/One.md" >/dev/null
V property:set name=Type value='1:1,Team meeting' type=list path="Notes/Sub Dir/One.md" >/dev/null
V property:set name=Transcript value='[[X - Transcript]]' type=text path="Notes/Sub Dir/One.md" >/dev/null
V property:set name=Note value='a: b # c' type=text path="Notes/Sub Dir/One.md" >/dev/null
printf -- '---\nDate: 2026-01-02\nType:\n  - 1:1\n  - Team meeting\nsource_id: abc\nTranscript: "[[X - Transcript]]"\nNote: "a: b # c"\n---\nHello\tTab\n\nsecond+tail' > "$TMP/exp3"
check "property:set: replace list, add text, quote like Obsidian" cmp "$VT/Notes/Sub Dir/One.md" "$TMP/exp3"
printf 'plain\n' > "$VT/Notes/Plain.md"; V property:set name=A value=b type=text path=Notes/Plain.md >/dev/null
printf -- '---\nA: b\n---\nplain\n' > "$TMP/exp4"
check "property:set: adds front matter to a bare note"   cmp "$VT/Notes/Plain.md" "$TMP/exp4"
check "files: trailing slash on a folder is fine"        bash -c "MNS_VAULT_ROOT='$VT' '$PKG/bin/vault.pl' files folder='Notes/Sub Dir/' | grep -q One.md"
V property:set name=hexid value=0x1F type=text path=Notes/Plain.md >/dev/null
check "property:set: hex-looking id is quoted (stays text)" has "$VT/Notes/Plain.md" 'hexid: "0x1F"'
chmod 600 "$VT/Notes/Plain.md"; V property:set name=B value=c type=text path=Notes/Plain.md >/dev/null
check "property:set: keeps the note's permissions"       bash -c "[ \"\$(stat -f %Lp '$VT/Notes/Plain.md')\" = 600 ]"
check "read: prints the note"                            bash -c "[ \"\$(MNS_VAULT_ROOT='$VT' '$PKG/bin/vault.pl' read path=Notes/Plain.md | head -1)\" = '---' ]"
check "files: lists notes, skips dot folders"            bash -c "[ \"\$(MNS_VAULT_ROOT='$VT' '$PKG/bin/vault.pl' files | grep -c obsidian)\" = 0 ]"
check "search: finds by words, any case"                 bash -c "MNS_VAULT_ROOT='$VT' '$PKG/bin/vault.pl' search query='HELLO tab' | grep -q 'Notes/Sub Dir/One.md'"
check "search: says so when nothing matches"             bash -c "MNS_VAULT_ROOT='$VT' '$PKG/bin/vault.pl' search query=zzqq | grep -q 'No matches'"
refused() {   # refused "<description>" <vault.pl args...>: must print Error and change nothing
  local d="$1"; shift
  local out; out="$(V "$@" 2>&1 || true)"
  case "$out" in Error:*) ok "refused: $d" ;; *) bad "refused: $d (got: $out)" ;; esac
}
refused "dot dot path"            create path='Notes/../Other/x.md' content=1
refused "outside the write folders" create path='Other/x.md' content=1
refused "dot folder (.obsidian)"  create path='Notes/.obsidian/x.md' content=1
refused "absolute path"           create path='/tmp/x.md' content=1
refused "non-markdown file"       create path='Notes/x.txt' content=1
refused "overwrite flag"          create path='Notes/y.md' content=1 overwrite
refused "reading .obsidian"       read path='.obsidian/app.json'
refused "property on other folder" property:set name=A value=b path='Other/x.md'
refused "unknown command (move)"  move path='Notes/Plain.md' to='Other/'
refused "append to a missing note" append path='Notes/nope.md' content=x
ln -s "$TMP" "$VT/Notes/lnk"
refused "symlink out of the vault" read path='Notes/lnk/doc.txt'
refused "symlink out (write)"      create path='Notes/lnk/evil.md' content=1
ln -s "$VT/Other" "$VT/Notes/inner"; ln -s "$VT/.obsidian" "$VT/Notes/inner2"
refused "symlink to another vault folder (write)" create path='Notes/inner/evil.md' content=1
refused "symlink to .obsidian (write)"            create path='Notes/inner2/evil.md' content=1
refused "symlink to another vault folder (read)"  read path='Notes/inner/evil.md'
check "nothing written via in-vault symlinks"     test ! -e "$VT/Other/evil.md" -a ! -e "$VT/.obsidian/evil.md"
check "nothing was written through the symlink"          test ! -e "$TMP/evil.md"
check "read-only mode refuses writes"                    bash -c "MNS_VAULT_READONLY=1 MNS_VAULT_ROOT='$VT' MNS_VAULT_WRITE_DIRS=Notes '$PKG/bin/vault.pl' create path=Notes/ro.md content=1 | grep -q Error"
check "read-only mode wrote nothing"                     test ! -e "$VT/Notes/ro.md"
check "Other/ and .obsidian untouched"                   bash -c "[ -z \"\$(ls '$VT/Other')\" ] && [ \"\$(cat '$VT/.obsidian/app.json')\" = '{}' ]"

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
