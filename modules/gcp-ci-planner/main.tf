locals {
  pool_name = "projects/${var.project_number}/locations/global/workloadIdentityPools/${var.pool_id}"

  owner_term     = var.github_transfer_owner_id == "" ? "assertion.repository_owner_id=='${var.github_owner_id}'" : "assertion.repository_owner_id in ['${var.github_owner_id}', '${var.github_transfer_owner_id}']"
  base_condition = "${local.owner_term} && assertion.repository_id=='${var.github_repo_id}' && assertion.sub.matches('^repo:[^:]+:(pull_request|ref:refs/heads/main)$') && assertion.job_workflow_ref.startsWith(assertion.repository + '/.github/workflows/')"
  plan_clause    = "assertion.event_name in ['pull_request', 'schedule', 'workflow_dispatch'] && assertion.job_workflow_ref.matches('^[^/]+/[^/]+/\\\\.github/workflows/(plan|drift)\\\\.yml@refs/(heads/main|pull/[0-9]+/merge)$')"

  # With admits_apply, two exact disjuncts; the subject term (no environment) is in base_condition, for both modes.
  attribute_condition = var.admits_apply ? "${local.base_condition} && ((${local.plan_clause}) || (assertion.event_name in ['push', 'workflow_dispatch'] && assertion.job_workflow_ref.matches('^[^/]+/[^/]+/\\\\.github/workflows/apply\\\\.yml@refs/heads/main$')))" : "${local.base_condition} && ${local.plan_clause}"

  # Read-only project roles. serviceUsageConsumer is for user_project_override: requests are billed to the project.
  project_roles = toset([
    "roles/viewer",
    "roles/iam.securityReviewer",
    "roles/serviceusage.serviceUsageConsumer",
  ])

  subjects = toset(["${var.sub_claim_prefix}:pull_request", "${var.sub_claim_prefix}:ref:refs/heads/main"])
}

resource "google_iam_workload_identity_pool" "ci" {
  project                   = var.project_id
  workload_identity_pool_id = var.pool_id
  display_name              = var.pool_display_name
}

resource "google_iam_workload_identity_pool_provider" "ci" {
  # checkov:skip=CKV_GCP_125:the condition pins the immutable owner ID and repository ID, a workflow file of the calling repository (startsWith on the repository claim) and the file and ref by pattern, which is stricter than the repository-name check
  project                            = var.project_id
  workload_identity_pool_id          = google_iam_workload_identity_pool.ci.workload_identity_pool_id
  workload_identity_pool_provider_id = var.provider_id
  display_name                       = var.provider_display_name
  attribute_condition                = local.attribute_condition

  attribute_mapping = {
    "google.subject"                = "assertion.sub"
    "attribute.repository_id"       = "assertion.repository_id"
    "attribute.repository_owner_id" = "assertion.repository_owner_id"
    "attribute.job_workflow_ref"    = "assertion.job_workflow_ref"
    "attribute.ref"                 = "assertion.ref"
    "attribute.event_name"          = "assertion.event_name"
    "attribute.planner_repo"        = "assertion.repository_id"
  }

  oidc {
    issuer_uri = "https://token.actions.githubusercontent.com"
  }
}

resource "google_service_account" "planner" {
  project      = var.project_id
  account_id   = "tofu-planner"
  display_name = "OpenTofu planner (CI, read-only)"
}

# Pull request jobs and main-branch jobs (the weekly drift run) only; the jobs must not use GitHub environments.
resource "google_service_account_iam_member" "wif" {
  for_each = local.subjects

  service_account_id = google_service_account.planner.name
  role               = "roles/iam.workloadIdentityUser"
  member             = "principal://iam.googleapis.com/${local.pool_name}/subject/${each.value}"

  # A principal:// member is rejected until its pool exists.
  depends_on = [google_iam_workload_identity_pool.ci]
}

# One member: the condition already limits the contexts, and the applier provider does not map planner_repo.
resource "google_service_account_iam_member" "wif_by_id" {
  service_account_id = google_service_account.planner.name
  role               = "roles/iam.workloadIdentityUser"
  member             = "principalSet://iam.googleapis.com/${local.pool_name}/attribute.planner_repo/${var.github_repo_id}"

  depends_on = [google_iam_workload_identity_pool.ci]
}

resource "google_project_iam_member" "planner" {
  # checkov:skip=CKV_GCP_117:roles/viewer is the read-only role `tofu plan` needs to refresh every resource; the identity has no write role (the module test fails on one)
  for_each = local.project_roles

  project = var.project_id
  role    = each.value
  member  = "serviceAccount:${google_service_account.planner.email}"
}

# The gcs backend only reads and lists objects with -lock=false (no bucket metadata call), so objectViewer on the bucket is enough.
resource "google_storage_bucket_iam_member" "state" {
  bucket = var.state_bucket
  role   = "roles/storage.objectViewer"
  member = "serviceAccount:${google_service_account.planner.email}"
}

# The gcp_kms key provider calls Encrypt (a new data key) on every Provide as well as Decrypt, so the decrypt-only role does not work.
resource "google_kms_crypto_key_iam_member" "state" {
  crypto_key_id = var.state_kms_key_id
  role          = "roles/cloudkms.cryptoKeyEncrypterDecrypter"
  member        = "serviceAccount:${google_service_account.planner.email}"
}

# user_project_override bills every call to the project, so the Cloud Billing API must be enabled there for the billing member below.
resource "google_project_service" "cloudbilling" {
  project                    = var.project_id
  service                    = "cloudbilling.googleapis.com"
  disable_on_destroy         = false
  disable_dependent_services = false
}

# Includes cost data (the budget and spend are readable). Custom billing roles need an organization.
resource "google_billing_account_iam_member" "viewer" {
  depends_on = [google_project_service.cloudbilling]

  billing_account_id = var.billing_account
  role               = "roles/billing.viewer"
  member             = "serviceAccount:${google_service_account.planner.email}"
}
