#!/usr/bin/env bats
# scripts/ci-apply.sh against a stub tofu on PATH: nothing here reaches a cloud API.
# The stub records its arguments (one per line, a blank line between calls) in $D/args and the mode of the
# directory its output goes to in $D/mode. It prints SENTINEL-VALUE-DO-NOT-PRINT in a value line on stdout and in a
# Warning block on stderr, so a lost `2>&1` shows up in every test (each one asserts an empty stderr).
#   APPLY_FAIL   stale: apply exits 1 with OpenTofu's boxed "Saved plan is stale" error; any other value:
#                apply exits 1 with an API headline (email, IP, numeric id, resource path after the first ": "),
#                an Error line naming TF_VAR_project_id, a boxed Error line with markdown, and detail
#   VERIFY_CODE  exit code of the verify plan (default 0); 1 prints an Error line
#   VERIFY_MODE  with code 2: addr (default; an update, a replace, a tainted replace and a refresh note),
#                outputs (Changes to Outputs only), none (no address), leaf (an address keyed by a service leaf)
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
printf '%s\n' '╷' '│ Warning: Deprecated attribute' '│ SENTINEL-VALUE-DO-NOT-PRINT' '╵' >&2
if [[ " $* " == *" apply "* ]]; then
  if [[ "${APPLY_FAIL:-}" == stale ]]; then
    printf '%s\n' '╷' '│ Error: Saved plan is stale' '│' '│ The given plan file can no longer be applied because the state was changed' '╵'
    exit 1
  fi
  if [[ -n "${APPLY_FAIL:-}" ]]; then
    echo "Error: creating instance: googleapi: Error 403: denied on projects/SENTINEL-PATH/zones/z1/instances/i for SENTINEL-MAIL@example.invalid from 192.0.2.77, id 98765432109, forbidden"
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
  2) case "${VERIFY_MODE:-addr}" in
       addr) echo "  # module.a.google_x.one[\"${TF_VAR_project_id}\"] will be updated in-place"
             echo "  # module.b.google_y.two must be replaced"
             echo "  # module.c.google_w.four is tainted, so must be replaced"
             echo "  # google_z.three has changed" ;;
       outputs) printf '%s\n' 'Changes to Outputs:' '  ~ x = "SENTINEL-VALUE-DO-NOT-PRINT" -> "y"' ;;
       leaf) echo "  # module.github_wif[\"leafsecret-shop\"] will be created" ;;
       *) echo "Plan: 0 to add, 0 to change, 0 to destroy." ;;
     esac ;;
  *) echo "Error: verify ${TF_VAR_project_id} broke" ;;
esac
exit "${VERIFY_CODE:-0}"
STUB
  chmod +x "$D/bin/tofu"
  export PATH="$D/bin:$PATH" STUB_DIR="$D" RUNNER_TEMP="$D/rt" CI_PLAN_DIR="$D/env"
  export TF_VAR_project_id="SENTINEL-PROJECT-4242"
  unset CI_MASK_JSON
  PLAN="$D/apps.tfplan"
  printf '{"encrypted_data":"QUJD","encryption_version":"v0","meta":{}}' > "$PLAN"
  SUM="$(sha256sum "$PLAN" | cut -d' ' -f1)"
  S="$D/summary.md"
}

# apply [args...]: runs the script with the plan, digest and summary unless given, and asserts an empty stderr.
apply() {
  if [ "$#" -eq 0 ]; then set -- "$PLAN" "$SUM" "$S"; fi
  run --separate-stderr "$SCRIPT" "$@"
  [ -z "$stderr" ]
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
  apply
  [ "$status" -eq 0 ]
  [ "$output" = "Apply: 3 added, 1 changed, 2 destroyed." ]
  [ "$(cat "$S")" = "$(printf 'Apply: 3 added, 1 changed, 2 destroyed.\n\nVerify: No changes.')" ]
  copy="$(sed -n 6p "$D/args")"
  [[ "$copy" == "$D/rt/ci-apply."*/plan ]]
  [ "$(cat "$D/args")" = "$(printf '%s\n' "-chdir=$D/env" apply -input=false -no-color -lock-timeout=5m "$copy" '' \
    "-chdir=$D/env" plan -input=false -no-color -detailed-exitcode -lock-timeout=5m)" ]
  [ "$(sort -u "$D/mode")" = 700 ]
  clean_output
  clean
}

