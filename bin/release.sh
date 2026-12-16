#!/usr/bin/env bash
# bin/release.sh
# For the maintainer: cuts a release. Run it from a clone of the repo, on an up-to-date main.
#
#   bin/release.sh 1.1.0             # pass 1: opens a "Release v1.1.0" PR that bumps VERSION
#   (merge that PR on GitHub)
#   bin/release.sh 1.1.0             # pass 2: tags main as v1.1.0 and pushes the tag
#   bin/release.sh 1.1.0 --dry-run   # print what it WOULD do, change nothing
#
# Why two passes: main is protected (changes arrive through pull requests), so the version bump
# is a PR like any other. Pushing the tag then triggers .github/workflows/release.yml, which re-runs
# the checks, builds the zip + checksum and publishes the GitHub release. Versions look like
# MAJOR.MINOR.PATCH (patch = fixes, minor = new features, major = breaking changes).

set -euo pipefail

VERSION_ARG=""; DRYRUN=0
for arg in "$@"; do
  case "$arg" in
    --dry-run) DRYRUN=1 ;;
    -h|--help) sed -n '2,13p' "$0"; exit 0 ;;
    -*) echo "Unknown option: $arg" >&2; exit 2 ;;
    *) VERSION_ARG="$arg" ;;
  esac
done

die() { echo "ERROR: $*" >&2; exit 1; }
# run <command...>: prints the command; runs it unless --dry-run.
run() { if [ "$DRYRUN" -eq 1 ]; then echo "[dry-run] would run: $*"; else echo "+ $*"; "$@"; fi; }

[ -n "$VERSION_ARG" ] || die "Give a version, e.g. bin/release.sh 1.1.0 (see --help)"
case "$VERSION_ARG" in v*) VERSION_ARG="${VERSION_ARG#v}" ;; esac
echo "$VERSION_ARG" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+$' || die "'$VERSION_ARG' is not MAJOR.MINOR.PATCH (e.g. 1.1.0)"
TAG="v$VERSION_ARG"

cd "$(git rev-parse --show-toplevel)" || die "Not inside a git repository"
CURRENT="$(tr -d '[:space:]' < VERSION)"

# --- Checks that apply to both passes -----------------------------------------
[ "$(git branch --show-current)" = "main" ] || die "Switch to main first (you are on '$(git branch --show-current)')"
[ -z "$(git status --porcelain)" ] || die "You have uncommitted changes. Commit or stash them first."
git fetch -q origin main --tags
[ "$(git rev-parse HEAD)" = "$(git rev-parse origin/main)" ] || die "Local main is not the same as origin/main. Run: git pull"
git rev-parse -q --verify "refs/tags/$TAG" >/dev/null && die "Tag $TAG already exists"

if [ "$CURRENT" = "$VERSION_ARG" ]; then
  # --- Pass 2: the version is already on main: test, tag, push the tag -----------
  echo "VERSION on main is already $CURRENT: tagging $TAG."
  if command -v shellcheck >/dev/null 2>&1; then run shellcheck -x bin/*.sh lib/*.sh tests/selftest.sh; fi
  run tests/selftest.sh
  run git tag -a "$TAG" -m "Release $TAG"
  run git push origin "$TAG"
  echo "Pushed $TAG. GitHub Actions now builds and publishes the release:"
  echo "  $(gh repo view --json url --jq .url 2>/dev/null || echo "(your repo on GitHub)")/actions"
else
  # --- Pass 1: bump VERSION through a pull request ------------------------------
  [ "$(printf '%s\n%s\n' "$CURRENT" "$VERSION_ARG" | sort -V | tail -n 1)" = "$VERSION_ARG" ] \
    || die "$VERSION_ARG is not higher than the current version $CURRENT"
  BRANCH="release/$TAG"
  echo "VERSION on main is $CURRENT: opening a PR to bump it to $VERSION_ARG."
  run git switch -c "$BRANCH"
  if [ "$DRYRUN" -eq 1 ]; then echo "[dry-run] would write $VERSION_ARG into VERSION"; else echo "$VERSION_ARG" > VERSION; fi
  run git add VERSION
  run git commit -m "Release $TAG"
  run git push -u origin "$BRANCH"
  run gh pr create --base main --head "$BRANCH" --title "Release $TAG" \
      --body "Bumps VERSION to $VERSION_ARG. After merging, run \`bin/release.sh $VERSION_ARG\` again to tag and publish."
  run git switch main
  echo "Next: merge the PR, then run  bin/release.sh $VERSION_ARG  again."
fi
