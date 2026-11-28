#!/usr/bin/env bash
# Apply the approved, encrypted plan in CI, then verify it, without ever printing the apply or plan output.
#
# Usage: scripts/ci-apply.sh <plan-file> <expected-sha256> <summary-file>
# Env: CI_PLAN_DIR (the env root, already initialised).
#
# The plan file and the summary file must be absolute paths; the digest is 64 lowercase hex characters.
# Exit codes: 4 no plan, a malformed or wrong digest, or a plan that is not encrypted (nothing runs);
# 5 the apply or the verify plan failed; 6 the apply finished but the verify plan shows changes;
# 0 applied, and the verify plan reports "No changes". 1 is a usage error.
# All tofu output goes to a file in a private temporary directory (mode 700). That directory and the plan file are
# deleted on every exit, signals included. The log gets one count line; the summary the counts and the verify
# result (the changed addresses, through safe_addr, in a fenced text block). On a failure, only the output lines
# that start with "Error: " (at most 20) are printed, after redact() and safe_addr per word (scripts/lib-redact.sh).
set -Eeuo pipefail

usage="usage: ci-apply.sh <plan-file> <expected-sha256> <summary-file>"
plan="${1:?$usage}"
want="${2:?$usage}"
summary="${3:?$usage}"
dir="${CI_PLAN_DIR:?CI_PLAN_DIR must name the env root}"
for f in "$plan" "$summary"; do
  [[ "$f" == /* ]] || { echo "::error::the plan file and the summary file must be absolute paths"; exit 1; }
done

work="$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/ci-apply.XXXXXX")"
chmod 700 "$work"
trap 'rm -rf "$work"; rm -f "$plan"' EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM
log="$work/tofu.log"
: >"$log"

here="$(dirname "${BASH_SOURCE[0]}")"
# shellcheck source-path=SCRIPTDIR source=lib-redact.sh
. "$here/lib-redact.sh"

refuse() {
  echo "$1"
  printf '%s\n' "$1" >"$summary"
  exit 4
}

[[ -f "$plan" ]] || refuse "no plan: re-run the workflow"
[[ "$want" =~ ^[0-9a-f]{64}$ ]] || refuse "::error::the expected digest is not 64 lowercase hex characters"
[[ "$(sha256sum "$plan" | cut -d' ' -f1)" == "$want" ]] || refuse "::error::the plan digest does not match"
"$here/ci-plan-encrypted.sh" "$plan" || { printf 'the plan file is not an OpenTofu encrypted plan\n' >"$summary"; exit 4; }

errors() {
  redact <"$log" | grep -E '^(│ )?Error: ' | head -n 20 | sed 's/^│ //' |
    jq -Rr "$SAFE_ADDR_JQ"'split(" ") | map(split("***") | map(safe_addr) | join("***")) | join(" ")' || true
}

fail() {
  local e
  e="$(errors)"
  echo "::error::$1; the full log is not published, only its error lines follow"
  [[ -z "$e" ]] || printf '%s\n' "$e"
  { [[ -z "${counts:-}" ]] || printf '%s\n\n' "$counts"; printf '%s\n\n```text\n' "$1"; [[ -z "$e" ]] || printf '%s\n' "$e"; printf '```\n'; } >"$summary"
  exit 5
}

tofu -chdir="$dir" apply -input=false -no-color -lock-timeout=5m "$plan" >"$log" 2>&1 || fail "tofu apply failed"

line="$(grep -E '^Apply complete! Resources: ' "$log" | tail -n 1 || true)"
n() { if [[ "$line" =~ ([0-9]+)\ $1 ]]; then echo "${BASH_REMATCH[1]}"; else echo "?"; fi; }
counts="Apply: $(n added) added, $(n changed) changed, $(n destroyed) destroyed."
echo "$counts"

code=0
tofu -chdir="$dir" plan -input=false -no-color -detailed-exitcode -lock-timeout=5m >"$log" 2>&1 || code=$?
case "$code" in
  0)
    printf '%s\n\nVerify: No changes.\n' "$counts" >"$summary"
    exit 0
    ;;
  2)
    echo "::error::apply left changes"
    {
      printf '%s\n\nVerify: apply left changes.\n\n```text\n' "$counts"
      sed -nE 's/^  # (.+) (will be|must be|has moved to) .*/\1/p' "$log" |
        jq -Rr "$SAFE_ADDR_JQ"'"- \(safe_addr)"' | redact
      printf '```\n'
    } >"$summary"
    exit 6
    ;;
  *) fail "tofu verify plan failed" ;;
esac
