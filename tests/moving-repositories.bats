#!/usr/bin/env bats
# docs/operations/moving-repositories.md against the code: its plan counts are derived from the modules and roots, the
# transfer owner ID is wired in every root and every workflow job that sets the owner ID, the Actions allow-list is
# what the workflows use, and the removed repository-name input is gone.

bats_require_minimum_version 1.5.0

setup() {
  ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  DOC="$ROOT/docs/operations/moving-repositories.md"
}

# usage: resources <file> <type> <name>: how many such resources the module declares
resources() { grep -cE "^resource \"$2\" \"$3\" \{" "$1"; }

@test "bootstrap counts: the planner's and the applier's member and provider" {
  adds=$(( $(resources "$ROOT/modules/gcp-ci-planner/main.tf" google_service_account_iam_member wif_by_id) + $(resources "$ROOT/modules/gcp-ci-applier/main.tf" google_service_account_iam_member wif_by_id) ))
  changes=$(( $(resources "$ROOT/modules/gcp-ci-planner/main.tf" google_iam_workload_identity_pool_provider ci) + $(resources "$ROOT/modules/gcp-ci-applier/main.tf" google_iam_workload_identity_pool_provider applier) ))
  [ "$adds" -eq 2 ]
  [ "$changes" -eq 2 ]
  grep -qF "Plan: ${adds} to add, ${changes} to change, 0 to destroy." "$DOC"
  grep -qF "Plan: 0 to add, ${changes} to change, 0 to destroy." "$DOC"
  [ "$(grep -cF "Plan: ${adds} to add, ${changes} to change, 0 to destroy." "$DOC")" -ge 2 ]
}

@test "envs/apps counts: members per environment and per drift environment, providers main plus drift" {
  envs="$(sed -n 's/^  environments = \[\(.*\)\]$/\1/p' "$ROOT/envs/apps/main.tf" | tr ',' '\n' | grep -c '"')"
  drift="$(sed -n 's/^.*drift_environments *= *\[\(.*\)\].*$/\1/p' "$ROOT/envs/apps/main.tf" | tr ',' '\n' | grep -c '"')"
  grep -qE 'enable_previews += false' "$ROOT/envs/apps/main.tf"
  grep -qE 'enable_drift += true' "$ROOT/envs/apps/main.tf"
  adds=$((envs + drift))
  changes=$((1 + drift))
  [ "$adds" -eq 5 ]
  grep -qF "Plan: ${adds} to add, ${changes} to change, 0 to destroy." "$DOC"
  grep -qF "Plan: 0 to add, ${changes} to change, 0 to destroy." "$DOC"
}

@test "envs/prod counts: per service one production member and one drift member, two providers" {
  main="$ROOT/envs/prod/main.tf"
  grep -qF 'environments               = ["production"]' "$main"
  grep -qF 'drift_environments         = ["production"]' "$main"
  grep -qE 'enable_previews += false' "$main"
  grep -qF 'Plan: 2 * S to add, 2 * S to change, 0 to destroy.' "$DOC"
  grep -qF 'Plan: 0 to add, 2 to change, 0 to destroy.` per swapped service' "$DOC" || grep -qF '0 to add, 2 to change, 0 to' "$DOC"
  s="$(grep -c '^    service_name ' "$ROOT/envs/prod/terraform.tfvars.example")"
  grep -qF "(${s} * 2 and ${s} * 2" "$DOC" || grep -qF "($((s * 2)) and $((s * 2)) for two)" "$DOC"
}

@test "the transfer owner ID and the subject inputs no longer exist in any root, module or example" {
  run ! grep -rnE 'transfer_owner_id|sub_claim_prefix' "$ROOT/bootstrap" "$ROOT/envs" "$ROOT/modules" --include=*.tf --include=*.hcl --include=*.example --include=*.md
  run ! grep -rnE 'principal://[^"]*/subject/' "$ROOT/modules/gcp-github-wif" "$ROOT/modules/gcp-ci-planner" "$ROOT/modules/gcp-ci-applier" --include=*.tf
  for m in gcp-github-wif gcp-ci-planner gcp-ci-applier; do
    run ! grep -qE 'variable "(github_transfer_owner_id|sub_claim_prefix)"' "$ROOT/modules/$m/variables.tf"
  done
}

@test "no subject member and no owner-ID list remain: every condition names the owner ID alone" {
  run ! grep -rnE 'repository_owner_id in|google_service_account_iam_member" "(wif|preview|drift)"' "$ROOT/modules" --include=main.tf
  grep -c "assertion.repository_owner_id=='" "$ROOT/modules/gcp-github-wif/main.tf" "$ROOT/modules/gcp-ci-planner/main.tf" "$ROOT/modules/gcp-ci-applier/main.tf" | grep -vq ':0$'
}

