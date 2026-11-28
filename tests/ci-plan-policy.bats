#!/usr/bin/env bats
# scripts/ci-plan-policy.sh over hand-written `tofu show -json` fixtures (tests/fixtures/plans/*.json). Offline.
# Every fixture carries SENTINEL-VALUE-DO-NOT-PRINT in its attribute values; no path may print it.

bats_require_minimum_version 1.5.0

setup() {
  ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  SCRIPT="$ROOT/scripts/ci-plan-policy.sh"
  FX="$ROOT/tests/fixtures/plans"
  S="$BATS_TEST_TMPDIR/summary.md"
  : > "$S"
  unset ALLOW_DESTROY ALLOW_PRIVILEGED_IAM ALLOW_IDENTITY_CHANGE
}

# policy <fixture> [env...]: runs the script and asserts the sentinel is nowhere in stdout, stderr or the summary.
policy() {
  local f="$1"; shift
  run --separate-stderr env "$@" "$SCRIPT" "$FX/$f.json" "$S"
  local out="$output" err="$stderr" code="$status"
  run ! grep -q SENTINEL <<<"$out"
  run ! grep -q SENTINEL <<<"$err"
  run ! grep -q SENTINEL "$S"
  status="$code" output="$out"
}

# hit <fixture> <allow variable> <summary line>: fails without the allow, passes with it, writes the line to the
# summary both times, and never prints it to stdout (the public log gets the count only).
hit() {
  policy "$1"
  [ "$status" -eq 3 ]
  grep -qxF -- "$3" "$S"
  run ! grep -qF -- "$3" <<<"$output"
  : > "$S"
  policy "$1" "$2=true"
  [ "$status" -eq 0 ]
  grep -qxF -- "$3" "$S"
  [[ "$output" == "policy: "*" hits, see the summary" ]]
}

# plan <jq filter>: a plan from clean.json with resource_changes set by the filter, in $BATS_TEST_TMPDIR/p.json
plan() {
  jq "$1" "$FX/clean.json" > "$BATS_TEST_TMPDIR/p.json"
}

@test "a clean plan passes with an empty summary" {
  policy clean
  [ "$status" -eq 0 ]
  [ ! -s "$S" ]
  [ "$output" = "policy: 0 hits, see the summary" ]
}

@test "destroy: a delete" {
  hit delete ALLOW_DESTROY '- destroy: google_storage_bucket.b (delete)'
}

@test "destroy: a replace" {
  hit replace ALLOW_DESTROY '- destroy: google_compute_network.n (delete, create)'
}

@test "deletion-protection: true to false" {
  hit deletion-protection ALLOW_DESTROY '- deletion-protection: module.gke.google_container_cluster.this (update)'
}

@test "privileged-iam: a privileged role granted" {
  hit privileged-role ALLOW_PRIVILEGED_IAM '- privileged-iam: google_project_iam_member.owner["k"] (create, roles/owner)'
}

@test "privileged-iam: a privileged role inside an IAM policy's policy_data" {
  hit iam-policy ALLOW_PRIVILEGED_IAM '- privileged-iam: google_project_iam_policy.p (update, roles/editor)'
}

@test "privileged-iam: a role unknown at plan time counts as privileged" {
  hit unknown-role ALLOW_PRIVILEGED_IAM '- privileged-iam: google_kms_crypto_key_iam_member.k (create, (unknown role))'
}

@test "privileged-iam: a project-level secretAccessor without a condition" {
  hit secret-accessor ALLOW_PRIVILEGED_IAM \
    '- privileged-iam: google_project_iam_member.sa (create, roles/secretmanager.secretAccessor without a condition)'
}

@test "privileged-iam: an audit-config change" {
  hit audit-config ALLOW_PRIVILEGED_IAM '- privileged-iam: google_project_iam_audit_config.all (update)'
}

@test "privileged-iam: a custom-role change" {
  hit custom-role ALLOW_PRIVILEGED_IAM '- privileged-iam: google_project_iam_custom_role.r (create)'
}

