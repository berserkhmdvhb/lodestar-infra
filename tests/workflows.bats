#!/usr/bin/env bats
# Static checks of the per-root CI jobs: each job reads only its own root's secrets and variables.
# The apps jobs are `plan` and `drift`, the production jobs are `plan-prod` and `drift-prod`.

bats_require_minimum_version 1.5.0

setup() {
  ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
}

# usage: job <workflow-file> <job-id>: prints that job's block
job() { awk -v id="  $2:" '$0 == id {on=1; print; next} /^  [A-Za-z0-9_-]+:/ {on=0} on' "$ROOT/.github/workflows/$1"; }

# usage: refs <block>: every secrets.X / vars.X name, one per line
refs() { grep -oE '(secrets|vars)\.[A-Za-z0-9_]+' <<<"$1" | sort -u; }

@test "the production jobs exist" {
  [ -n "$(job plan.yml plan-prod)" ]
  [ -n "$(job drift.yml drift-prod)" ]
  grep -q 'name: Plan envs/prod' <<<"$(job plan.yml plan-prod)"
  grep -q 'name: Drift envs/prod' <<<"$(job drift.yml drift-prod)"
}

@test "each production job reads only TF_PROD_* secrets and variables" {
  for spec in plan.yml:plan-prod drift.yml:drift-prod; do
    r="$(refs "$(job "${spec%%:*}" "${spec##*:}")")"
    [ -n "$r" ]
    run ! grep -vE '^(secrets|vars)\.TF_PROD_[A-Z_]+$' <<<"$r"
  done
}

