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

# The state apply.yml leaves: a clone of the remote checked out at main (ref: main, fetch-depth: 0), so origin/main is
# main's tip, then detached to this run's commit. The script runs from that commit and is given origin/main.
# usage: approved_clone <sha>: clone the remote into work, detach to <sha>, assert HEAD
approved_clone() {
  git clone -q --branch main "$BATS_TEST_TMPDIR/remote.git" "$BATS_TEST_TMPDIR/work"
  cd "$BATS_TEST_TMPDIR/work"
  # the detach of apply.yml's "Check out this run's commit", without a checkout: HEAD to the commit, then its tree
  git update-ref --no-deref HEAD "$1"
  git read-tree --reset -u HEAD
  [ "$(git rev-parse HEAD)" = "$1" ]
}

@test "against a clone detached to the run's commit: origin/main is the tip; a later apps commit supersedes, a prod-only one does not" {
  git init -q --bare "$BATS_TEST_TMPDIR/remote.git"
  git push -q "$BATS_TEST_TMPDIR/remote.git" main
  commit envs/prod/main.tf
  git push -q "$BATS_TEST_TMPDIR/remote.git" main
  approved_clone "$BASE"
  [ "$(git rev-parse origin/main)" = "$(git -C "$BATS_TEST_TMPDIR/repo" rev-parse HEAD)" ]
  "$SCRIPT" apps "$BASE" origin/main
  grep -qx 'superseded=false' "$GITHUB_OUTPUT"
  cd "$BATS_TEST_TMPDIR/repo"
  commit envs/apps/main.tf
  later="$(git rev-parse --short HEAD)"
  git push -q "$BATS_TEST_TMPDIR/remote.git" main
  rm -rf "$BATS_TEST_TMPDIR/work"
  approved_clone "$BASE"
  : > "$GITHUB_OUTPUT"
  run "$SCRIPT" apps "$BASE" origin/main
  [ "$status" -eq 0 ]
  grep -qx 'superseded=true' "$GITHUB_OUTPUT"
  grep -qx "by=${later}" "$GITHUB_OUTPUT"
}

@test "the detached run's own copy of the script runs, not main's tip" {
  git init -q --bare "$BATS_TEST_TMPDIR/remote.git"
  mkdir -p scripts
  cp "$(dirname "$SCRIPT")/ci-superseded.sh" "$(dirname "$SCRIPT")/ci-changed.sh" scripts/
  git add -A; git commit -qm scripts
  approved="$(git rev-parse HEAD)"
  printf '#!/usr/bin/env bash\necho "TIP-SCRIPT-RAN"\n' > scripts/ci-superseded.sh
  commit README.md
  git push -q "$BATS_TEST_TMPDIR/remote.git" main
  approved_clone "$approved"
  run scripts/ci-superseded.sh apps "$approved" origin/main
  [ "$status" -eq 0 ]
  run ! grep -q 'TIP-SCRIPT-RAN' <<<"$output"
  grep -qx 'superseded=false' "$GITHUB_OUTPUT"
}

@test "against a clone detached to the run's commit: a commit force-pushed off main fails closed" {
  commit envs/apps/main.tf
  gone="$(git rev-parse HEAD)"
  git init -q --bare "$BATS_TEST_TMPDIR/remote.git"
  git push -q "$BATS_TEST_TMPDIR/remote.git" main "${gone}:refs/heads/old"
  git push -q -f "$BATS_TEST_TMPDIR/remote.git" "${BASE}:refs/heads/main"
  approved_clone "$gone"
  run "$SCRIPT" apps "$gone" origin/main
  [ "$status" -eq 1 ]
  grep -q 'not on main' <<<"$output"
  [ ! -s "$GITHUB_OUTPUT" ]
}
