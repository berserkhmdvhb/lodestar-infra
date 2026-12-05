#!/usr/bin/env bats
# scripts/github-settings.sh against a stub gh on PATH: nothing here reaches GitHub.
# The stub logs every call (and the JSON body sent on stdin) to $GH_LOG.
#   GH_RULESETS  JSON answered to GET .../rulesets (default: none exist)
#   GH_OWNER_TYPE / GH_OWNER_ID  the owner answered to GET /repos/<repo> (default: User, 424242)
#   GH_POLICIES  JSON answered to GET .../deployment-branch-policies (default: none)
#   GH_FAIL      a substring of the call line that makes the stub fail with an error body

bats_require_minimum_version 1.5.0

setup() {
  ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  SCRIPT="$ROOT/scripts/github-settings.sh"
  D="$BATS_TEST_TMPDIR"
  mkdir -p "$D/bin"
  export GH_LOG="$D/gh.log"
  : > "$GH_LOG"
  cat > "$D/bin/gh" <<'STUB'
#!/usr/bin/env bash
echo "$*" >> "$GH_LOG"
if [[ -n "${GH_REPO:-}" ]]; then echo "stub: GH_REPO leaked into gh" >> "$GH_LOG"; fi
if [[ "$*" == *--input* ]]; then cat >> "$GH_LOG"; echo >> "$GH_LOG"; fi
if [[ -n "${GH_FAIL:-}" && "$*" == *"$GH_FAIL"* ]]; then echo '{"message":"Validation Failed: boom"}'; exit 1; fi
if [[ "$*" == "api /repos/example-owner/example-repo" ]]; then
  echo "{\"owner\":{\"type\":\"${GH_OWNER_TYPE:-User}\",\"id\":${GH_OWNER_ID:-424242}}}"
fi
if [[ "$*" == *"/deployment-branch-policies" && "$*" != *-X* ]]; then echo "${GH_POLICIES:-{\"branch_policies\":[]\}}"; fi
if [[ "$*" == *"/rulesets?"* && "$*" != *-X* ]]; then echo "${GH_RULESETS:-[]}"; fi
exit 0
STUB
  chmod +x "$D/bin/gh"
  export PATH="$D/bin:$PATH"
  unset GH_REPO
  # a throwaway checkout: the script finds its repository from the origin of the checkout it lives in
  mkdir -p "$D/co/scripts"
  cp "$SCRIPT" "$D/co/scripts/"
  git -C "$D/co" init -q
  git -C "$D/co" remote add origin "git@github.com:example-owner/example-repo.git"
  SCRIPT="$D/co/scripts/github-settings.sh"
}

set_origin() { git -C "$D/co" remote set-url origin "$1"; }

ruleset_json() { grep -m1 '"name":"main"' <<<"$output"; }

@test "dry run is the default: only reads reach gh, nothing is written" {
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [[ "$output" == *DRY-RUN* ]]
  grep -q 'rulesets' "$GH_LOG"
  run ! grep -q -- '-X' "$GH_LOG"
}

@test "dry run says POST when no main ruleset exists and PUT with its id when one does" {
  run bash "$SCRIPT"
  [[ "$output" == *"DRY-RUN POST /repos/example-owner/example-repo/rulesets"* ]]
  export GH_RULESETS='[{"id":77,"name":"main"}]'
  run bash "$SCRIPT"
  [[ "$output" == *"DRY-RUN PUT /repos/example-owner/example-repo/rulesets/77"* ]]
  [[ "$output" != *"DRY-RUN POST"*rulesets* ]]
}

@test "dry run with an unreadable ruleset list says create or update" {
  export GH_FAIL="/rulesets?"
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [[ "$output" == *"would create"* ]]
}

@test "the squash commit title and message come from the PR" {
  run bash "$SCRIPT"
  [[ "$output" == *'"squash_merge_commit_title":"PR_TITLE"'* ]]
  [[ "$output" == *'"squash_merge_commit_message":"PR_BODY"'* ]]
}

@test "the repository comes from the origin remote, nothing is hard-coded" {
  run bash "$SCRIPT"
  [[ "$output" == *"# github-settings: example-owner/example-repo, mode=dry"* ]]
}

@test "HTTPS origin URLs parse to owner/name, with and without .git" {
  set_origin "https://github.com/example-owner/example-repo.git"
  run bash "$SCRIPT"
  [[ "$output" == *"# github-settings: example-owner/example-repo, mode=dry"* ]]
  set_origin "https://github.com/example-owner/example-repo"
  run bash "$SCRIPT"
  [[ "$output" == *"# github-settings: example-owner/example-repo, mode=dry"* ]]
}

@test "a non-GitHub origin is refused" {
  set_origin "https://example.com/nope"
  run bash "$SCRIPT"
  [ "$status" -ne 0 ]
  [[ "$output" == *"could not read owner/name"* ]]
}