@test "identity: a change under a modules/gcp-github-wif call" {
  hit identity ALLOW_IDENTITY_CHANGE \
    '- identity: module.github_wif["apps"].google_project_iam_member.viewer (update)'
}

@test "identity: a change under a nested modules/gcp-github-wif call" {
  hit identity-nested ALLOW_IDENTITY_CHANGE \
    '- identity: module.outer.module.wif["a"].google_project_iam_member.viewer (create)'
}

@test "another guard's allow does not pass a hit" {
  policy delete ALLOW_PRIVILEGED_IAM=true ALLOW_IDENTITY_CHANGE=true
  [ "$status" -eq 3 ]
  policy privileged-role ALLOW_DESTROY=true ALLOW_IDENTITY_CHANGE=true
  [ "$status" -eq 3 ]
  policy identity ALLOW_DESTROY=true ALLOW_PRIVILEGED_IAM=true
  [ "$status" -eq 3 ]
}

@test "each allow used is printed in the summary" {
  policy clean ALLOW_DESTROY=true
  [ "$status" -eq 0 ]
  grep -qxF -- '- `allow_destroy` used' "$S"
}

# one_change <type>: a plan with one update of <type>.x, written to $BATS_TEST_TMPDIR/t.json
one_change() {
  jq --arg t "$1" --arg a "${2:-update}" '.resource_changes = [{address: "\($t).x", type: $t,
    change: {actions: [$a], before: {v: "SENTINEL-VALUE-DO-NOT-PRINT"}, after: {v: "SENTINEL-VALUE-DO-NOT-PRINT"}}}]' \
    "$FX/clean.json" > "$BATS_TEST_TMPDIR/t.json"
}

@test "every type-level privileged entry fires privileged-iam on any change" {
  for t in google_service_account_iam_member google_service_account_iam_binding google_service_account_iam_policy \
    google_service_account_key google_billing_account_iam_member google_billing_account_iam_binding \
    google_billing_account_iam_policy google_project_iam_audit_config google_project_iam_custom_role \
    google_organization_iam_custom_role google_iam_principal_access_boundary_policy \
    google_iam_projects_policy_binding google_iam_folders_policy_binding google_iam_organizations_policy_binding; do
    one_change "$t"
    : > "$S"
    run --separate-stderr "$SCRIPT" "$BATS_TEST_TMPDIR/t.json" "$S"
    [ "$status" -eq 3 ]
    grep -qxF -- "- privileged-iam: $t.x (update)" "$S"
    run ! grep -q SENTINEL <<<"$output$stderr"
    ALLOW_PRIVILEGED_IAM=true run "$SCRIPT" "$BATS_TEST_TMPDIR/t.json" "$S"
    [ "$status" -eq 0 ]
  done
  run ! grep -q SENTINEL "$S"
}

@test "a workload identity pool or provider anywhere fires identity" {
  for t in google_iam_workload_identity_pool google_iam_workload_identity_pool_provider; do
    one_change "$t"
    : > "$S"
    run "$SCRIPT" "$BATS_TEST_TMPDIR/t.json" "$S"
    [ "$status" -eq 3 ]
    grep -qxF -- "- identity: $t.x (update)" "$S"
    ALLOW_IDENTITY_CHANGE=true run "$SCRIPT" "$BATS_TEST_TMPDIR/t.json" "$S"
    [ "$status" -eq 0 ]
  done
  run ! grep -q SENTINEL "$S"
}

@test "a service account, a project service and a budget created pass with no allow_* set" {
  for t in google_service_account google_project_service google_billing_budget; do
    one_change "$t" create
    run "$SCRIPT" "$BATS_TEST_TMPDIR/t.json" "$S"
    [ "$status" -eq 0 ]
    [ "$output" = "policy: 0 hits, see the summary" ]
  done
  [ ! -s "$S" ]
}

