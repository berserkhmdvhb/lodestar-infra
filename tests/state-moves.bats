#!/usr/bin/env bats
# bootstrap/ is the LIVE root holding the owner's state bucket. Its plan must show moves only, so every
# resource it held before the module refactor either keeps its address there or has a moved block into the module.

bats_require_minimum_version 1.5.0

setup() {
  ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  B="$ROOT/bootstrap"
  M="$ROOT/modules/gcp-state-backend/main.tf"
  # Collapse every .tf file of bootstrap/ into one whitespace-free string.
  SRC="$(cat "$B"/*.tf | tr -d ' \n\t')"
}

# The pre-refactor addresses of bootstrap/ (hard-coded on purpose).
STAYS=('google_project_service.apis')
MOVES=(
  'google_kms_key_ring.state'
  'google_kms_crypto_key.state'
  'google_kms_crypto_key_iam_member.gcs_agent'
  'google_storage_bucket.state'
  'google_storage_bucket_iam_member.admins'
  'google_kms_crypto_key_iam_member.admins'
)

@test "resources that stay keep their exact address" {
  for a in "${STAYS[@]}"; do
    grep -qE "^resource \"${a%%.*}\" \"${a#*.}\" \{" "$B/main.tf"
  done
}

@test "every moved resource has a moved block into the module, and lives there, not in the root" {
  for a in "${MOVES[@]}"; do
    [[ "$SRC" == *"moved{from=${a}to=module.state.${a}}"* ]] || false
    grep -qE "^resource \"${a%%.*}\" \"${a#*.}\" \{" "$M"
    run ! grep -qE "^resource \"${a%%.*}\" \"${a#*.}\" \{" "$B/main.tf"
  done
}

@test "the root calls the module under the name the moved blocks target" {
  grep -qE '^module "state" \{' "$B/main.tf"
  grep -q 'source *= "../modules/gcp-state-backend"' "$B/main.tf"
}

@test "prevent_destroy survives on the ring, the key and the bucket" {
  [ "$(grep -c 'prevent_destroy = true' "$M")" -eq 3 ]
}

# The CI planner moves from envs/apps into bootstrap/ by import: one block per resource instance, nothing created.
PM="modules/gcp-ci-planner/main.tf"

@test "planner imports: the addresses match the module's resources one to one" {
  # wif_by_id (L6.1) is new in this phase: created, never imported.
  want="$(sed -nE 's/^resource "([a-z_]+)" "([a-z_]+)" \{$/module.ci_planner.\1.\2/p' "$ROOT/$PM" | grep -v '\.wif_by_id$' | LC_ALL=C sort)"
  got="$(sed -nE 's/^[[:space:]]+to[[:space:]]*=[[:space:]]*(module\.ci_planner\.[a-z_]+\.[a-z_]+)(\[each\.key\])?$/\1/p' "$B/imports.tf" | LC_ALL=C sort)"
  [ -n "$want" ]
  [ "$got" = "$want" ] || { diff <(echo "$want") <(echo "$got"); false; }
  # for_each'd resources are imported per instance, the others once
  for r in $(grep -B3 -E '^  for_each = ' "$ROOT/$PM" | sed -nE 's/^resource "([a-z_]+)" "([a-z_]+)" \{$/\1.\2/p'); do
    grep -qF "to       = module.ci_planner.$r[each.key]" "$B/imports.tf" || { echo "$r: not imported per instance"; false; }
  done
}

@test "planner imports: the per-instance keys and the names are the module's" {
  # the project roles, and the subjects' suffixes
  want="$(sed -n '/project_roles = toset(\[/,/\])/p' "$ROOT/$PM" | grep -oE '"roles/[A-Za-z.]+"' | LC_ALL=C sort)"
  got="$(grep -E '^  planner_project_roles' "$B/imports.tf" | grep -oE '"roles/[A-Za-z.]+"' | LC_ALL=C sort)"
  [ -n "$want" ] && [ "$got" = "$want" ]
  grep -qF 'subjects = toset(["${var.sub_claim_prefix}:pull_request", "${var.sub_claim_prefix}:ref:refs/heads/main"])' "$ROOT/$PM"
  grep -qF 'planner_subjects      = ["${var.ci_sub_claim_prefix}:pull_request", "${var.ci_sub_claim_prefix}:ref:refs/heads/main"]' "$B/imports.tf"
  # pool, provider and account names are the module defaults
  grep -A3 'variable "pool_id"' "$ROOT/modules/gcp-ci-planner/variables.tf" | grep -qF 'default     = "github-infra"'
  grep -A3 'variable "provider_id"' "$ROOT/modules/gcp-ci-planner/variables.tf" | grep -qF 'default     = "lodestar-infra"'
  grep -qF 'account_id   = "tofu-planner"' "$ROOT/$PM"
  grep -qF 'workloadIdentityPools/github-infra"' "$B/imports.tf"
  grep -qF '/providers/lodestar-infra"' "$B/imports.tf"
  grep -qF '"tofu-planner@${var.project_id}.iam.gserviceaccount.com"' "$B/imports.tf"
}

@test "planner imports: every id is built from variables or locals, with no literal project, number or account" {
  ids="$(grep -E '^[[:space:]]+id[[:space:]]*=' "$B/imports.tf")"
  [ "$(wc -l <<<"$ids")" -eq 9 ]
  run ! grep -vE '\$\{(var|local)\.|= local\.[a-z_]+$' <<<"$ids"
  run ! grep -E '[0-9]{12}|[0-9A-Fa-f]{6}-[0-9A-Fa-f]{6}-[0-9A-Fa-f]{6}|projects/[^$]|@[^$]' <<<"$ids"
}

@test "the planner's call keeps today's inputs, and the applier is behind its flag" {
  grep -qE '^module "ci_planner" \{' "$B/ci.tf"
  for s in 'github_owner_id          = var.ci_github_owner_id' 'github_transfer_owner_id = var.ci_github_transfer_owner_id' \
    'github_repo_id           = var.ci_github_repo_id' 'sub_claim_prefix         = var.ci_sub_claim_prefix' \
    'state_bucket             = module.state.state_bucket' 'state_kms_key_id         = module.state.kms_key_id' \
    'billing_account          = var.billing_account' 'admits_apply             = var.planner_admits_apply'; do
    grep -qF "  $s" "$B/ci.tf" || { echo "missing: $s"; false; }
  done
  grep -qF 'count  = var.enable_applier ? 1 : 0' "$B/ci.tf"
  for v in enable_applier planner_admits_apply; do
    grep -A3 "variable \"$v\"" "$B/variables.tf" | grep -qF 'default     = false'
  done
}
