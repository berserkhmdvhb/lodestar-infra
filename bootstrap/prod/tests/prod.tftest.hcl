# Mock-provider tests: no credentials, no API calls. The state values are tested in modules/gcp-state-backend.
mock_provider "google" {
  mock_data "google_storage_project_service_account" {
    defaults = {
      email_address = "service-0@gs-project-accounts.iam.gserviceaccount.com"
    }
  }
}

variables {
  project_id           = "my-project-id"
  project_number       = "123456789012"
  state_bucket_name    = "my-tofu-state-bucket"
  billing_account      = "000000-000000-000000"
  ci_github_repository = "example-owner/example-infra-repo"
  ci_github_owner_id   = "111111111"
  ci_github_repo_id    = "333333333"
  ci_sub_claim_prefix  = "repo:example-owner@111111111/example-infra-repo@333333333"
}

override_resource {
  target = module.ci_planner.google_service_account.planner
  values = {
    name  = "projects/my-project-id/serviceAccounts/tofu-planner@my-project-id.iam.gserviceaccount.com"
    email = "tofu-planner@my-project-id.iam.gserviceaccount.com"
  }
}

override_resource {
  target = module.applier[0].google_service_account.applier
  values = {
    name  = "projects/my-project-id/serviceAccounts/tofu-applier@my-project-id.iam.gserviceaccount.com"
    email = "tofu-applier@my-project-id.iam.gserviceaccount.com"
  }
}

run "apis_include_serviceusage" {
  command = plan

  assert {
    condition     = contains(keys(google_project_service.apis), "serviceusage.googleapis.com")
    error_message = "Service Usage must be enabled (the production env root bills requests to the project)"
  }
  assert {
    condition     = length(google_project_service.apis) == 7
    error_message = "cloudkms, storage, serviceusage, cloudresourcemanager, iam, iamcredentials and sts"
  }
  assert {
    condition     = contains(keys(google_project_service.apis), "iamcredentials.googleapis.com") && contains(keys(google_project_service.apis), "sts.googleapis.com")
    error_message = "CI exchanges tokens before envs/prod's first apply: IAM Credentials and STS are enabled here"
  }
}

run "bucket_name_reaches_the_module" {
  command = plan

  assert {
    condition     = module.state.state_bucket == "my-tofu-state-bucket"
    error_message = "the bucket name must pass through"
  }
}

run "bad_bucket_name_rejected" {
  command = plan

  variables {
    state_bucket_name = "Bad_Name"
  }

  expect_failures = [var.state_bucket_name]
}

# A fresh project: the GCS agent data source has no known member at plan time (no mocked member here).
run "cmek_on_a_fresh_project" {
  command = plan

  variables {
    bucket_cmek_enabled = true
  }

  assert {
    condition     = module.state.state_bucket == "my-tofu-state-bucket"
    error_message = "the plan must succeed with the agent grant deferred"
  }
}

# Both flags false: today's planner condition, and no applier.
run "defaults_planner_unchanged_no_applier" {
  command = plan

  assert {
    condition     = module.ci_planner.ci_attribute_condition == "assertion.repository_owner_id=='111111111' && assertion.repository_id=='333333333' && assertion.sub.matches('^repo:[^:]+:(pull_request|ref:refs/heads/main)$') && assertion.job_workflow_ref.startsWith(assertion.repository + '/.github/workflows/') && assertion.event_name in ['pull_request', 'schedule', 'workflow_dispatch'] && assertion.job_workflow_ref.matches('^[^/]+/[^/]+/\\\\.github/workflows/(plan|drift)\\\\.yml@refs/(heads/main|pull/[0-9]+/merge)$')"
    error_message = "today's planner condition"
  }
  assert {
    condition = module.ci_planner.ci_wif_members == sort([
      "principal://iam.googleapis.com/projects/123456789012/locations/global/workloadIdentityPools/github-infra/subject/repo:example-owner@111111111/example-infra-repo@333333333:pull_request",
      "principal://iam.googleapis.com/projects/123456789012/locations/global/workloadIdentityPools/github-infra/subject/repo:example-owner@111111111/example-infra-repo@333333333:ref:refs/heads/main",
    ])
    error_message = "the planner's two members"
  }
  assert {
    condition     = output.ci_workload_identity_provider == "projects/123456789012/locations/global/workloadIdentityPools/github-infra/providers/lodestar-infra" && output.ci_service_account == "tofu-planner@my-project-id.iam.gserviceaccount.com"
    error_message = "the planner's provider and account keep their names (the TF_PROD_CI_* secrets)"
  }
  assert {
    condition     = length(module.applier) == 0 && output.applier_service_account == null && output.applier_workload_identity_provider == null
    error_message = "no applier by default"
  }
}

run "planner_admits_apply" {
  command = plan

  variables {
    planner_admits_apply = true
  }

  assert {
    condition     = strcontains(module.ci_planner.ci_attribute_condition, "assertion.job_workflow_ref.matches('^[^/]+/[^/]+/\\\\.github/workflows/apply\\\\.yml@refs/heads/main$')")
    error_message = "the condition admits apply.yml on main"
  }
}

run "applier_enabled" {
  command = plan

  variables {
    enable_applier = true
  }

  assert {
    condition     = length(module.applier) == 1 && output.applier_service_account == "tofu-applier@my-project-id.iam.gserviceaccount.com"
    error_message = "the applier exists"
  }
  assert {
    condition     = output.applier_workload_identity_provider == "projects/123456789012/locations/global/workloadIdentityPools/github-infra-apply/providers/lodestar-infra-apply-prod"
    error_message = "the applier has its own pool"
  }
}

run "the_connect_role_lives_here" {
  command = plan

  assert {
    condition     = module.connect_role.role_name == "projects/my-project-id/roles/gkeDnsConnect" && contains(local.applier_roles.grantable_roles["roles/resourcemanager.projectIamAdmin"], module.connect_role.role_name)
    error_message = "the custom role, and the applier may grant it"
  }
}

run "mismatched_ci_prefix_rejected" {
  command = plan

  variables {
    ci_sub_claim_prefix = "repo:example-owner@111111111/example-infra-repo@999"
  }

  expect_failures = [var.ci_sub_claim_prefix]
}

run "no_placeholder_survives" {
  command = plan

  assert {
    condition     = !strcontains(jsonencode(local.applier_roles), "$${") && strcontains(jsonencode(local.applier_roles), "projects/my-project-id/locations/europe-west1")
    error_message = "every placeholder in roles/prod.json is substituted"
  }
}

run "swapped_owner_ids_keep_the_old_prefix_valid" {
  command = plan

  variables {
    ci_github_owner_id          = "444444444"
    ci_github_transfer_owner_id = "111111111"
  }

  assert {
    condition     = strcontains(module.ci_planner.ci_attribute_condition, "in ['444444444', '111111111']")
    error_message = "the organization's ID is the main owner and the old owner is the second"
  }
}

run "prefix_matching_neither_owner_rejected" {
  command = plan

  variables {
    ci_github_owner_id          = "444444444"
    ci_github_transfer_owner_id = "555555555"
  }

  expect_failures = [var.ci_sub_claim_prefix]
}