@test "the workflows pass none of the removed variables; their secrets only mask output" {
  run ! grep -nE 'TF_VAR_(github_transfer_owner_id|sub_claim_prefix|github_repository)' "$ROOT"/.github/workflows/*.yml
  out="$(grep -hE 'secrets\.(TF_GITHUB_TRANSFER_OWNER_ID|TF_SUB_CLAIM_PREFIX|TF_GITHUB_REPOSITORY)' "$ROOT"/.github/workflows/*.yml | grep -vE '^ +REDACT_[A-Z_]+: ' || true)"
  [ -z "$out" ] || { echo "unexpected: $out"; return 1; }
  for w in plan drift apply; do
    grep -qE '^ +REDACT_TRANSFER_OWNER_ID: \$\{\{ secrets\.TF_GITHUB_TRANSFER_OWNER_ID \}\}$' "$ROOT/.github/workflows/$w.yml"
    grep -qE '^ +REDACT_SUB_CLAIM_PREFIX: \$\{\{ secrets\.TF_SUB_CLAIM_PREFIX \}\}$' "$ROOT/.github/workflows/$w.yml"
  done
}

@test "the repository-name input is gone from the modules, envs/apps and the workflows" {
  run ! grep -rn 'TF_VAR_github_repository' "$ROOT/.github"
  run ! grep -rnE 'variable "github_repository"|tflint-ignore: terraform_unused_declarations' "$ROOT/modules" "$ROOT/envs/apps"
  run ! grep -rn 'github_repository' "$ROOT/modules" "$ROOT/envs/apps" --include=*.tf --include=*.hcl --include=*.example
  run ! grep -rn 'github_repository *=' "$ROOT/bootstrap/ci.tf" "$ROOT/bootstrap/prod/ci.tf" "$ROOT/envs/prod/main.tf"
}

@test "the Actions allow-list of the runbook is what the workflows use" {
  grep -h 'uses:' "$ROOT"/.github/workflows/*.yml | sed -E 's/^[[:space:]-]*uses:[[:space:]]*//; s/[[:space:]]*#.*//; s/@.*//' | grep -v '^\./' | sort -u | sed 's/$/@*/' > "$BATS_TEST_TMPDIR/want"
  [ "$(wc -l < "$BATS_TEST_TMPDIR/want")" -ge 5 ]
  awk '/^```text$/ { on = 1; next } /^```/ { on = 0 } on' "$DOC" > "$BATS_TEST_TMPDIR/have"
  diff "$BATS_TEST_TMPDIR/want" "$BATS_TEST_TMPDIR/have"
}

@test "the runbook has its ten steps, in order, and an index entry" {
  for n in 0 1 2 3 4 5 6 7 8 9; do grep -qE "^## ${n}\. " "$DOC" || { echo "missing step ${n}"; return 1; }; done
  grep -qF '](moving-repositories.md)' "$ROOT/docs/operations/README.md"
  grep -qF 'TF_GITHUB_REPOSITORY' "$DOC"
  grep -qF 'TF_SUB_CLAIM_PREFIX' "$DOC"
  grep -qF 'custom OIDC subject template' "$DOC"
}

@test "CI dispatches carry the allow inputs the workflow defines, and the swap follows each repository's move" {
  for i in allow_identity_change allow_privileged_iam; do
    grep -qE "^      $i:" "$ROOT/.github/workflows/apply.yml"
  done
  grep -qF -- '-f root=apps -f mode=apply -f allow_identity_change=true -f allow_privileged_iam=true' "$DOC"
  grep -qF 'dry run is therefore expected to end red' "$DOC"
  # the bootstrap swap comes before the service swap, and the transition is removed only after every repository has moved
  a="$(grep -n '^\*\*8a\. ' "$DOC" | cut -d: -f1)"
  b="$(grep -n '^\*\*8b\. ' "$DOC" | cut -d: -f1)"
  [ -n "$a" ] && [ -n "$b" ] && [ "$a" -lt "$b" ]
  grep -qF 'The transition is removed only when every repository' "$DOC"
  grep -qF 'The transition was removed after the December 2026 move' "$DOC"
  grep -qF 'parent of the commit that' "$DOC"
  ! grep -qF 'gh secret set TF_GITHUB_OWNER_ID' <(sed -n "1,$((b - 1))p" "$DOC")
}

@test "the rename test comes before the transfer, the merge gate and the stale-plan cleanup are in the runbook" {
  rn="$(grep -n '^## [0-9]*\. A rename test, before the transfer' "$DOC" | cut -d: -f1)"
  tr="$(grep -n '^## [0-9]*\. The transfer' "$DOC" | cut -d: -f1)"
  [ -n "$rn" ] && [ -n "$tr" ] && [ "$rn" -lt "$tr" ]
  grep -qF 'only the by-ID members' "$DOC"
  grep -qF "state list | grep -c '^module\\.applier\\[0\\]'" "$DOC"
  grep -qF "state list | grep -c '^module\\.ci_planner'" "$DOC"
  grep -qF 'rm -f bootstrap/moving.tfplan' "$DOC"
  grep -qF '[[ -f bootstrap/prod/terraform.tfvars ]]' "$DOC"
  grep -F "printf '" "$DOC" | grep -F '>> bootstrap/' | grep -vF "printf '\\nci_github_transfer" && return 1
  grep -F "printf '" "$DOC" | grep -F '>> envs/apps' | grep -vF "printf '\\ngithub_transfer" && return 1
  grep -qF 'export PATH="${PWD}/.tools/bin:${PATH}"' "$DOC"
  grep -qF 'use_default' "$DOC"
  b="$(grep -n '^\*\*8b\. ' "$DOC" | cut -d: -f1)"
  sed -n "${b},\$p" "$DOC" | grep -qF 'a rename test as in step 5: rename the service repository'
  true
  grep -qF 'Merge gate: L5.9 2a-2c ticked.' "$ROOT/docs/plans/2026-11-20-lodestar-infra-plan.md"
}

@test "the planner's subject term is anchored: the same pattern in the module, the tests and the runbook" {
  p="^repo:[^:]+:(pull_request|ref:refs/heads/main)\$"
  for f in modules/gcp-ci-planner/main.tf bootstrap/tests/bootstrap.tftest.hcl bootstrap/prod/tests/prod.tftest.hcl docs/operations/moving-repositories.md; do
    grep -qF "matches('${p}')" "$ROOT/$f" || { echo "missing in $f"; return 1; }
  done
  run ! grep -rF "matches(':(pull_request" "$ROOT/modules" "$ROOT/bootstrap" "$ROOT/docs"
}