@test "the privileged role list holds the design 5.4 roles and the not-enforced roles" {
  for r in roles/owner roles/editor roles/iam.securityAdmin roles/iam.serviceAccountTokenCreator \
    roles/resourcemanager.projectIamAdmin roles/iam.serviceAccountAdmin roles/iam.workloadIdentityPoolAdmin \
    roles/iam.serviceAccountUser roles/serviceusage.serviceUsageAdmin roles/billing.costsManager; do
    grep -qxF "$r" "$ROOT/scripts/ci-privileged-roles.txt"
  done
  run ! grep -vE '^roles/[A-Za-z.]+$' "$ROOT/scripts/ci-privileged-roles.txt"
}

@test "an address is redacted like ci-plan.sh's summary, inside a fenced text block" {
  REDACT_X='owner["k"]' policy privileged-role
  grep -qxF -- '- privileged-iam: google_project_iam_member.*** (create, roles/owner)' "$S"
  [ "$(sed -n 1p "$S")" = '```text' ]
  [ "$(tail -n 1 "$S")" = '```' ]
}

@test "an address with workflow commands, markdown and a newline is rendered harmlessly, and only in the summary" {
  plan '.resource_changes = [{address: "google_storage_bucket.b[\"##[warning]x ::stop-commands::x `<!-- ``` \n y&>\"]",
    type: "google_storage_bucket", change: {actions: ["delete"], before: {}, after: null}}]'
  run "$SCRIPT" "$BATS_TEST_TMPDIR/p.json" "$S"
  [ "$status" -eq 3 ]
  grep -qxF -- '- destroy: google_storage_bucket.b["??[warning]x?::stop-commands::x????--???????y??"] (delete)' "$S"
  [ "$(grep -c '```' "$S")" -eq 2 ]
  run ! grep -q '##\|<\|&' "$S"
  run ! grep -q 'warning\|stop-commands' <<<"$output"
}

@test "a _binding with a privileged role fires privileged-iam" {
  plan '.resource_changes = [{address: "google_project_iam_binding.b", type: "google_project_iam_binding",
    change: {actions: ["create"], before: null, after: {role: "roles/iam.securityAdmin", members: ["SENTINEL-VALUE-DO-NOT-PRINT"]}}}]'
  run "$SCRIPT" "$BATS_TEST_TMPDIR/p.json" "$S"
  [ "$status" -eq 3 ]
  grep -qxF -- '- privileged-iam: google_project_iam_binding.b (create, roles/iam.securityAdmin)' "$S"
  run ! grep -q SENTINEL "$S"
}

@test "a create-before-destroy replace fires destroy" {
  plan '.resource_changes = [{address: "google_compute_network.n", type: "google_compute_network",
    change: {actions: ["create", "delete"], before: {}, after: {}}}]'
  run "$SCRIPT" "$BATS_TEST_TMPDIR/p.json" "$S"
  [ "$status" -eq 3 ]
  grep -qxF -- '- destroy: google_compute_network.n (create, delete)' "$S"
}

@test "a resource two levels under a gcp-github-wif call fires identity, by address alone" {
  plan '.resource_changes = [{address: "module.github_wif[\"a\"].module.x.module.y.google_project_iam_member.m",
    type: "google_project_iam_member", change: {actions: ["create"], before: null, after: {role: "roles/viewer"}}}]'
  run "$SCRIPT" "$BATS_TEST_TMPDIR/p.json" "$S"
  [ "$status" -eq 3 ]
  grep -qxF -- '- identity: module.github_wif["a"].module.x.module.y.google_project_iam_member.m (create)' "$S"
}

@test "a module source written with a double slash still fires identity" {
  plan '.configuration.root_module.module_calls = {w: {source: "../../modules//gcp-github-wif"}}
    | .resource_changes = [{address: "module.w.google_project_iam_member.m", type: "google_project_iam_member",
      module_address: "module.w", change: {actions: ["update"], before: {}, after: {}}}]'
  run "$SCRIPT" "$BATS_TEST_TMPDIR/p.json" "$S"
  [ "$status" -eq 3 ]
  grep -qxF -- '- identity: module.w.google_project_iam_member.m (update)' "$S"
}

