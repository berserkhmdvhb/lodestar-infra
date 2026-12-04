# Every CI identity of the production project, the read-only planner and the applier, and the custom connect role
# the deployers hold, so the applier can grant it but never edit it. All out of reach of any CI apply, next to the
# state backend. Production is not built yet: these are plain creates, nothing is imported.

locals {
  # The applier's role data, with every placeholder (docs/operations/ci-applier-roles.md) substituted.
  applier_roles_raw = jsondecode(file("${path.module}/../../modules/gcp-ci-applier/roles/prod.json"))
  applier_roles = {
    project_roles       = [for s in local.applier_roles_raw.project_roles : replace(replace(s, "$${project_id}", var.project_id), "$${region}", var.region)]
    iam_admin_roles     = [for s in local.applier_roles_raw.iam_admin_roles : replace(replace(s, "$${project_id}", var.project_id), "$${region}", var.region)]
    grantable_roles     = { for k, l in local.applier_roles_raw.grantable_roles : k => [for s in l : replace(replace(s, "$${project_id}", var.project_id), "$${region}", var.region)] }
    billing_roles       = [for s in local.applier_roles_raw.billing_roles : replace(replace(s, "$${project_id}", var.project_id), "$${region}", var.region)]
    resource_conditions = { for k, s in local.applier_roles_raw.resource_conditions : k => replace(replace(s, "$${project_id}", var.project_id), "$${region}", var.region) }
  }
}

module "ci_planner" {
  source = "../../modules/gcp-ci-planner"

  project_id               = var.project_id
  project_number           = var.project_number
  github_owner_id          = var.ci_github_owner_id
  github_transfer_owner_id = var.ci_github_transfer_owner_id
  github_repo_id           = var.ci_github_repo_id
  sub_claim_prefix         = var.ci_sub_claim_prefix
  state_bucket             = module.state.state_bucket
  state_kms_key_id         = module.state.kms_key_id
  billing_account          = var.billing_account
  admits_apply             = var.planner_admits_apply

  depends_on = [google_project_service.apis]
}

# envs/prod builds the role's full name from its project and this module's role id.
module "connect_role" {
  source = "../../modules/gcp-gke-connect-role"

  project_id = var.project_id

  depends_on = [google_project_service.apis]
}

module "applier" {
  source = "../../modules/gcp-ci-applier"
  count  = var.enable_applier ? 1 : 0

  project_id               = var.project_id
  project_number           = var.project_number
  github_owner_id          = var.ci_github_owner_id
  github_transfer_owner_id = var.ci_github_transfer_owner_id
  github_repo_id           = var.ci_github_repo_id
  sub_claim_prefix         = var.ci_sub_claim_prefix
  root                     = "prod"
  project_roles            = local.applier_roles.project_roles
  iam_admin_roles          = local.applier_roles.iam_admin_roles
  grantable_roles          = local.applier_roles.grantable_roles
  resource_conditions      = local.applier_roles.resource_conditions
  state_bucket             = module.state.state_bucket
  state_kms_key_id         = module.state.kms_key_id
  billing_account          = var.billing_account
  billing_roles            = local.applier_roles.billing_roles

  # module.ci_planner enables cloudbilling.googleapis.com, which the billing grant needs.
  depends_on = [google_project_service.apis, module.ci_planner]
}
