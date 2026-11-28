#!/usr/bin/env bats
# scripts/ci-plan-encrypted.sh against real plans that the pinned tofu makes here, offline, from
# tests/fixtures/plans/{plain,encrypted}/main.tf (no provider, local backend; README.md there).

bats_require_minimum_version 1.5.0

setup_file() {
  ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  export PATH="$ROOT/.tools/bin:$PATH"
  if ! command -v tofu >/dev/null; then
    echo "tofu is not on PATH: run make tools (the pinned tofu goes to .tools/bin)" >&2
    return 1
  fi
  local d
  for d in plain encrypted; do
    mkdir -p "$BATS_FILE_TMPDIR/$d"
    cp "$ROOT/tests/fixtures/plans/$d/main.tf" "$BATS_FILE_TMPDIR/$d/"
    tofu -chdir="$BATS_FILE_TMPDIR/$d" init -input=false -no-color >/dev/null
    tofu -chdir="$BATS_FILE_TMPDIR/$d" plan -input=false -no-color -out="$BATS_FILE_TMPDIR/$d.tfplan" >/dev/null
  done
}

setup() {
  ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  SCRIPT="$ROOT/scripts/ci-plan-encrypted.sh"
  FX="$BATS_FILE_TMPDIR"
}

@test "an encrypted plan passes silently" {
  run "$SCRIPT" "$FX/encrypted.tfplan"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "a plain plan zip is refused" {
  head -c 4 "$FX/plain.tfplan" | grep -q '^PK'
  run "$SCRIPT" "$FX/plain.tfplan"
  [ "$status" -eq 1 ]
  [ "$output" = "::error::the plan file is not an OpenTofu encrypted plan" ]
}

@test "an empty file is refused" {
  : > "$BATS_TEST_TMPDIR/empty"
  run "$SCRIPT" "$BATS_TEST_TMPDIR/empty"
  [ "$status" -eq 1 ]
}

@test "a missing file is refused" {
  run "$SCRIPT" "$BATS_TEST_TMPDIR/none"
  [ "$status" -eq 1 ]
}

@test "other JSON, and the encrypted shape with trailing data, are refused" {
  echo '{"encrypted_data":"x"}' > "$BATS_TEST_TMPDIR/a"
  run "$SCRIPT" "$BATS_TEST_TMPDIR/a"
  [ "$status" -eq 1 ]
  { cat "$FX/encrypted.tfplan"; echo '{}'; } > "$BATS_TEST_TMPDIR/b"
  run "$SCRIPT" "$BATS_TEST_TMPDIR/b"
  [ "$status" -eq 1 ]
  jq '.encrypted_data = ""' "$FX/encrypted.tfplan" > "$BATS_TEST_TMPDIR/c"
  run "$SCRIPT" "$BATS_TEST_TMPDIR/c"
  [ "$status" -eq 1 ]
}

@test "the policy check refuses the encrypted plan as plan JSON" {
  run "$ROOT/scripts/ci-plan-policy.sh" "$FX/encrypted.tfplan" "$BATS_TEST_TMPDIR/s.md"
  [ "$status" -eq 1 ]
}

@test "a missing argument is a usage error" {
  run "$SCRIPT"
  [ "$status" -ne 0 ]
}
