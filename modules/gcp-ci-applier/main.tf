locals {
  provider_id = coalesce(var.provider_id, "lodestar-infra-apply-${var.root}")
  pool_name   = google_iam_workload_identity_pool.applier.name

  owner_term = var.github_transfer_owner_id == "" ? "assertion.repository_owner_id=='${var.github_owner_id}'" : "assertion.repository_owner_id in ['${var.github_owner_id}', '${var.github_transfer_owner_id}']"

  attribute_condition = "${local.owner_term} && assertion.repository_id=='${var.github_repo_id}' && assertion.event_name in ['push', 'workflow_dispatch'] && assertion.job_workflow_ref.startsWith(assertion.repository + '/.github/workflows/') && assertion.job_workflow_ref.matches('^[^/]+/[^/]+/\\\\.github/workflows/apply\\\\.yml@refs/heads/main$')"

  # Per IAM admin binding, the roles it may hand out, as a CEL list.
  # An empty list becomes ['none']: Google documents hasOnly() only with a list of role names, never an empty one, and
  # no role is named "none" (every role name starts roles/, projects/ or organizations/), so the binding admits no
  # grant (docs/operations/ci-applier-roles.md, "An empty allowed list").
  grantable_cel = { for k, l in var.grantable_roles : k => length(l) == 0 ? "'none'" : join(", ", [for r in l : "'${r}'"]) }
}

# Its own pool: a principal:// member belongs to the pool, so sharing the planner's pool would let a planner token
# (pull request jobs naming this environment) match the applier's member.
resource "google_iam_workload_identity_pool" "applier" {
  project                   = var.project_id
  workload_identity_pool_id = var.pool_id
  display_name              = var.pool_display_name
}

resource "google_iam_workload_identity_pool_provider" "applier" {
  # checkov:skip=CKV_GCP_125:the condition pins the immutable owner ID and repository ID, a workflow file of the calling repository (startsWith on the repository claim) and the file and ref by pattern, which is stricter than the repository-name check
  project                            = var.project_id
  workload_identity_pool_id          = google_iam_workload_identity_pool.applier.workload_identity_pool_id
  workload_identity_pool_provider_id = local.provider_id
  display_name                       = "GitHub OIDC (infra apply ${var.root})"
  attribute_condition                = local.attribute_condition

  attribute_mapping = {
    "google.subject"                = "assertion.sub"
    "attribute.repository_id"       = "assertion.repository_id"
    "attribute.repository_owner_id" = "assertion.repository_owner_id"
    "attribute.job_workflow_ref"    = "assertion.job_workflow_ref"
    "attribute.ref"                 = "assertion.ref"
    "attribute.event_name"          = "assertion.event_name"
    "attribute.repo_env"            = "assertion.repository_id + '/' + assertion.environment"
  }

  oidc {
    issuer_uri = "https://token.actions.githubusercontent.com"
  }
}

resource "google_service_account" "applier" {
  project      = var.project_id
  account_id   = "tofu-applier"
  display_name = "OpenTofu applier (CI, ${var.root})"
}

# One subject only: a job that passed the approval gate of the GitHub environment.
resource "google_service_account_iam_member" "wif" {
  service_account_id = google_service_account.applier.name
  role               = "roles/iam.workloadIdentityUser"
  member             = "principal://iam.googleapis.com/${local.pool_name}/subject/${var.sub_claim_prefix}:environment:infra-apply-${var.root}"
}

resource "google_service_account_iam_member" "wif_by_id" {
  service_account_id = google_service_account.applier.name
  role               = "roles/iam.workloadIdentityUser"
  member             = "principalSet://iam.googleapis.com/${local.pool_name}/attribute.repo_env/${var.github_repo_id}/infra-apply-${var.root}"
}

# Roles without IAM-granting power; a role in resource_conditions is limited to the resources it names.
resource "google_project_iam_member" "applier" {
  for_each = toset(var.project_roles)

  project = var.project_id
  role    = each.value
  member  = "serviceAccount:${google_service_account.applier.email}"

  dynamic "condition" {
    for_each = contains(keys(var.resource_conditions), each.value) ? [var.resource_conditions[each.value]] : []

    content {
      title       = "own-resources-only"
      description = "Only the resources of this root."
      expression  = "(${condition.value})"
    }
  }
}

# Roles that can change IAM: each binding may only grant the allowed roles, and only on its resources if scoped.
resource "google_project_iam_member" "applier_iam_admin" {
  for_each = toset(var.iam_admin_roles)

  project = var.project_id
  role    = each.value
  member  = "serviceAccount:${google_service_account.applier.email}"

  condition {
    title       = "grant-only-allowed-roles"
    description = "May grant or revoke only the roles the roots use."
    expression  = "${contains(keys(var.resource_conditions), each.value) ? "(${var.resource_conditions[each.value]}) && " : ""}api.getAttribute('iam.googleapis.com/modifiedGrantsByRole', []).hasOnly([${local.grantable_cel[each.value]}])"
  }
}

# Object admin: the gcs backend lock is an object, created and deleted on every run.
resource "google_storage_bucket_iam_member" "state" {
  bucket = var.state_bucket
  role   = "roles/storage.objectAdmin"
  member = "serviceAccount:${google_service_account.applier.email}"
}

resource "google_kms_crypto_key_iam_member" "state" {
  crypto_key_id = var.state_kms_key_id
  role          = "roles/cloudkms.cryptoKeyEncrypterDecrypter"
  member        = "serviceAccount:${google_service_account.applier.email}"
}

resource "google_billing_account_iam_member" "applier" {
  for_each = toset(var.billing_roles)

  billing_account_id = var.billing_account
  role               = each.value
  member             = "serviceAccount:${google_service_account.applier.email}"
}
