#!/usr/bin/env bats
# scripts/ci-plan-encrypted.sh against real OpenTofu 1.13.9 plan files (tests/fixtures/plans/README.md). Offline.

bats_require_minimum_version 1.5.0

setup() {
  ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  SCRIPT="$ROOT/scripts/ci-plan-encrypted.sh"
  FX="$ROOT/tests/fixtures/plans"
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

@test "a missing argument is a usage error" {
  run "$SCRIPT"
  [ "$status" -ne 0 ]
}
