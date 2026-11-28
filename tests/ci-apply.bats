#!/usr/bin/env bats
# scripts/ci-apply.sh against a stub tofu on PATH: nothing here reaches a cloud API.
# The stub records its arguments (one per line, a blank line between calls) in $D/args and the mode of the
# directory its output goes to in $D/mode, and prints a value line holding SENTINEL-VALUE-DO-NOT-PRINT.
#   APPLY_FAIL   apply exits 1 with an Error line naming TF_VAR_project_id, a boxed Error line with markdown, and detail
#   VERIFY_CODE  exit code of the verify plan (default 0); 2 prints two changed addresses, 1 an Error line
# Every negative assertion uses `run !`.

bats_require_minimum_version 1.5.0

setup() {
  ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  SCRIPT="$ROOT/scripts/ci-apply.sh"
  D="$BATS_TEST_TMPDIR"
  mkdir -p "$D/bin" "$D/rt"
  cat > "$D/bin/tofu" <<'STUB'
#!/usr/bin/env bash
{ printf '%s\n' "$@"; echo; } >> "$STUB_DIR/args"
stat -c %a "$(dirname "$(readlink /proc/$$/fd/1)")" >> "$STUB_DIR/mode"
echo "  name = \"SENTINEL-VALUE-DO-NOT-PRINT\""
if [[ " $* " == *" apply "* ]]; then
  if [[ -n "${APPLY_FAIL:-}" ]]; then
    echo "Error: creating ${TF_VAR_project_id} failed"
    echo '│ Error: bad `x` <b>'
    echo "  detail SENTINEL-VALUE-DO-NOT-PRINT"
    exit 1
  fi
  echo "Apply complete! Resources: 3 added, 1 changed, 2 destroyed."
  exit 0
fi
case "${VERIFY_CODE:-0}" in
  0) echo "No changes. Your infrastructure matches the configuration." ;;
  2) echo "  # module.a.google_x.one[\"${TF_VAR_project_id}\"] will be updated in-place"
     echo "  # module.b.google_y.two must be replaced"
     echo "  # google_z.three has changed" ;;
  *) echo "Error: verify ${TF_VAR_project_id} broke" ;;
esac
exit "${VERIFY_CODE:-0}"
STUB
  chmod +x "$D/bin/tofu"
  export PATH="$D/bin:$PATH" STUB_DIR="$D" RUNNER_TEMP="$D/rt" CI_PLAN_DIR="$D/env"
  export TF_VAR_project_id="SENTINEL-PROJECT-4242"
  PLAN="$D/apps.tfplan"
  printf '{"encrypted_data":"QUJD","encryption_version":"v0","meta":{}}' > "$PLAN"
  SUM="$(sha256sum "$PLAN" | cut -d' ' -f1)"
  S="$D/summary.md"
}

clean() {
  [ ! -e "$PLAN" ]
  [ -z "$(ls -A "$D/rt")" ]
}

clean_output() {
  run ! grep -q 'SENTINEL' <<<"$output"
  run ! grep -q 'SENTINEL' "$S"
}

@test "a successful apply and a clean verify exit 0 with the counts, and the exact tofu arguments" {
  run --separate-stderr "$SCRIPT" "$PLAN" "$SUM" "$S"
  [ "$status" -eq 0 ]
  [ "$output" = "Apply: 3 added, 1 changed, 2 destroyed." ]
  [ -z "$stderr" ]
  [ "$(cat "$S")" = "$(printf 'Apply: 3 added, 1 changed, 2 destroyed.\n\nVerify: No changes.')" ]
  [ "$(cat "$D/args")" = "$(printf '%s\n' "-chdir=$D/env" apply -input=false -no-color -lock-timeout=5m "$PLAN" '' \
    "-chdir=$D/env" plan -input=false -no-color -detailed-exitcode -lock-timeout=5m)" ]
  [ "$(sort -u "$D/mode")" = 700 ]
  clean_output
  clean
}