@test "a verify exit code 2 exits 6 with the sanitised addresses, the tainted one included, in a fenced block" {
  VERIFY_CODE=2 apply
  [ "$status" -eq 6 ]
  [ "$output" = "$(printf 'Apply: 3 added, 1 changed, 2 destroyed.\n::error::apply left changes')" ]
  [ "$(cat "$S")" = "$(printf '%s\n' 'Apply: 3 added, 1 changed, 2 destroyed.' '' 'Verify: apply left changes.' '' \
    '```text' '- module.a.google_x.one["***"]' '- module.b.google_y.two' '- module.c.google_w.four' '```')" ]
  clean_output
  clean
}

@test "a verify that changes outputs only, or names no address, still exits 6 and says so" {
  VERIFY_CODE=2 VERIFY_MODE=outputs apply
  [ "$status" -eq 6 ]
  [ "$(cat "$S")" = "$(printf 'Apply: 3 added, 1 changed, 2 destroyed.\n\nVerify: output values changed only')" ]
  clean_output
  printf '{"encrypted_data":"QUJD","encryption_version":"v0","meta":{}}' > "$PLAN"
  VERIFY_CODE=2 VERIFY_MODE=none apply
  [ "$status" -eq 6 ]
  [ "$(cat "$S")" = "$(printf 'Apply: 3 added, 1 changed, 2 destroyed.\n\nVerify: changes found; no resource address parsed')" ]
  clean
}

@test "a service leaf is masked before tofu runs and redacted from a verify address" {
  export TF_VAR_services='{"shop":{"github_repository":"acme/leafsecret-shop"}}' CI_MASK_JSON=TF_VAR_services
  VERIFY_CODE=2 VERIFY_MODE=leaf apply
  [ "$status" -eq 6 ]
  grep -qxF '::add-mask::leafsecret-shop' <<<"$output"
  run ! grep -v '^::add-mask::' <<<"$(grep leafsecret <<<"$output")"
  grep -qxF -- '- module.github_wif["***"]' "$S"
  run ! grep -q leafsecret "$S"
  clean
}

@test "invalid JSON in a masked input exits 1 before tofu, without printing it" {
  export TF_VAR_services='not json SENTINEL-BAD' CI_MASK_JSON=TF_VAR_services
  apply
  [ "$status" -eq 1 ]
  [ "$output" = "::error::TF_VAR_services is not valid JSON" ]
  [ ! -e "$D/args" ]
  [ -z "$(ls -A "$D/rt")" ]
}

@test "an apply failure exits 5, prints only the redacted error clauses, and never runs the verify plan" {
  APPLY_FAIL=1 apply
  [ "$status" -eq 5 ]
  [ "$output" = "$(printf '%s\n' '::error::tofu apply failed; the full log is not published, only its error clauses follow' \
    'Error: creating instance (Error 403)' 'Error: creating *** failed' 'Error: bad ?x? ?b?')" ]
  grep -qxF 'Error: creating instance (Error 403)' "$S"
  grep -qx 'Error: creating \*\*\* failed' "$S"
  for v in example.invalid 192.0.2.77 98765432109 projects/ zones/; do
    run ! grep -qF "$v" <<<"$output"
    run ! grep -qF "$v" "$S"
  done
  run ! grep -q 'Apply:' "$S"
  run ! grep -qx plan "$D/args"
  clean_output
  clean
}

@test "a stale saved plan exits 5 and says: stale, re-run the workflow" {
  APPLY_FAIL=stale apply
  [ "$status" -eq 5 ]
  grep -q '^::error::stale: re-run the workflow' <<<"$output"
  [ "$(head -n 1 "$S")" = "stale: re-run the workflow (the state changed after the plan; nothing was applied)" ]
  grep -qxF 'Error: Saved plan is stale' "$S"
  run ! grep -qx plan "$D/args"
  clean
}

@test "a failing verify plan exits 5 with its redacted error clause" {
  VERIFY_CODE=1 apply
  [ "$status" -eq 5 ]
  [[ "$output" == *"::error::tofu verify plan failed"* ]]
  [[ "$output" == *"Error: verify *** broke"* ]]
  grep -q 'Apply: 3 added' "$S"
  clean_output
  clean
}