@test "each apps job reads no TF_PROD_* value" {
  for spec in plan.yml:plan drift.yml:drift; do
    b="$(job "${spec%%:*}" "${spec##*:}")"
    [ -n "$b" ]
    run ! grep -q 'TF_PROD' <<<"$b"
  done
}

@test "the production jobs authenticate with the production planner" {
  for spec in plan.yml:plan-prod drift.yml:drift-prod; do
    b="$(job "${spec%%:*}" "${spec##*:}")"
    grep -q 'workload_identity_provider: ${{ secrets.TF_PROD_CI_WIF_PROVIDER }}' <<<"$b"
    grep -q 'service_account: ${{ secrets.TF_PROD_CI_SA }}' <<<"$b"
  done
}

@test "the production jobs check every secret they use before planning" {
  for spec in plan.yml:plan-prod drift.yml:drift-prod; do
    b="$(job "${spec%%:*}" "${spec##*:}")"
    for n in $(refs "$b" | sed 's/^[a-z]*\.//'); do
      [ "$(grep -c "^          ${n}: \${{ \(secrets\|vars\).${n} }}" <<<"$b")" -ge 1 ]
      grep -qE "^ +(for name in \\\\)?.*\b${n}\b" <<<"$(sed -n '/for name in/,/; do/p' <<<"$b")"
    done
  done
}

@test "no dynamic secrets lookup, no fallback expression, no reusable workflow, no environment" {
  for f in plan.yml drift.yml; do
    run ! grep -E '^ +environment:' "$ROOT/.github/workflows/$f"
  done
  for f in plan.yml drift.yml apply.yml; do
    run ! grep -E 'secrets\[|secrets: inherit|workflow_call|^ +uses: \./' "$ROOT/.github/workflows/$f"
    run ! grep -E '\$\{\{[^}]*(secrets|vars)\.[^}]*(&&|\|\|)[^}]*\}\}|\$\{\{[^}]*(&&|\|\|)[^}]*(secrets|vars)\.[^}]*\}\}' "$ROOT/.github/workflows/$f"
  done
}

@test "the production plan masks the services leaves and plans envs/prod" {
  b="$(job plan.yml plan-prod)"
  grep -q 'TF_VAR_services: ${{ secrets.TF_PROD_SERVICES }}' <<<"$b"
  grep -q 'CI_MASK_JSON: TF_VAR_services' <<<"$b"
  grep -q 'CI_PLAN_DIR: envs/prod' <<<"$b"
  b="$(job drift.yml drift-prod)"
  grep -q 'CI_MASK_JSON: TF_VAR_services' <<<"$b"
  grep -q 'CI_PLAN_DIR: envs/prod' <<<"$b"
}

@test "each plan job runs its own path filter, and the workflow triggers on both roots" {
  grep -q 'scripts/ci-changed.sh apps' <<<"$(job plan.yml plan)"
  grep -q 'scripts/ci-changed.sh prod' <<<"$(job plan.yml plan-prod)"
  grep -q '"bootstrap/prod/\*\*"' "$ROOT/.github/workflows/plan.yml"
  grep -q '"envs/\*\*"' "$ROOT/.github/workflows/plan.yml"
}

@test "each drift job has its own issue title" {
  grep -qx '          TITLE: Drift detected in envs/apps' <<<"$(job drift.yml drift)"
  grep -qx '          TITLE: Drift detected in envs/prod' <<<"$(job drift.yml drift-prod)"
  for spec in drift:apps drift-prod:prod; do
    grep -qF -- "--author 'github-actions[bot]'" <<<"$(job drift.yml "${spec%%:*}")"
  done
}

@test "drift-prod has no path filter, and the plan jobs fetch two commits and fail on a git error" {
  run ! grep -q 'ci-changed' <<<"$(job drift.yml drift-prod)"
  for j in plan plan-prod; do
    b="$(job plan.yml "$j")"
    grep -q 'fetch-depth: 2' <<<"$b"
    grep -q 'shell: bash' <<<"$b"
    grep -q 'git diff --no-renames' <<<"$b"
  done
}

@test "both prod jobs pass and check the node locations variable" {
  for spec in plan.yml:plan-prod drift.yml:drift-prod; do
    b="$(job "${spec%%:*}" "${spec##*:}")"
    grep -q 'TF_VAR_node_locations: ${{ vars.TF_PROD_NODE_LOCATIONS }}' <<<"$b"
    grep -q 'TF_PROD_NODE_LOCATIONS: ${{ vars.TF_PROD_NODE_LOCATIONS }}' <<<"$b"
    grep -q 'TF_PROD_NODE_LOCATIONS; do' <<<"$b"
  done
}

# apply.yml (design 5): plan as the planner, the owner approves through infra-apply-<root>, apply as the applier.
A="apply.yml"

# usage: ids <workflow-file>: every job id
ids() { awk '/^jobs:/ {on=1; next} on && /^  [A-Za-z0-9_-]+:$/ {sub(/^  /, ""); sub(/:$/, ""); print}' "$ROOT/.github/workflows/$1"; }

# usage: job_if <block>: the job-level `if:` line
job_if() { grep -m1 -E '^    if: ' <<<"$1"; }

# usage: step <block> <name>: the step named <name> (up to the next step)
step() { awk -v n="      - name: $2" '$0 == n {on=1; print; next} /^      - / {on=0} on' <<<"$1"; }

# usage: tfvars <block>: the unique TF_VAR_* env lines
tfvars() { grep -E '^ +TF_VAR_[a-z_]+: ' <<<"$1" | sed 's/^ *//' | sort -u; }

@test "apply.yml: push to main on the root paths and a dispatch with the 5 inputs; never pull_request" {
  f="$ROOT/.github/workflows/$A"
  on="$(awk '/^on:/ {on=1; next} /^[a-z]/ {on=0} on' "$f")"
  [ "$(grep -E '^  [a-z_]+:' <<<"$on" | tr -d ' \n')" = "push:workflow_dispatch:" ]
  run ! grep -qE 'pull_request|github\.event\.pull_request|github\.head_ref' <<<"$(grep -v '^#' "$f")"
  grep -qx '  push:' <<<"$on"
  grep -qx '    branches: \[main\]' <<<"$on"
  for p in 'envs/apps/\*\*' 'envs/prod/\*\*' 'bootstrap/\*\*' 'modules/\*\*' 'scripts/ci-\*\.sh' 'scripts/lib-redact\.sh'; do
    grep -qE "^      - \"${p}\"$" <<<"$on"
  done
  [ "$(grep -cE '^      [a-z_]+:$' <<<"$(sed -n '/^    inputs:/,$p' <<<"$on")")" -eq 5 ]
  for i in root mode allow_destroy allow_privileged_iam allow_identity_change; do grep -qx "      ${i}:" <<<"$on"; done
  grep -A6 -x '      mode:' <<<"$on" | grep -qx '        default: plan'
  for i in allow_destroy allow_privileged_iam allow_identity_change; do
    grep -A4 -x "      ${i}:" <<<"$on" | grep -qx '        default: false'
  done
}

@test "apply.yml: the apply jobs are the only ones with an environment and actions: write" {
  [ "$(ids "$A" | tr '\n' ' ')" = "disabled bootstrap-reminder comment-bootstrap plan-apps comment-plan-apps plan-prod comment-plan-prod apply-apps report-apps apply-prod report-prod " ]
  for j in $(ids "$A"); do
    b="$(job "$A" "$j")"
    case "$j" in
      apply-apps | apply-prod)
        grep -qx "    environment: infra-apply-${j#apply-}" <<<"$b"
        grep -qx '      actions: write' <<<"$b" ;;
      *)
        run ! grep -qE '^ +environment:|actions: write' <<<"$b" ;;
    esac
  done
  [ "$(grep -c 'environment:' "$ROOT/.github/workflows/$A")" -eq 2 ]
  grep -qx 'permissions: {}' "$ROOT/.github/workflows/$A"
}

@test "apply.yml: pull-requests: write and issues: write only on the jobs that comment and open issues" {
  for j in $(ids "$A"); do
    b="$(job "$A" "$j")"
    if grep -q 'gh pr comment' <<<"$b"; then grep -qx '      pull-requests: write' <<<"$b"
    else run ! grep -q 'pull-requests:' <<<"$b"; fi
    if grep -q 'gh issue' <<<"$b"; then grep -qx '      issues: write' <<<"$b"
    else run ! grep -q 'issues:' <<<"$b"; fi
  done
  for j in disabled bootstrap-reminder; do run ! grep -qE 'id-token|write' <<<"$(job "$A" "$j")"; done
}

@test "apply.yml: APPLY_ENABLED unset runs only the notice job, plan runs no apply job" {
  [ "$(job_if "$(job "$A" disabled)")" = "    if: vars.APPLY_ENABLED != 'true' && vars.APPLY_ENABLED != 'plan'" ]
  grep -q 'echo "::notice::' <<<"$(job "$A" disabled)"
  [ "$(grep -c '^      - ' <<<"$(job "$A" disabled)")" -eq 1 ]
  for j in bootstrap-reminder plan-apps plan-prod; do
    grep -qF "(vars.APPLY_ENABLED == 'true' || vars.APPLY_ENABLED == 'plan')" <<<"$(job_if "$(job "$A" "$j")")"
  done
  for j in apply-apps apply-prod; do
    grep -qF "vars.APPLY_ENABLED == 'true'" <<<"$(job_if "$(job "$A" "$j")")"
    run ! grep -qF "'plan'" <<<"$(job_if "$(job "$A" "$j")")"
  done
}

@test "apply.yml: no upload with mode=plan, APPLY_ENABLED other than true, or no changes" {
  for r in apps prod; do
    s="$(step "$(job "$A" "plan-${r}")" "Upload the encrypted plan")"
    grep -q 'uses: actions/upload-artifact@' <<<"$s"
    i="$(grep -E '^        if: ' <<<"$s")"
    grep -qF "steps.plan.outputs.exitcode == '2'" <<<"$i"
    grep -qF "vars.APPLY_ENABLED == 'true'" <<<"$i"
    grep -qF "(github.event_name == 'push' || inputs.mode == 'apply')" <<<"$i"
    run ! grep -qE 'always\(\)|\|\| *true' <<<"$i"
    grep -qx "          name: tfplan-${r}-\${{ github.run_id }}" <<<"$s"
    grep -qx '          retention-days: 2' <<<"$s"
    [ "$(grep -c 'upload-artifact' <<<"$(job "$A" "plan-${r}")")" -eq 1 ]
  done
  [ "$(grep -c 'upload-artifact' "$ROOT/.github/workflows/$A")" -eq 2 ]
}

@test "apply.yml: the allow_* inputs are read only on a dispatch" {
  f="$ROOT/.github/workflows/$A"
  [ "$(grep -c 'inputs\.allow_' "$f")" -eq 6 ]
  run ! grep -vE "^          ALLOW_[A-Z_]+: \\$\{\{ github.event_name == 'workflow_dispatch' && inputs\.allow_[a-z_]+ \|\| false \}\}$" <<<"$(grep 'inputs\.allow_' "$f")"
  for r in apps prod; do
    s="$(step "$(job "$A" "plan-${r}")" "Policy checks (summary only)")"
    for v in destroy privileged_iam identity_change; do grep -q "inputs.allow_${v} " <<<"$s"; done
  done
}

@test "apply.yml: no concurrency group anywhere, and apply-prod waits for apps" {
  run ! grep -qE '^ *(concurrency|cancel-in-progress):' "$ROOT/.github/workflows/$A"
  b="$(job "$A" apply-prod)"
  grep -qx '    needs: \[plan-apps, plan-prod, apply-apps\]' <<<"$b"
  i="$(job_if "$b")"
  grep -qF '!cancelled()' <<<"$i"
  grep -qF "(needs.apply-apps.outputs.result == 'applied' || needs.apply-apps.outputs.result == 'superseded' || needs.apply-apps.result == 'skipped')" <<<"$i"
  grep -qF "(needs.plan-apps.result == 'success' || needs.plan-apps.result == 'skipped')" <<<"$i"
  grep -qF "needs.plan-prod.outputs.uploaded == 'true'" <<<"$i"
  run ! grep -qE 'always\(\)|failure' <<<"$i"
  b="$(job "$A" apply-apps)"
  grep -qx '    needs: plan-apps' <<<"$b"
  grep -qF "needs.plan-apps.outputs.uploaded == 'true'" <<<"$(job_if "$b")"
}

@test "apply.yml: timeouts are 15 minutes to plan and 90 to apply" {
  for r in apps prod; do
    grep -qx '    timeout-minutes: 15' <<<"$(job "$A" "plan-${r}")"
    grep -qx '    timeout-minutes: 90' <<<"$(job "$A" "apply-${r}")"
  done
}

@test "the TF_VAR_* env of each root is identical in plan.yml, drift.yml and every apply.yml step" {
  for spec in apps:plan:drift prod:plan-prod:drift-prod; do
    IFS=: read -r r p d <<<"$spec"
    want="$(tfvars "$(job plan.yml "$p")")"
    [ "$(wc -l <<<"$want")" -ge 8 ]
    [ "$(tfvars "$(job drift.yml "$d")")" = "$want" ]
    for j in "plan-${r}" "apply-${r}"; do
      b="$(job "$A" "$j")"
      [ "$(tfvars "$b")" = "$want" ]
      n="$(grep -c '^      - ' <<<"$b")"
      for k in $(seq 1 "$n"); do
        s="$(awk -v k="$k" '/^      - / {i++} i == k' <<<"$b")"
        if grep -qE 'TF_VAR_|scripts/ci-(plan|plan-policy|apply)\.sh' <<<"$s"; then
          [ "$(tfvars "$s")" = "$want" ]
          grep -qE '^          REDACT_WIF_PROVIDER: ' <<<"$s"
          grep -qE '^          REDACT_SA: ' <<<"$s"
          if [ "$r" = prod ]; then grep -qx '          CI_MASK_JSON: TF_VAR_services' <<<"$s"; fi
        fi
      done
    done
  done
}

@test "no workflow passes TF_VAR_ci_* (the CI identities live in bootstrap), and no env root declares a ci_* variable" {
  run ! grep -n 'TF_VAR_ci_' "$ROOT"/.github/workflows/*.yml
  run ! grep -nE '^variable "ci_' "$ROOT"/envs/apps/*.tf "$ROOT"/envs/prod/*.tf
  run ! grep -nE 'TF_PROD_CI_GITHUB_|TF_PROD_CI_SUB_CLAIM_PREFIX' "$ROOT"/.github/workflows/*.yml
  out="$(grep -hE 'TF_CI_GITHUB_|TF_CI_SUB_CLAIM_PREFIX' "$ROOT"/.github/workflows/*.yml \
    | grep -vxE '          REDACT_CI_(SUB_CLAIM_PREFIX|GITHUB_REPO_ID|GITHUB_REPOSITORY): \$\{\{ secrets\.TF_CI_(SUB_CLAIM_PREFIX|GITHUB_REPO_ID|GITHUB_REPOSITORY) \}\}' || true)"
  [ -z "$out" ] || { echo "unexpected: $out"; return 1; }
  for f in plan.yml drift.yml; do
    grep -q 'secrets.GCP_CI_WIF_PROVIDER' "$ROOT/.github/workflows/$f"
    grep -q 'secrets.TF_PROD_CI_SA' "$ROOT/.github/workflows/$f"
  done
}

@test "every apps step that runs a CI script masks the infra repo's prefix, id and name (REDACT_CI_*), outside the gates" {
  for spec in plan.yml:plan drift.yml:drift apply.yml:plan-apps apply.yml:apply-apps; do
    b="$(job "${spec%%:*}" "${spec##*:}")"
    run ! grep -qE 'TF_CI_' <<<"$(sed -n '/for name in/,/; do/p' <<<"$b")"
    n="$(grep -c '^      - ' <<<"$b")"
    hit=0
    for k in $(seq 1 "$n"); do
      st="$(awk -v k="$k" '/^      - / {i++} i == k' <<<"$b")"
      if grep -qE 'scripts/ci-(plan|plan-policy|apply)\.sh' <<<"$st"; then
        hit=1
        for v in SUB_CLAIM_PREFIX GITHUB_REPO_ID GITHUB_REPOSITORY; do
          grep -qx "          REDACT_CI_${v}: \${{ secrets.TF_CI_${v} }}" <<<"$st" || { echo "${spec}: a step lacks REDACT_CI_${v}"; return 1; }
        done
      fi
    done
    [ "$hit" -eq 1 ]
  done
}

@test "apply.yml: plan jobs use the planner, apply jobs check then use the applier's environment secrets" {
  for r in apps prod; do
    p="$(job "$A" "plan-${r}")"
    run ! grep -q 'APPLY_' <<<"$(grep -v 'APPLY_ENABLED' <<<"$p")"
    b="$(job "$A" "apply-${r}")"
    grep -q 'workload_identity_provider: ${{ secrets.APPLY_WIF_PROVIDER }}' <<<"$b"
    grep -q 'service_account: ${{ secrets.APPLY_SA }}' <<<"$b"
    c="$(step "$b" "Check that the applier is configured")"
    grep -qx '          APPLY_WIF_PROVIDER: ${{ secrets.APPLY_WIF_PROVIDER }}' <<<"$c"
    grep -qx '          APPLY_SA: ${{ secrets.APPLY_SA }}' <<<"$c"
    grep -qE '^          for name in APPLY_WIF_PROVIDER APPLY_SA ' <<<"$c"
    grep -q 'echo "::error::not configured:${missing}' <<<"$c"
    grep -q 'exit 1' <<<"$c"
    cfg="$(grep -n 'name: Check that the applier is configured' <<<"$b" | cut -d: -f1)"
    auth="$(grep -n 'uses: google-github-actions/auth@' <<<"$b" | cut -d: -f1)"
    [ "$cfg" -lt "$auth" ]
  done
  grep -q 'workload_identity_provider: ${{ secrets.GCP_CI_WIF_PROVIDER }}' <<<"$(job "$A" plan-apps)"
  grep -q 'workload_identity_provider: ${{ secrets.TF_PROD_CI_WIF_PROVIDER }}' <<<"$(job "$A" plan-prod)"
}

@test "apply.yml: the apply verifies the plan's digest, deletes the artifact, and reports in the issue" {
  for r in apps prod; do
    b="$(job "$A" "apply-${r}")"
    grep -qx "          name: tfplan-${r}-\${{ github.run_id }}" <<<"$(step "$b" "Download the encrypted plan")"
    grep -qx "          PLAN_SHA256: \${{ needs.plan-${r}.outputs.sha256 }}" <<<"$b"
    grep -q 'scripts/ci-apply.sh "${RUNNER_TEMP}/artifact/'"${r}"'.tfplan" "${PLAN_SHA256}"' <<<"$b"
    grep -q 'init -no-color -input=false' <<<"$b"
    d="$(step "$b" "Delete the artifact")"
    grep -qx "        if: steps.apply.outcome == 'success'" <<<"$d"
    grep -q 'gh api -X DELETE' <<<"$d"
    grep -qx '      summary: ${{ steps.encode.outputs.summary }}' <<<"$b"
    grep -q "sha256=" <<<"$(job "$A" "plan-${r}")"
    grep -qx '      summary: ${{ steps.encode.outputs.summary }}' <<<"$(job "$A" "plan-${r}")"
    c="$(job "$A" "report-${r}")"
    grep -qx "    needs: apply-${r}" <<<"$c"
    grep -qx "          TITLE: Apply failed in envs/${r}" <<<"$c"
    grep -qF -- "--author 'github-actions[bot]'" <<<"$c"
    grep -q 'commits/${SHA}/pulls' <<<"$c"
    grep -qx "      SUMMARY: \${{ needs.apply-${r}.outputs.summary }}" <<<"$c"
    c="$(job "$A" "comment-plan-${r}")"
    grep -qx "    needs: plan-${r}" <<<"$c"
    grep -qF "needs.plan-${r}.outputs.uploaded == 'true'" <<<"$(job_if "$c")"
    grep -q 'commits/${SHA}/pulls' <<<"$c"
    grep -qx "          SUMMARY: \${{ needs.plan-${r}.outputs.summary }}" <<<"$c"
  done
}

@test "apply.yml: the bootstrap reminder only writes a notice and a summary" {
  b="$(job "$A" bootstrap-reminder)"
  grep -qF "github.event_name == 'push'" <<<"$(job_if "$b")"
  grep -qF "grep -qE '^(bootstrap|modules/(" <<<"$b"
  grep -q '::notice::bootstrap changed: apply by hand (docs/operations/ci-applies.md)' <<<"$b"
  grep -q 'GITHUB_STEP_SUMMARY' <<<"$b"
  run ! grep -qE 'auth@|tofu|gh ' <<<"$b"
}

@test "apply.yml: every action is pinned by commit SHA, and checkout keeps no credentials" {
  f="$ROOT/.github/workflows/$A"
  bad="$(grep -E '^ +(- )?uses: ' "$f" | grep -vE 'uses: [a-z0-9-]+/[a-z0-9-]+@[0-9a-f]{40} # v[0-9.]+$' || true)"
  [ -z "$bad" ]
  [ "$(grep -cE '^ +(- )?uses: ' "$f")" -ge 10 ]
  [ "$(grep -c 'uses: actions/checkout@' "$f")" -eq "$(grep -c 'persist-credentials: false' "$f")" ]
}

@test "apply.yml: no job with a cloud token holds a write-scoped token for PRs or issues" {
  for j in $(ids "$A"); do
    b="$(job "$A" "$j")"
    if grep -q 'id-token: write' <<<"$b"; then run ! grep -qE 'pull-requests: write|issues: write' <<<"$b"; fi
  done
  for j in comment-bootstrap comment-plan-apps comment-plan-prod report-apps report-prod; do
    b="$(job "$A" "$j")"
    run ! grep -qE 'id-token|contents:|actions:|uses:|tofu|scripts/' <<<"$b"
  done
  grep -q 'the state lock (-lock-timeout=5m) serialises applies, and' "$ROOT/.github/workflows/$A"
}

# usage: run_block <block> <step name>: the step's `run: |` script, unindented
run_block() { step "$1" "$2" | awk '/^        run: \|$/ {on=1; next} on' | sed 's/^          //'; }

@test "apply.yml: every plan and apply job runs only on main" {
  for j in plan-apps plan-prod apply-apps apply-prod; do
    grep -qE "^    if: github.ref == 'refs/heads/main' && " <<<"$(job "$A" "$j")"
  done
}

@test "apply.yml: a bootstrap-only merge plans no env root, and its reminder is commented by a job without cloud credentials" {
  for r in apps prod; do
    l="$(grep 'scripts/ci-changed.sh' <<<"$(job "$A" "plan-${r}")")"
    grep -qF "| { grep -v '^bootstrap/' || true; } | scripts/ci-changed.sh ${r}" <<<"$l"
    pipe="${l#*HEAD | }"
    out="$BATS_TEST_TMPDIR/o"
    : > "$out"; (cd "$ROOT" && printf '%s\n' bootstrap/prod/main.tf bootstrap/main.tf | GITHUB_OUTPUT="$out" GITHUB_EVENT_NAME=push bash -o pipefail -c "$pipe")
    grep -qx 'run=false' "$out"
    : > "$out"; (cd "$ROOT" && printf '%s\n' bootstrap/prod/main.tf modules/x/main.tf | GITHUB_OUTPUT="$out" GITHUB_EVENT_NAME=push bash -o pipefail -c "$pipe")
    grep -qx 'run=true' "$out"
  done
  b="$(job "$A" comment-bootstrap)"
  grep -qx '    needs: bootstrap-reminder' <<<"$b"
  grep -qF "needs.bootstrap-reminder.outputs.changed == 'true'" <<<"$(job_if "$b")"
  grep -q 'gh pr comment "${pr}" --body "bootstrap changed: apply by hand (docs/operations/ci-applies.md)"' <<<"$b"
  grep -q 'echo "changed=true" >> "${GITHUB_OUTPUT}"' <<<"$(job "$A" bootstrap-reminder)"
}

@test "apply.yml: a failed artifact delete warns and never fails the apply" {
  for r in apps prod; do
    d="$(step "$(job "$A" "apply-${r}")" "Delete the artifact")"
    grep -qx '        continue-on-error: true' <<<"$d"
    [ "$(grep -c '::warning::' <<<"$d")" -eq 2 ]
  done
}

@test "apply.yml: the apply result output maps the apply step's outcome" {
  for r in apps prod; do
    b="$(job "$A" "apply-${r}")"
    grep -qx '      result: ${{ steps.result.outputs.result }}' <<<"$b"
    grep -qx '        if: always()' <<<"$(step "$b" "Record the apply result")"
    code="$(run_block "$b" "Record the apply result")"
    for c in success:applied failure:failed cancelled:failed skipped:not-run :not-run; do
      : > "$BATS_TEST_TMPDIR/o"
      APPLY="${c%%:*}" SUPERSEDED=false GITHUB_OUTPUT="$BATS_TEST_TMPDIR/o" bash -e -c "$code"
      grep -qx "result=${c##*:}" "$BATS_TEST_TMPDIR/o"
    done
    : > "$BATS_TEST_TMPDIR/o"
    APPLY=skipped SUPERSEDED=true BY=abc1234 RUNNER_TEMP="$BATS_TEST_TMPDIR" GITHUB_OUTPUT="$BATS_TEST_TMPDIR/o" bash -e -c "$code"
    grep -qx 'result=superseded' "$BATS_TEST_TMPDIR/o"
    grep -qx "superseded by abc1234, a later change to envs/${r}; its run plans this root (check that run's status)" "$BATS_TEST_TMPDIR/summary.md"
  done
}

@test "apply.yml: the report job opens an issue only for a failed apply, and names rejections and cancellations" {
  for r in apps prod; do
    b="$(job "$A" "report-${r}")"
    grep -qF "always() && needs.apply-${r}.result != 'skipped'" <<<"$(job_if "$b")"
    grep -qx "        if: steps.decide.outputs.issue != 'none'" <<<"$(step "$b" "Open, update or close the apply issue")"
    code="$(run_block "$b" "Decide what to report")"
    for c in "superseded:success:none:superseded" "applied:success:close:applied and verified" "applied:cancelled:close:applied and verified" \
      "failed:failure:open:apply failed" "failed:cancelled:open:apply failed" \
      "not-run:failure:none:the apply did not run" "not-run:cancelled:none:cancelled" \
      ":cancelled:none:cancelled" ":failure:none:rejected"; do
      IFS=: read -r apply jobr issue heading <<<"$c"
      : > "$BATS_TEST_TMPDIR/o"
      APPLY="$apply" JOB="$jobr" GITHUB_OUTPUT="$BATS_TEST_TMPDIR/o" bash -e -c "$code"
      grep -qx "issue=${issue}" "$BATS_TEST_TMPDIR/o"
      grep -q "^heading=${heading}" "$BATS_TEST_TMPDIR/o"
    done
    APPLY=bogus JOB=success GITHUB_OUTPUT="$BATS_TEST_TMPDIR/o" run bash -e -c "$code"
    [ "$status" -ne 0 ]
  done
}

@test "apply.yml: each apply job checks for a later change to its root before anything else, and skips if superseded" {
  for r in apps prod; do
    b="$(job "$A" "apply-${r}")"
    first="$(grep -m3 -E '^      - (name|uses):' <<<"$b")"
    [ "$(sed -n 1p <<<"$first")" = "      - uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1" ]
    [ "$(sed -n 2p <<<"$first")" = "      - name: Check out this run's commit" ]
    [ "$(sed -n 3p <<<"$first")" = "      - name: Check that no later commit on main supersedes this apply" ]
    co="$(grep -A4 -F 'uses: actions/checkout@' <<<"$b")"
    grep -qx '          ref: main' <<<"$co"
    grep -qx '          fetch-depth: 0' <<<"$co"
    grep -qx '          persist-credentials: false' <<<"$co"
    [ "$(grep -c 'uses: actions/checkout@' <<<"$b")" -eq 1 ]
    d="$(step "$b" "Check out this run's commit")"
    run ! grep -q '        if:' <<<"$d"
    grep -qx '          git checkout --quiet --detach "${SHA}"' <<<"$d"
    grep -qF 'if [[ "$(git rev-parse HEAD)" != "${SHA}" ]]; then' <<<"$d"
    grep -qx '          SHA: ${{ github.sha }}' <<<"$d"
    sc="$(step "$b" "Check that no later commit on main supersedes this apply")"
    run ! grep -qE 'git fetch|extraheader' <<<"$b"
    grep -qx "          scripts/ci-superseded.sh ${r} \"\${SHA}\" origin/main" <<<"$sc"
    for n in "Check that the applier is configured" "Download the encrypted plan" "Install OpenTofu (the pinned release only)" \
      "Init, apply and verify (summary only)"; do
      grep -qx "        if: steps.superseded.outputs.superseded == 'false'" <<<"$(step "$b" "$n")"
    done
    grep -A1 -F 'uses: google-github-actions/auth@' <<<"$b" | grep -qx "        if: steps.superseded.outputs.superseded == 'false'"
  done
  grep -qx '      - ".github/workflows/plan.yml"' <<<"$(awk '/^on:/ {on=1; next} /^[a-z]/ {on=0} on' "$ROOT/.github/workflows/$A")"
}

@test "apply.yml: every path the superseded filter counts for a root starts its own run (on.push.paths)" {
  on="$(awk '/^on:/ {on=1; next} /^[a-z]/ {on=0} on' "$ROOT/.github/workflows/$A")"
  mapfile -t globs < <(sed -n '/^    paths:/,/^  [a-z]/p' <<<"$on" | sed -nE 's/^      - "(.*)"$/\1/p')
  [ "${#globs[@]}" -ge 5 ]
  mapfile -t files < <(cd "$ROOT" && git ls-files; printf '%s\n' envs/apps/new/deep.tf envs/prod/x.tf bootstrap/prod/x.tf \
    modules/new/x.tf scripts/ci-plan.sh scripts/ci-changed.sh scripts/lib-redact.sh scripts/ci-plan-policy.sh \
    scripts/ci-plan-encrypted.sh .github/workflows/plan.yml .github/workflows/apply.yml)
  uncovered=()
  for f in "${files[@]}"; do
    counted=0
    for r in apps prod; do
      : > "$BATS_TEST_TMPDIR/o"
      if [[ "$f" != bootstrap/* ]]; then
        printf '%s\n' "$f" | GITHUB_OUTPUT="$BATS_TEST_TMPDIR/o" GITHUB_EVENT_NAME=push "$ROOT/scripts/ci-changed.sh" "$r"
      fi
      if grep -qx 'run=true' "$BATS_TEST_TMPDIR/o"; then counted=1; fi
    done
    [ "$counted" -eq 1 ] || continue
    hit=0
    for g in "${globs[@]}"; do
      # GitHub's ** matches any depth; a single * does not cross a /
      re="$(sed -e 's/[.]/\\./g' -e 's/[*][*]/@@/g' -e 's/[*]/[^\/]*/g' -e 's/@@/.*/g' <<<"$g")"
      if [[ "$f" =~ ^${re}$ ]]; then hit=1; break; fi
    done
    [ "$hit" -eq 1 ] || uncovered+=("$f")
  done
  if [ "${#uncovered[@]}" -gt 0 ]; then printf 'not in on.push.paths: %s\n' "${uncovered[@]}"; false; fi
}

@test "apply.yml: apply-prod notes, without blocking, that apps was superseded" {
  grep -qx '      superseded_by: ${{ steps.superseded.outputs.by }}' <<<"$(job "$A" apply-apps)"
  n="$(step "$(job "$A" apply-prod)" "Note when apps was superseded")"
  grep -qx "        if: steps.superseded.outputs.superseded == 'false' && needs.apply-apps.outputs.result == 'superseded'" <<<"$n"
  grep -qx '          BY: ${{ needs.apply-apps.outputs.superseded_by }}' <<<"$n"
  grep -q '::notice::apps was superseded by ${BY}; approve prod after that run has applied apps' <<<"$n"
  grep -q 'GITHUB_STEP_SUMMARY' <<<"$n"
  run ! grep -q 'exit' <<<"$n"
}

@test "apply.yml: the bootstrap reminder covers every module the bootstrap roots call, and each starts a run" {
  mapfile -t mods < <(cd "$ROOT" && sed -nE 's#^ *source *= *"(\.\./)+modules/([^/"]+)/?"$#\2#p' bootstrap/*.tf bootstrap/prod/*.tf | sort -u)
  [ "${#mods[@]}" -ge 4 ]
  l="$(grep -F 'git diff --no-renames --name-only HEAD^1 HEAD | grep -qE' <<<"$(job "$A" bootstrap-reminder)")"
  re="$(sed -nE "s/.*grep -qE '([^']+)'.*/\1/p" <<<"$l")"
  [ -n "$re" ]
  on="$(awk '/^on:/ {on=1; next} /^[a-z]/ {on=0} on' "$ROOT/.github/workflows/$A")"
  mapfile -t globs < <(sed -n '/^    paths:/,/^  [a-z]/p' <<<"$on" | sed -nE 's/^      - "(.*)"$/\1/p')
  for f in bootstrap/x.tf bootstrap/prod/x.tf $(for m in "${mods[@]}"; do printf 'modules/%s/main.tf modules/%s/roles/apps.json ' "$m" "$m"; done); do
    grep -qE "$re" <<<"$f" || { echo "the reminder misses $f"; return 1; }
    hit=0
    for g in "${globs[@]}"; do
      gre="$(sed -e 's/[.]/\\./g' -e 's/[*][*]/@@/g' -e 's/[*]/[^\/]*/g' -e 's/@@/.*/g' <<<"$g")"
      if [[ "$f" =~ ^${gre}$ ]]; then hit=1; break; fi
    done
    [ "$hit" -eq 1 ] || { echo "not in on.push.paths: $f"; return 1; }
  done
  for f in modules/gcp-gke/main.tf envs/apps/main.tf; do
    run ! grep -qE "$re" <<<"$f"
  done
}

@test "apply.yml: a guard-blocked merge comments its sanitised hit lines, from a job that holds only pull-requests: write" {
  mkdir -p "$BATS_TEST_TMPDIR/w/scripts" "$BATS_TEST_TMPDIR/bin"
  cat > "$BATS_TEST_TMPDIR/w/scripts/ci-plan-policy.sh" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' 'Plan: 0 to add, 1 to change, 0 to destroy, 0 to replace.' '```text' '- identity: module.github_wif["***"].x (update)' '- destroy: google_y.z (delete)' '```' >> "$2"
exit "${STUB_CODE}"
STUB
  chmod +x "$BATS_TEST_TMPDIR/w/scripts/ci-plan-policy.sh"
  cat > "$BATS_TEST_TMPDIR/bin/gh" <<'STUB'
#!/usr/bin/env bash
if [[ "$1" == api ]]; then echo 7; exit 0; fi
while [[ $# -gt 0 ]]; do if [[ "$1" == --body-file ]]; then cp "$2" "$GH_BODY"; fi; shift; done
STUB
  chmod +x "$BATS_TEST_TMPDIR/bin/gh"
  for r in apps prod; do
    b="$(job "$A" "plan-${r}")"
    grep -qx '      guards: ${{ steps.policy.outputs.guards }}' <<<"$b"
    grep -qx '        id: policy' <<<"$(step "$b" "Policy checks (summary only)")"
    code="$(run_block "$b" "Policy checks (summary only)")"
    for c in 0 3; do
      : > "$BATS_TEST_TMPDIR/o"; : > "$BATS_TEST_TMPDIR/s"; : > "$BATS_TEST_TMPDIR/summary.md"
      (cd "$BATS_TEST_TMPDIR/w" && STUB_CODE="$c" RUNNER_TEMP="$BATS_TEST_TMPDIR" GITHUB_OUTPUT="$BATS_TEST_TMPDIR/o" \
        GITHUB_STEP_SUMMARY="$BATS_TEST_TMPDIR/s" bash -e -o pipefail -c "$code") || [ "$?" -eq "$c" ]
      if [ "$c" -eq 0 ]; then run ! grep -q '^guards=' "$BATS_TEST_TMPDIR/o"; fi
    done
    guards="$(sed -n 's/^guards=//p' "$BATS_TEST_TMPDIR/o")"
    [ "$(base64 -d <<<"$guards")" = "$(printf '%s\n' '- identity: module.github_wif["***"].x (update)' '- destroy: google_y.z (delete)')" ]
    c="$(job "$A" "comment-plan-${r}")"
    grep -qF "needs.plan-${r}.outputs.guards != ''" <<<"$(job_if "$c")"
    grep -qF '!cancelled()' <<<"$(job_if "$c")"
    [ "$(sed -n '/^    permissions:/,/^    steps:/p' <<<"$c" | sed '1d;$d')" = "      pull-requests: write" ]
    cc="$(run_block "$c" "Comment the plan on the merged PR")"
    GUARDS="$guards" SUMMARY="" GH_BODY="$BATS_TEST_TMPDIR/body" RUNNER_TEMP="$BATS_TEST_TMPDIR" RUN_URL=https://example.invalid/run \
      PATH="$BATS_TEST_TMPDIR/bin:$PATH" bash -e -o pipefail -c "$cc"
    [ "$(cat "$BATS_TEST_TMPDIR/body")" = "$(printf '%s\n' "### envs/${r}: blocked by a policy guard, nothing to approve" '' '```text' \
      '- identity: module.github_wif["***"].x (update)' '- destroy: google_y.z (delete)' '```' '' \
      'Read each hit, then dispatch with the matching allow_* input to proceed: https://example.invalid/run')" ]
    GUARDS="" SUMMARY="$(printf 'S' | base64 -w0)" GH_BODY="$BATS_TEST_TMPDIR/body" RUNNER_TEMP="$BATS_TEST_TMPDIR" RUN_URL=u \
      PATH="$BATS_TEST_TMPDIR/bin:$PATH" bash -e -o pipefail -c "$cc"
    grep -qx "### envs/${r}: plan, waiting for approval" "$BATS_TEST_TMPDIR/body"
  done
}

@test "issue lookups filter by the bot's login: gh's --author takes github-actions[bot], app/github-actions matches nothing" {
  run grep -rn -- '--author app/' "$ROOT/.github/workflows"
  [ "$status" -eq 1 ]
  [ "$(grep -rhoF -- "--author 'github-actions[bot]'" "$ROOT/.github/workflows" | wc -l)" -eq 4 ]
}
