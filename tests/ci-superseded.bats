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
  [ "$output" = "::notice::superseded by ${first}, a later change to envs/apps; its run plans this root (check that run's status)" ]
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

# The state apply.yml's checkout leaves (ref: main, fetch-depth: 0): a clone of the remote with HEAD at main's tip,
# and this run's commit somewhere in its history. The script is given HEAD, never a ref equal to the run's commit.
@test "against a clone checked out at main's tip: a later apps commit supersedes, a prod-only one does not" {
  git init -q --bare "$BATS_TEST_TMPDIR/remote.git"
  git push -q "$BATS_TEST_TMPDIR/remote.git" main
  commit envs/prod/main.tf
  git push -q "$BATS_TEST_TMPDIR/remote.git" main
  git clone -q --branch main "$BATS_TEST_TMPDIR/remote.git" "$BATS_TEST_TMPDIR/work"
  cd "$BATS_TEST_TMPDIR/work"
  [ "$(git rev-parse HEAD)" != "$BASE" ]
  "$SCRIPT" apps "$BASE" HEAD
  grep -qx 'superseded=false' "$GITHUB_OUTPUT"
  cd "$BATS_TEST_TMPDIR/repo"
  commit envs/apps/main.tf
  later="$(git rev-parse --short HEAD)"
  git push -q "$BATS_TEST_TMPDIR/remote.git" main
  cd "$BATS_TEST_TMPDIR/work"
  git pull -q --ff-only
  : > "$GITHUB_OUTPUT"
  run "$SCRIPT" apps "$BASE" HEAD
  [ "$status" -eq 0 ]
  grep -qx 'superseded=true' "$GITHUB_OUTPUT"
  grep -qx "by=${later}" "$GITHUB_OUTPUT"
}

@test "against a clone checked out at main's tip: a run commit force-pushed off main fails closed" {
  commit envs/apps/main.tf
  gone="$(git rev-parse HEAD)"
  git init -q --bare "$BATS_TEST_TMPDIR/remote.git"
  git push -q "$BATS_TEST_TMPDIR/remote.git" main "${gone}:refs/heads/old"
  git push -q -f "$BATS_TEST_TMPDIR/remote.git" "${BASE}:refs/heads/main"
  git clone -q --branch main "$BATS_TEST_TMPDIR/remote.git" "$BATS_TEST_TMPDIR/work"
  cd "$BATS_TEST_TMPDIR/work"
  git cat-file -e "${gone}^{commit}"
  run "$SCRIPT" apps "$gone" HEAD
  [ "$status" -eq 1 ]
  grep -q 'not on main' <<<"$output"
  [ ! -s "$GITHUB_OUTPUT" ]
}
