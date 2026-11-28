# The planner moves here from envs/apps, unchanged: one import block per resource instance. Every id is built from
# variables and locals only. The first plan shows 12 to import, 0 to add, 1 to change (cloudbilling, below) and
# 0 to destroy; then envs/apps forgets the planner (its removed block). The blocks do nothing once the resources are
# in state; they may stay.
# Each block iterates over nothing when import_ci_planner is false: on a project without a planner, and in the mock
# tests (tofu test panics on an import under a mock provider). Id formats are the google 8.12.0 provider docs'.

locals {
  planner_sa   = "tofu-planner@${var.project_id}.iam.gserviceaccount.com"
  planner_pool = "projects/${var.project_id}/locations/global/workloadIdentityPools/github-infra"

  # The module's project_roles and subjects, written out for the per-instance imports.
  planner_project_roles = ["roles/viewer", "roles/iam.securityReviewer", "roles/serviceusage.serviceUsageConsumer"]
  planner_subjects      = ["${var.ci_sub_claim_prefix}:pull_request", "${var.ci_sub_claim_prefix}:ref:refs/heads/main"]

  planner_import = var.import_ci_planner ? toset(["planner"]) : toset([])
}

import {
  for_each = local.planner_import
  to       = module.ci_planner.google_iam_workload_identity_pool.ci
  id       = local.planner_pool
}

import {
  for_each = local.planner_import
  to       = module.ci_planner.google_iam_workload_identity_pool_provider.ci
  id       = "${local.planner_pool}/providers/lodestar-infra"
}

import {
  for_each = local.planner_import
  to       = module.ci_planner.google_service_account.planner
  id       = "projects/${var.project_id}/serviceAccounts/${local.planner_sa}"
}

import {
  for_each = var.import_ci_planner ? toset(local.planner_subjects) : toset([])
  to       = module.ci_planner.google_service_account_iam_member.wif[each.key]
  id       = "projects/${var.project_id}/serviceAccounts/${local.planner_sa} roles/iam.workloadIdentityUser principal://iam.googleapis.com/projects/${var.project_number}/locations/global/workloadIdentityPools/github-infra/subject/${each.key}"
}

import {
  for_each = var.import_ci_planner ? toset(local.planner_project_roles) : toset([])
  to       = module.ci_planner.google_project_iam_member.planner[each.key]
  id       = "${var.project_id} ${each.key} serviceAccount:${local.planner_sa}"
}

import {
  for_each = local.planner_import
  to       = module.ci_planner.google_storage_bucket_iam_member.state
  id       = "b/${var.state_bucket_name} roles/storage.objectViewer serviceAccount:${local.planner_sa}"
}

import {
  for_each = local.planner_import
  to       = module.ci_planner.google_kms_crypto_key_iam_member.state
  id       = "projects/${var.project_id}/locations/${var.region}/keyRings/${var.kms_key_ring_name}/cryptoKeys/${var.kms_key_name} roles/cloudkms.cryptoKeyEncrypterDecrypter serviceAccount:${local.planner_sa}"
}

# The one expected change of the import plan (12 to import, 0 to add, 1 to change, 0 to destroy): the importer
# leaves disable_on_destroy and disable_dependent_services unset, so the plan sets them in state, in place.
import {
  for_each = local.planner_import
  to       = module.ci_planner.google_project_service.cloudbilling
  id       = "${var.project_id}/cloudbilling.googleapis.com"
}

import {
  for_each = local.planner_import
  to       = module.ci_planner.google_billing_account_iam_member.viewer
  id       = "${var.billing_account} roles/billing.viewer serviceAccount:${local.planner_sa}"
}