@test "a missing plan exits 4 with the re-run message and never calls tofu" {
  rm "$PLAN"
  apply
  [ "$status" -eq 4 ]
  [ "$output" = "::error::no plan: re-run the workflow" ]
  [ ! -e "$D/args" ]
  clean
}

@test "every refusal keeps ::error:: on stdout only: the summary, and so the issue, gets the plain message" {
  rm "$PLAN"
  apply
  [ "$(cat "$S")" = "no plan: re-run the workflow" ]
  printf '{"encrypted_data":"QUJD","encryption_version":"v0","meta":{}}' > "$PLAN"
  apply "$PLAN" "$(printf '0%.0s' $(seq 1 64))" "$S"
  [ "$output" = "::error::the plan digest does not match" ]
  [ "$(cat "$S")" = "the plan digest does not match" ]
  printf '{"encrypted_data":"QUJD","encryption_version":"v0","meta":{}}' > "$PLAN"
  apply "$PLAN" "${SUM^^}" "$S"
  [ "$(cat "$S")" = "the expected digest is not 64 lowercase hex characters" ]
  printf '{"encrypted_data":"QUJD","encryption_version":"v0","meta":{}}' > "$D/target"
  ln -s "$D/target" "$PLAN"
  apply
  [ "$status" -eq 4 ]
  [ "$(cat "$S")" = "the plan file is a symlink" ]
  run ! grep -q '::error::' "$S"
  [ ! -e "$D/args" ]
}

@test "a symlinked plan exits 4, never calls tofu, and its target is kept" {
  mv "$PLAN" "$D/target"
  ln -s "$D/target" "$PLAN"
  apply
  [ "$status" -eq 4 ]
  [ "$output" = "::error::the plan file is a symlink" ]
  [ ! -e "$D/args" ]
  [ -f "$D/target" ]
  [ -z "$(ls -A "$D/rt")" ]
}

@test "a digest mismatch exits 4, never calls tofu, and deletes the plan" {
  apply "$PLAN" "$(printf '0%.0s' $(seq 1 64))" "$S"
  [ "$status" -eq 4 ]
  [ "$output" = "::error::the plan digest does not match" ]
  [ ! -e "$D/args" ]
  clean
}

@test "a malformed digest exits 4 and never calls tofu" {
  for d in "${SUM^^}" "${SUM:1}" "${SUM}0" "g${SUM:1}"; do
    printf '{"encrypted_data":"QUJD","encryption_version":"v0","meta":{}}' > "$PLAN"
    apply "$PLAN" "$d" "$S"
    [ "$status" -eq 4 ]
    [ "$output" = "::error::the expected digest is not 64 lowercase hex characters" ]
  done
  [ ! -e "$D/args" ]
  clean
}

@test "an unencrypted plan is refused before tofu is called" {
  printf 'PK\003\004plain' > "$PLAN"
  apply "$PLAN" "$(sha256sum "$PLAN" | cut -d' ' -f1)" "$S"
  [ "$status" -eq 4 ]
  [ "$output" = "::error::the plan file is not an OpenTofu encrypted plan" ]
  [ ! -e "$D/args" ]
  clean
}

@test "non-absolute paths and missing arguments are usage errors" {
  apply "apps.tfplan" "$SUM" "$S"
  [ "$status" -eq 1 ]
  [ "$output" = "::error::the plan file and the summary file must be absolute paths" ]
  apply "$PLAN" "$SUM" "summary.md"
  [ "$status" -eq 1 ]
  run "$SCRIPT" "$PLAN" "$SUM"
  [ "$status" -ne 0 ]
  CI_PLAN_DIR= run "$SCRIPT" "$PLAN" "$SUM" "$S"
  [ "$status" -ne 0 ]
  [ ! -e "$D/args" ]
  [ -z "$(ls -A "$D/rt")" ]
}

@test "a failing mktemp leaks nothing and still removes the plan" {
  RUNNER_TEMP="$D/missing" run "$SCRIPT" "$PLAN" "$SUM" "$S"
  [ "$status" -ne 0 ]
  [ ! -e "$PLAN" ]
  [ ! -e "$D/missing" ]
}

@test "a signal during the apply still deletes the private dir and the plan" {
  cat > "$D/bin/tofu" <<'STUB'
#!/usr/bin/env bash
kill -TERM "$PPID"
sleep 1
STUB
  apply
  [ "$status" -eq 143 ]
  clean
}