@test "GH_REPO naming another repository stops the script before any gh call" {
  export GH_REPO="example-owner/other-repo"
  run bash "$SCRIPT" --apply
  [ "$status" -ne 0 ]
  msg="$output"
  [[ "$msg" == *"GH_REPO is set to example-owner/other-repo but this checkout is example-owner/example-repo; run: unset GH_REPO"* ]]
  [ ! -s "$GH_LOG" ]
}

@test "GH_REPO equal to the checkout repository proceeds, and never reaches gh" {
  export GH_REPO="example-owner/example-repo"
  run bash "$SCRIPT" --apply
  [ "$status" -eq 0 ]
  grep -q -- '-X POST' "$GH_LOG"
  run grep -q 'GH_REPO leaked' "$GH_LOG"
  [ "$status" -ne 0 ]
}

@test "ruleset requires both checks, strict, from the Actions app" {
  run bash "$SCRIPT"
  j="$(ruleset_json)"
  [ "$(jq -r '[.rules[] | select(.type=="required_status_checks") | .parameters.required_status_checks[].context] | sort | join("|")' <<<"$j")" = "CI OK|PR title (Conventional Commits)" ]
  [ "$(jq -r '.rules[] | select(.type=="required_status_checks") | .parameters.strict_required_status_checks_policy' <<<"$j")" = true ]
  [ "$(jq -r '[.rules[] | select(.type=="required_status_checks") | .parameters.required_status_checks[].integration_id] | unique | join(",")' <<<"$j")" = 15368 ]
}

@test "ruleset is PR-only with 0 approvals, squash only, no force push or deletion, no bypass" {
  run bash "$SCRIPT"
  j="$(ruleset_json)"
  [ "$(jq -r '.bypass_actors | length' <<<"$j")" -eq 0 ]
  [ "$(jq -c '.rules[] | select(.type=="pull_request") | .parameters.allowed_merge_methods' <<<"$j")" = '["squash"]' ]
  [ "$(jq -r '.rules[] | select(.type=="pull_request") | .parameters.required_approving_review_count' <<<"$j")" = 0 ]
  [ "$(jq -r '[.rules[].type] | index("non_fast_forward") != null and index("deletion") != null' <<<"$j")" = true ]
  [ "$(jq -r '.conditions.ref_name.include[0]' <<<"$j")" = '~DEFAULT_BRANCH' ]
  [ "$(jq -r .enforcement <<<"$j")" = active ]
}

@test "repo settings: squash only, delete branch on merge, auto-merge, branch updates, secret scanning, push protection" {
  run bash "$SCRIPT"
  [[ "$output" == *'"allow_squash_merge":true'* ]]
  [[ "$output" == *'"allow_merge_commit":false'* ]]
  [[ "$output" == *'"allow_rebase_merge":false'* ]]
  [[ "$output" == *'"delete_branch_on_merge":true'* ]]
  [[ "$output" == *'"allow_auto_merge":true'* ]]
  [[ "$output" == *'"allow_update_branch":true'* ]]
  [[ "$output" == *secret_scanning_push_protection* ]]
  [[ "$output" == *private-vulnerability-reporting* ]]
  [[ "$output" == *vulnerability-alerts* ]]
  [[ "$output" == *automated-security-fixes* ]]
}

@test "an unknown argument is refused" {
  run bash "$SCRIPT" --nope
  [ "$status" -ne 0 ]
  [[ "$output" == *"unknown argument"* ]]
}

@test "--apply creates the ruleset when missing" {
  run bash "$SCRIPT" --apply
  [ "$status" -eq 0 ]
  grep -q -- '-X POST .*repos/example-owner/example-repo/rulesets' "$GH_LOG"
  run ! grep -q -- '-X PUT .*rulesets/' "$GH_LOG"
}

@test "--apply updates the existing ruleset in place (idempotent)" {
  export GH_RULESETS='[{"id":42,"name":"other"},{"id":77,"name":"main"}]'
  run bash "$SCRIPT" --apply
  [ "$status" -eq 0 ]
  grep -q -- '-X PUT .*rulesets/77' "$GH_LOG"
  run ! grep -q -- '-X POST .*/rulesets ' "$GH_LOG"
}

@test "a failing call prints the API error body and exits non-zero" {
  export GH_FAIL="/rulesets"
  run bash "$SCRIPT" --apply
  [ "$status" -ne 0 ]
  [[ "$output" == *"Validation Failed: boom"* ]]
}

env_body() { grep -A1 "PUT /repos/example-owner/example-repo/environments/$1\$" <<<"$output" | tail -1; }

