output "applier_workload_identity_provider" {
  description = "Full provider resource name, for google-github-actions/auth."
  value       = "projects/${var.project_number}/locations/global/workloadIdentityPools/${google_iam_workload_identity_pool.applier.workload_identity_pool_id}/providers/${local.provider_id}"
}

output "applier_service_account" {
  description = "E-mail of the applier service account."
  value       = google_service_account.applier.email
}

output "applier_attribute_condition" {
  description = "Attribute condition of the applier provider."
  value       = google_iam_workload_identity_pool_provider.applier.attribute_condition
}