@test "project, folder and organization IAM policies are privileged on any change (their auditConfigs)" {
  for t in google_project_iam_policy google_folder_iam_policy google_organization_iam_policy; do
    jq --arg t "$t" '.resource_changes = [{address: "\($t).p", type: $t, change: {actions: ["update"],
      before: {policy_data: "{\"auditConfigs\":[]}"}, after: {policy_data: "{\"auditConfigs\":[{\"service\":\"allServices\"}]}"}}}]' \
      "$FX/clean.json" > "$BATS_TEST_TMPDIR/p.json"
    run "$SCRIPT" "$BATS_TEST_TMPDIR/p.json" "$S"
    [ "$status" -eq 3 ]
    grep -qxF -- "- privileged-iam: $t.p (update)" "$S"
  done
}

@test "deletion_protection going from true to unknown fires deletion-protection" {
  plan '.resource_changes = [{address: "google_sql_database_instance.d", type: "google_sql_database_instance",
    change: {actions: ["update"], before: {deletion_protection: true}, after: {}, after_unknown: {deletion_protection: true}}}]'
  run "$SCRIPT" "$BATS_TEST_TMPDIR/p.json" "$S"
  [ "$status" -eq 3 ]
  grep -qxF -- '- deletion-protection: google_sql_database_instance.d (update)' "$S"
}

@test "{}, an empty file and whitespace are not a plan: exit 1 with the fixed message" {
  for body in '{}' '' '   '; do
    printf '%s' "$body" > "$BATS_TEST_TMPDIR/p.json"
    run "$SCRIPT" "$BATS_TEST_TMPDIR/p.json" "$S"
    [ "$status" -eq 1 ]
    [ "$output" = "::error::the plan JSON could not be read by the policy check; nothing of it is printed" ]
  done
}

@test "invalid JSON exits 1 with a fixed message and prints nothing of the input" {
  run --separate-stderr "$SCRIPT" "$FX/invalid.json" "$S"
  [ "$status" -eq 1 ]
  [ "$output" = "::error::the plan JSON could not be read by the policy check; nothing of it is printed" ]
  [ -z "$stderr" ]
  [ ! -s "$S" ]
}

@test "a missing plan file exits 1 with the same fixed message" {
  run "$SCRIPT" "$BATS_TEST_TMPDIR/none.json" "$S"
  [ "$status" -eq 1 ]
  [ "$output" = "::error::the plan JSON could not be read by the policy check; nothing of it is printed" ]
}

@test "an allow value other than true or false is refused" {
  ALLOW_DESTROY=yes run "$SCRIPT" "$FX/clean.json" "$S"
  [ "$status" -eq 1 ]
}

@test "missing arguments are a usage error" {
  run "$SCRIPT" "$FX/clean.json"
  [ "$status" -ne 0 ]
}

@test "a service leaf is masked in this step and redacted from a policy address" {
  sed 's/\\"apps\\"/\\"leafsecret-apps\\"/g' "$FX/identity.json" > "$BATS_TEST_TMPDIR/leaf.json"
  grep -q leafsecret-apps "$BATS_TEST_TMPDIR/leaf.json"
  TF_VAR_services='{"apps":{"github_repository":"acme/leafsecret-apps"}}' CI_MASK_JSON=TF_VAR_services \
    run --separate-stderr "$SCRIPT" "$BATS_TEST_TMPDIR/leaf.json" "$S"
  [ "$status" -eq 3 ]
  [ -z "$stderr" ]
  grep -qxF '::add-mask::leafsecret-apps' <<<"$output"
  run ! grep -v '^::add-mask::' <<<"$(grep leafsecret <<<"$output")"
  grep -qF 'module.github_wif["***"]' "$S"
  run ! grep -q leafsecret "$S"
}