@test "dry run shows both environments: owner reviewer from the API, no self-review block, no admin bypass, main only, prod waits 5" {
  export GH_OWNER_ID=98765
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  a="$(env_body infra-apply-apps)"
  p="$(env_body infra-apply-prod)"
  [ "$(jq -c .reviewers <<<"$a")" = '[{"type":"User","id":98765}]' ]
  [ "$(jq -c .reviewers <<<"$p")" = '[{"type":"User","id":98765}]' ]
  [ "$(jq -r .prevent_self_review <<<"$a$p" | sort -u)" = false ]
  [ "$(jq -r .can_admins_bypass <<<"$a")" = false ]
  [ "$(jq -r .can_admins_bypass <<<"$p")" = false ]
  [ "$(jq -c .deployment_branch_policy <<<"$a")" = '{"protected_branches":false,"custom_branch_policies":true}' ]
  [ "$(jq -c .deployment_branch_policy <<<"$p")" = '{"protected_branches":false,"custom_branch_policies":true}' ]
  [ "$(jq -r .wait_timer <<<"$a")" = 0 ]
  [ "$(jq -r .wait_timer <<<"$p")" = 5 ]
  [[ "$output" == *"DRY-RUN POST /repos/example-owner/example-repo/environments/infra-apply-apps/deployment-branch-policies"* ]]
  [[ "$output" == *'{"name":"main","type":"branch"}'* ]]
  run ! grep -q -- '-X' "$GH_LOG"
}

@test "the owner id is not hard-coded: it follows the repository GET" {
  export GH_OWNER_ID=111
  run bash "$SCRIPT"
  [[ "$output" == *'"id":111'* ]]
  export GH_OWNER_ID=222
  run bash "$SCRIPT"
  [[ "$output" == *'"id":222'* && "$output" != *'"id":111'* ]]
}

@test "--apply writes both environments and their branch policy" {
  run bash "$SCRIPT" --apply
  [ "$status" -eq 0 ]
  grep -q -- '-X PUT .*environments/infra-apply-apps' "$GH_LOG"
  grep -q -- '-X PUT .*environments/infra-apply-prod' "$GH_LOG"
  grep -q -- '-X POST .*environments/infra-apply-apps/deployment-branch-policies' "$GH_LOG"
  grep -q -- '-X POST .*environments/infra-apply-prod/deployment-branch-policies' "$GH_LOG"
}

@test "a second --apply makes no new branch policy (the environment PUT is idempotent)" {
  export GH_POLICIES='{"branch_policies":[{"id":1,"name":"main","type":"branch"}]}'
  run bash "$SCRIPT" --apply
  [ "$status" -eq 0 ]
  run ! grep -q -- '-X POST .*deployment-branch-policies' "$GH_LOG"
  grep -q -- '-X PUT .*environments/infra-apply-prod' "$GH_LOG"
}

@test "an organization owner stops --apply, and the dry run warns" {
  export GH_OWNER_TYPE=Organization
  run bash "$SCRIPT" --apply
  [ "$status" -ne 0 ]
  [[ "$output" == *"the repository owner is an organization: set a team reviewer by hand (docs/operations/ci-applies.md)"* ]]
  run ! grep -q -- '-X' "$GH_LOG"
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [[ "$output" == *"# warning: the repository owner is an organization"* ]]
}

@test "an extra branch policy is warned about and kept" {
  export GH_POLICIES='{"branch_policies":[{"id":1,"name":"main","type":"branch"},{"id":2,"name":"release/*","type":"branch"}]}'
  run bash "$SCRIPT" --apply
  [ "$status" -eq 0 ]
  [[ "$output" == *"warning: infra-apply-apps also has the branch policies: release/*"* ]]
  run ! grep -q -- '-X DELETE' "$GH_LOG"
}

@test "secrets are named, never set" {
  run bash "$SCRIPT" --apply
  [[ "$output" == *"gh secret set APPLY_WIF_PROVIDER --env infra-apply-apps -R example-owner/example-repo"* ]]
  [[ "$output" == *"gh secret set APPLY_SA --env infra-apply-prod -R example-owner/example-repo"* ]]
  [[ "$output" == *applier_workload_identity_provider* && "$output" == *applier_service_account* ]]
  run ! grep -q '^secret ' "$GH_LOG"
}

@test "an unreadable branch policy list (403) stops --apply and is flagged in a dry run" {
  export GH_FAIL="infra-apply-apps/deployment-branch-policies"
  run bash "$SCRIPT" --apply
  [ "$status" -ne 0 ]
  [[ "$output" == *"deployment-branch-policies failed"* && "$output" == *"Validation Failed: boom"* ]]
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [[ "$output" == *"cannot read branch policies of infra-apply-apps"* ]]
}

@test "a main policy of another type is an extra policy, and the branch policy is still created" {
  export GH_POLICIES='{"branch_policies":[{"id":1,"name":"main","type":"tag"}]}'
  run bash "$SCRIPT" --apply
  [ "$status" -eq 0 ]
  grep -q -- '-X POST .*environments/infra-apply-apps/deployment-branch-policies' "$GH_LOG"
  [[ "$output" == *"infra-apply-apps also has the branch policies: main"* ]]
}