@test "a verify exit code 2 exits 6 with the sanitised addresses in a fenced block" {
  VERIFY_CODE=2 run --separate-stderr "$SCRIPT" "$PLAN" "$SUM" "$S"
  [ "$status" -eq 6 ]
  [ "$output" = "$(printf 'Apply: 3 added, 1 changed, 2 destroyed.\n::error::apply left changes')" ]
  [ -z "$stderr" ]
  [ "$(cat "$S")" = "$(printf '%s\n' 'Apply: 3 added, 1 changed, 2 destroyed.' '' 'Verify: apply left changes.' '' \
    '```text' '- module.a.google_x.one["***"]' '- module.b.google_y.two' '```')" ]
  clean_output
  clean
}

@test "an apply failure exits 5, prints only the redacted Error lines, and never runs the verify plan" {
  APPLY_FAIL=1 run --separate-stderr "$SCRIPT" "$PLAN" "$SUM" "$S"
  [ "$status" -eq 5 ]
  [ -z "$stderr" ]
  [ "$output" = "$(printf '%s\n' '::error::tofu apply failed; the full log is not published, only its error lines follow' \
    'Error: creating *** failed' 'Error: bad ?x? ?b?')" ]
  grep -qx 'Error: creating \*\*\* failed' "$S"
  run ! grep -q 'Apply:' "$S"
  run ! grep -qx plan "$D/args"
  clean_output
  clean
}

@test "a failing verify plan exits 5 with its redacted Error line" {
  VERIFY_CODE=1 run --separate-stderr "$SCRIPT" "$PLAN" "$SUM" "$S"
  [ "$status" -eq 5 ]
  [[ "$output" == *"::error::tofu verify plan failed"* ]]
  [[ "$output" == *"Error: verify *** broke"* ]]
  grep -q 'Apply: 3 added' "$S"
  clean_output
  clean
}

@test "a missing plan exits 4 with the re-run message and never calls tofu" {
  rm "$PLAN"
  run --separate-stderr "$SCRIPT" "$PLAN" "$SUM" "$S"
  [ "$status" -eq 4 ]
  [ "$output" = "no plan: re-run the workflow" ]
  [ ! -e "$D/args" ]
  clean
}

@test "a digest mismatch exits 4, never calls tofu, and deletes the plan" {
  run "$SCRIPT" "$PLAN" "$(printf '0%.0s' $(seq 1 64))" "$S"
  [ "$status" -eq 4 ]
  [ "$output" = "::error::the plan digest does not match" ]
  [ ! -e "$D/args" ]
  clean
}

@test "a malformed digest exits 4 and never calls tofu" {
  for d in "${SUM^^}" "${SUM:1}" "${SUM}0" "g${SUM:1}"; do
    printf '{"encrypted_data":"QUJD","encryption_version":"v0","meta":{}}' > "$PLAN"
    run "$SCRIPT" "$PLAN" "$d" "$S"
    [ "$status" -eq 4 ]
    [ "$output" = "::error::the expected digest is not 64 lowercase hex characters" ]
  done
  [ ! -e "$D/args" ]
  clean
}

@test "an unencrypted plan is refused before tofu is called" {
  printf 'PK\003\004plain' > "$PLAN"
  run "$SCRIPT" "$PLAN" "$(sha256sum "$PLAN" | cut -d' ' -f1)" "$S"
  [ "$status" -eq 4 ]
  [ "$output" = "::error::the plan file is not an OpenTofu encrypted plan" ]
  [ ! -e "$D/args" ]
  clean
}

@test "non-absolute paths and missing arguments are usage errors" {
  run "$SCRIPT" "apps.tfplan" "$SUM" "$S"
  [ "$status" -eq 1 ]
  [ "$output" = "::error::the plan file and the summary file must be absolute paths" ]
  run "$SCRIPT" "$PLAN" "$SUM" "summary.md"
  [ "$status" -eq 1 ]
  run "$SCRIPT" "$PLAN" "$SUM"
  [ "$status" -ne 0 ]
  CI_PLAN_DIR= run "$SCRIPT" "$PLAN" "$SUM" "$S"
  [ "$status" -ne 0 ]
  [ ! -e "$D/args" ]
}

@test "a signal during the apply still deletes the private dir and the plan" {
  cat > "$D/bin/tofu" <<'STUB'
#!/usr/bin/env bash
kill -TERM "$PPID"
sleep 1
STUB
  run "$SCRIPT" "$PLAN" "$SUM" "$S"
  [ "$status" -eq 143 ]
  clean
}
