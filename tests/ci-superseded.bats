#!/usr/bin/env bats
# scripts/ci-superseded.sh against a throwaway git repository: is this run's apply of a root superseded?

bats_require_minimum_version 1.5.0

setup() {
  SCRIPT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)/scripts/ci-superseded.sh"
  cd "$BATS_TEST_TMPDIR"
  git init -q -b main repo
  cd repo
  git config user.email ci@example.invalid
  git config user.name ci
  export GITHUB_OUTPUT="$BATS_TEST_TMPDIR/out"
  : > "$GITHUB_OUTPUT"
  commit envs/apps/main.tf
  BASE="$(git rev-parse HEAD)"
}

# usage: commit <path>...: one commit changing those files
commit() { for f in "$@"; do mkdir -p "$(dirname "$f")"; echo "$RANDOM" >> "$f"; done; git add -A; git commit -qm c; }

@test "no later commit: not superseded" {
  run "$SCRIPT" apps "$BASE" main
  [ "$status" -eq 0 ]
  grep -qx 'superseded=false' "$GITHUB_OUTPUT"
}

@test "a later prod-only commit does not supersede an apps run" {
  commit envs/prod/main.tf
  commit bootstrap/prod/main.tf
  run "$SCRIPT" apps "$BASE" main
  [ "$status" -eq 0 ]
  grep -qx 'superseded=false' "$GITHUB_OUTPUT"
}

@test "a later apps commit supersedes an apps run, naming the first one" {
  commit README.md
  commit envs/apps/main.tf
  first="$(git rev-parse --short HEAD)"
  commit modules/x/main.tf
  run "$SCRIPT" apps "$BASE" main
  [ "$status" -eq 0 ]
  grep -qx 'superseded=true' "$GITHUB_OUTPUT"
  grep -qx "by=${first}" "$GITHUB_OUTPUT"
  [ "$output" = "::notice::superseded by ${first}; that run applies it" ]
}

@test "a shared module commit supersedes both roots; a bootstrap-only commit supersedes neither" {
  commit bootstrap/prod/main.tf bootstrap/main.tf
  for r in apps prod; do
    : > "$GITHUB_OUTPUT"; "$SCRIPT" "$r" "$BASE" main; grep -qx 'superseded=false' "$GITHUB_OUTPUT"
  done
  commit modules/x/main.tf
  for r in apps prod; do
    : > "$GITHUB_OUTPUT"; "$SCRIPT" "$r" "$BASE" main; grep -qx 'superseded=true' "$GITHUB_OUTPUT"
  done
}

@test "a commit that is not on main fails closed" {
  git checkout -q -b side
  commit envs/apps/main.tf
  side="$(git rev-parse HEAD)"
  git checkout -q main
  run "$SCRIPT" apps "$side" main
  [ "$status" -eq 1 ]
  grep -q 'not on main' <<<"$output"
  [ ! -s "$GITHUB_OUTPUT" ]
}

@test "usage errors exit 2" {
  run "$SCRIPT" staging "$BASE" main
  [ "$status" -eq 2 ]
  run "$SCRIPT" apps
  [ "$status" -eq 2 ]
}
