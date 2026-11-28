#!/usr/bin/env bash
# Decide whether a later commit on main supersedes this run's apply of a root (design 5.6, amended 2026-11-28).
#
# Usage: scripts/ci-superseded.sh <apps|prod> <sha> <main-ref>
# <main-ref> is main's tip as fetched. apply.yml checks out main (ref: main, fetch-depth: 0, so origin/main is the tip),
# detaches to <sha> first, so this script is the approved commit's own copy, and passes origin/main.
#
# Walks the commits after <sha> on <main-ref>, oldest first (first parent). Each one's diff against its first parent
# goes through the same rules as apply.yml's plan filter: bootstrap/** dropped, then scripts/ci-changed.sh <root> as a
# push. The first commit that would plan <root> supersedes this run, because that run's plan of the root contains
# this one: prints "::notice::superseded by <short sha>, a later change to envs/<root>; its run plans this root
# (check that run's status)" and writes superseded=true and
# by=<short sha> to $GITHUB_OUTPUT. Otherwise it writes superseded=false.
# Exits 1 when <sha> is not an ancestor of <main-ref> (for example after a force-push): fail closed, nothing applied.
# Exits 2 on a usage error.
set -Eeuo pipefail

usage="usage: ci-superseded.sh <apps|prod> <sha> <main-ref>"
root="${1:-}"
sha="${2:-}"
ref="${3:-}"
case "$root" in apps | prod) ;; *) echo "$usage" >&2; exit 2 ;; esac
[[ -n "$sha" && -n "$ref" ]] || { echo "$usage" >&2; exit 2; }
here="$(dirname "${BASH_SOURCE[0]}")"
out="${GITHUB_OUTPUT:-/dev/null}"

if ! git merge-base --is-ancestor "$sha" "$ref" 2>/dev/null; then
  echo "::error::this run's commit is not on main (force-pushed away?); nothing is applied: re-run from main"
  exit 1
fi

tmp="$(mktemp)"
trap 'rm -f "$tmp"' EXIT
while IFS= read -r c; do
  [[ -n "$c" ]] || continue
  : >"$tmp"
  git diff --no-renames --name-only "${c}^1" "$c" | { grep -v '^bootstrap/' || true; } |
    GITHUB_OUTPUT="$tmp" GITHUB_EVENT_NAME=push "$here/ci-changed.sh" "$root"
  if grep -qx 'run=true' "$tmp"; then
    short="$(git rev-parse --short "$c")"
    echo "::notice::superseded by ${short}, a later change to envs/${root}; its run plans this root (check that run's status)"
    printf 'superseded=true\nby=%s\n' "$short" >>"$out"
    exit 0
  fi
done < <(git rev-list --reverse --first-parent "${sha}..${ref}")
echo "superseded=false" >>"$out"
