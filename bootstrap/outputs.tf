output "state_bucket" {
  description = "Name of the state bucket."
  value       = module.state.state_bucket
}

output "kms_key_id" {
  description = "Id of the KMS key for OpenTofu state encryption."
  value       = module.state.kms_key_id
}

# CI identity of this repository: the secrets GCP_CI_WIF_PROVIDER and GCP_CI_SA (moved from envs/apps).
output "ci_workload_identity_provider" {
  description = "Workload Identity provider full name for the plan and drift workflows."
  value       = module.ci_planner.ci_workload_identity_provider
}

output "ci_service_account" {
  description = "Read-only planner service account e-mail."
  value       = module.ci_planner.ci_service_account
}

output "applier_workload_identity_provider" {
  description = "Workload Identity provider full name for apply.yml (null until enable_applier)."
  value       = one(module.applier[*].applier_workload_identity_provider)
}

output "applier_service_account" {
  description = "Applier service account e-mail (null until enable_applier)."
  value       = one(module.applier[*].applier_service_account)
}
