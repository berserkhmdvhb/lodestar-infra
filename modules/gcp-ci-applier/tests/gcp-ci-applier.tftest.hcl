# Mock-provider tests: no credentials, no API calls.
mock_provider "google" {
  mock_resource "google_iam_workload_identity_pool" {
    defaults = {
      name = "projects/123456789/locations/global/workloadIdentityPools/github-infra-apply"
    }
  }

  mock_resource "google_service_account" {
    defaults = {
      name  = "projects/your-project-id/serviceAccounts/tofu-applier@your-project-id.iam.gserviceaccount.com"
      email = "tofu-applier@your-project-id.iam.gserviceaccount.com"
    }
  }
}

variables {
  project_id        = "your-project-id"
  project_number    = "123456789"
  github_repository = "example-owner/example.repo"
  github_owner_id   = "123"
  github_repo_id    = "456"
  sub_claim_prefix  = "repo:example-owner@123/example.repo@456"
  root              = "apps"
  project_roles     = ["roles/compute.networkAdmin", "roles/container.admin"]
  iam_admin_roles   = ["roles/resourcemanager.projectIamAdmin"]
  grantable_roles   = { "roles/resourcemanager.projectIamAdmin" = ["roles/viewer", "roles/container.admin"] }
  state_bucket      = "your-state-bucket"
  state_kms_key_id  = "projects/your-project-id/locations/europe-west1/keyRings/r/cryptoKeys/k"
  billing_account   = "000000-000000-000000"
  billing_roles     = ["roles/billing.viewer"]
}

run "condition_is_exact_and_escapes_the_repository_name" {
  command = plan

  assert {
    condition     = google_iam_workload_identity_pool_provider.applier.attribute_condition == "assertion.repository_owner_id=='123' && assertion.repository_id=='456' && assertion.event_name in ['push', 'workflow_dispatch'] && assertion.job_workflow_ref.startsWith(assertion.repository + '/.github/workflows/') && assertion.job_workflow_ref.matches('^[^/]+/[^/]+/\\\\.github/workflows/apply\\\\.yml@refs/heads/main$')"
    error_message = "attribute condition must be the exact stored text, with the dots of the repository name escaped"
  }
  assert {
    condition     = output.applier_attribute_condition == google_iam_workload_identity_pool_provider.applier.attribute_condition
    error_message = "condition output"
  }
}

run "provider_pool_and_outputs" {
  command = plan

  assert {
    condition = (
      google_iam_workload_identity_pool_provider.applier.workload_identity_pool_id == "github-infra-apply"
      && google_iam_workload_identity_pool_provider.applier.workload_identity_pool_provider_id == "lodestar-infra-apply-apps"
      && one(google_iam_workload_identity_pool_provider.applier.oidc).issuer_uri == "https://token.actions.githubusercontent.com"
    )
    error_message = "default pool id, provider id and issuer"
  }
  assert {
    condition     = output.applier_workload_identity_provider == "projects/123456789/locations/global/workloadIdentityPools/github-infra-apply/providers/lodestar-infra-apply-apps"
    error_message = "provider resource name output"
  }
  assert {
    condition     = output.applier_service_account == "tofu-applier@your-project-id.iam.gserviceaccount.com"
    error_message = "service account output"
  }
}

run "exactly_one_wif_member" {
  command = plan

  assert {
    condition = (
      google_service_account_iam_member.wif.role == "roles/iam.workloadIdentityUser"
      && google_service_account_iam_member.wif.member == "principal://iam.googleapis.com/projects/123456789/locations/global/workloadIdentityPools/github-infra-apply/subject/repo:example-owner@123/example.repo@456:environment:infra-apply-apps"
    )
    error_message = "exactly the environment subject"
  }
}

run "prod_root_changes_environment_and_provider" {
  command = plan

  variables {
    root = "prod"
  }

  assert {
    condition     = endswith(google_service_account_iam_member.wif.member, ":environment:infra-apply-prod") && google_iam_workload_identity_pool_provider.applier.workload_identity_pool_provider_id == "lodestar-infra-apply-prod"
    error_message = "prod environment and provider id"
  }
}

run "no_forbidden_roles_anywhere" {
  command = plan

  assert {
    condition = alltrue([for r in concat(
      [for m in google_project_iam_member.applier : m.role],
      [for m in google_project_iam_member.applier_iam_admin : m.role],
      [google_service_account_iam_member.wif.role, google_storage_bucket_iam_member.state.role, google_kms_crypto_key_iam_member.state.role],
      [for m in google_billing_account_iam_member.applier : m.role],
    ) : !contains(["roles/owner", "roles/editor"], r)])
    error_message = "no owner or editor role"
  }
}

run "iam_admin_bindings_are_conditioned_and_others_are_not" {
  command = plan

  assert {
    condition = (
      length(google_project_iam_member.applier_iam_admin) == 1
      && alltrue([for m in google_project_iam_member.applier_iam_admin : (
        length(m.condition) == 1
        && strcontains(one(m.condition).expression, "modifiedGrantsByRole")
        && one(m.condition).expression == "api.getAttribute('iam.googleapis.com/modifiedGrantsByRole', []).hasOnly(['roles/viewer', 'roles/container.admin'])"
      )])
    )
    error_message = "every iam admin binding carries the hasOnly condition with exactly the grantable roles"
  }
  assert {
    condition = (
      length(google_project_iam_member.applier) == 2
      && alltrue([for m in google_project_iam_member.applier : length(m.condition) == 0 && m.member == "serviceAccount:tofu-applier@your-project-id.iam.gserviceaccount.com"])
    )
    error_message = "other project bindings have no condition"
  }
}

run "state_and_billing_grants" {
  command = plan

  assert {
    condition = (
      google_storage_bucket_iam_member.state.bucket == "your-state-bucket"
      && google_storage_bucket_iam_member.state.role == "roles/storage.objectAdmin"
      && google_storage_bucket_iam_member.state.member == "serviceAccount:tofu-applier@your-project-id.iam.gserviceaccount.com"
    )
    error_message = "objectAdmin on the state bucket"
  }
  assert {
    condition = (
      google_kms_crypto_key_iam_member.state.crypto_key_id == "projects/your-project-id/locations/europe-west1/keyRings/r/cryptoKeys/k"
      && google_kms_crypto_key_iam_member.state.role == "roles/cloudkms.cryptoKeyEncrypterDecrypter"
    )
    error_message = "encrypter/decrypter on the state key"
  }
  assert {
    condition     = length(google_billing_account_iam_member.applier) == 1 && one([for m in google_billing_account_iam_member.applier : m.billing_account_id]) == "000000-000000-000000"
    error_message = "billing role on the billing account"
  }
}

run "empty_billing_roles_create_no_binding" {
  command = plan

  variables {
    billing_roles = []
  }

  assert {
    condition     = length(google_billing_account_iam_member.applier) == 0
    error_message = "no billing binding"
  }
}

run "root_rejects_other_values" {
  command = plan

  variables {
    root = "dev"
  }

  expect_failures = [var.root]
}

run "sub_claim_prefix_rejects_environment_suffix" {
  command = plan

  variables {
    sub_claim_prefix = "repo:example-owner@123/example.repo@456:environment:dev"
  }

  expect_failures = [var.sub_claim_prefix]
}

run "pool_is_the_appliers_own_and_the_member_names_it" {
  command = plan

  assert {
    condition     = google_iam_workload_identity_pool.applier.workload_identity_pool_id == "github-infra-apply"
    error_message = "the applier has its own pool, github-infra-apply by default"
  }
  assert {
    condition     = strcontains(google_service_account_iam_member.wif.member, "/workloadIdentityPools/github-infra-apply/subject/") && !strcontains(google_service_account_iam_member.wif.member, "/workloadIdentityPools/github-infra/")
    error_message = "the WIU member names the applier's pool, never github-infra"
  }
}

run "project_roles_reject_owner" {
  command = plan

  variables {
    project_roles = ["roles/owner"]
  }

  expect_failures = [var.project_roles]
}

run "project_roles_reject_editor" {
  command = plan

  variables {
    project_roles = ["roles/editor"]
  }

  expect_failures = [var.project_roles]
}

run "iam_admin_roles_reject_owner" {
  command = plan

  variables {
    iam_admin_roles = ["roles/owner"]
  }

  expect_failures = [var.iam_admin_roles]
}

run "iam_admin_roles_reject_editor" {
  command = plan

  variables {
    iam_admin_roles = ["roles/editor"]
  }

  expect_failures = [var.iam_admin_roles]
}

run "billing_roles_reject_owner" {
  command = plan

  variables {
    billing_roles = ["roles/owner"]
  }

  expect_failures = [var.billing_roles]
}

run "billing_roles_reject_editor" {
  command = plan

  variables {
    billing_roles = ["roles/editor"]
  }

  expect_failures = [var.billing_roles]
}

run "grantable_roles_reject_owner" {
  command = plan

  variables {
    grantable_roles = { "roles/resourcemanager.projectIamAdmin" = ["roles/viewer", "roles/owner"] }
  }

  expect_failures = [var.grantable_roles]
}

run "grantable_roles_reject_editor" {
  command = plan

  variables {
    grantable_roles = { "roles/resourcemanager.projectIamAdmin" = ["roles/editor"] }
  }

  expect_failures = [var.grantable_roles]
}

run "project_roles_reject_an_iam_admin_role" {
  command = plan

  variables {
    project_roles = ["roles/resourcemanager.projectIamAdmin"]
  }

  expect_failures = [var.project_roles]
}

run "grantable_roles_keys_must_cover_iam_admin_roles" {
  command = plan

  variables {
    grantable_roles = {}
  }

  expect_failures = [var.grantable_roles]
}

run "provider_id_rejects_bad_value" {
  command = plan

  variables {
    provider_id = "Bad_Id"
  }

  expect_failures = [var.provider_id]
}

run "pool_id_rejects_bad_value" {
  command = plan

  variables {
    pool_id = "x"
  }

  expect_failures = [var.pool_id]
}

run "sub_claim_prefix_rejects_quote" {
  command = plan

  variables {
    sub_claim_prefix = "repo:example-owner@123/exa'mple@456"
  }

  expect_failures = [var.sub_claim_prefix]
}

run "grantable_roles_reject_iam_admin_class_roles" {
  command = plan

  variables {
    grantable_roles = { "roles/resourcemanager.projectIamAdmin" = ["roles/iam.securityAdmin"] }
  }

  expect_failures = [var.grantable_roles]
}

run "grantable_roles_reject_overlap_with_iam_admin_roles" {
  command = plan

  variables {
    iam_admin_roles = ["roles/container.admin"]
    grantable_roles = { "roles/container.admin" = ["roles/viewer", "roles/container.admin"] }
    project_roles   = ["roles/compute.networkAdmin"]
  }

  expect_failures = [var.grantable_roles]
}

run "resource_condition_on_a_project_role_is_exact" {
  command = plan

  variables {
    resource_conditions = { "roles/container.admin" = "resource.name.startsWith('projects/your-project-id/locations/europe-west1/clusters/apps')" }
  }

  assert {
    condition = (
      one(google_project_iam_member.applier["roles/container.admin"].condition).expression == "(resource.name.startsWith('projects/your-project-id/locations/europe-west1/clusters/apps'))"
      && length(google_project_iam_member.applier["roles/compute.networkAdmin"].condition) == 0
    )
    error_message = "a project role with a resource condition gets exactly that expression; the others stay unconditioned"
  }
}

run "resource_condition_on_an_iam_admin_role_is_ANDed_with_the_grant_limit" {
  command = plan

  variables {
    resource_conditions = { "roles/resourcemanager.projectIamAdmin" = "resource.type == 'cloudresourcemanager.googleapis.com/Project'" }
  }

  assert {
    condition     = one(google_project_iam_member.applier_iam_admin["roles/resourcemanager.projectIamAdmin"].condition).expression == "(resource.type == 'cloudresourcemanager.googleapis.com/Project') && api.getAttribute('iam.googleapis.com/modifiedGrantsByRole', []).hasOnly(['roles/viewer', 'roles/container.admin'])"
    error_message = "both clauses, the resource one first"
  }
}

run "resource_conditions_reject_an_unknown_role" {
  command = plan

  variables {
    resource_conditions = { "roles/viewer" = "true" }
  }

  expect_failures = [var.resource_conditions]
}

run "each_iam_admin_binding_gets_its_own_list" {
  command = plan

  variables {
    iam_admin_roles = ["roles/resourcemanager.projectIamAdmin", "roles/iam.serviceAccountAdmin"]
    grantable_roles = {
      "roles/resourcemanager.projectIamAdmin" = ["roles/secretmanager.secretAccessor", "roles/container.clusterViewer"]
      "roles/iam.serviceAccountAdmin"         = ["roles/iam.workloadIdentityUser"]
    }
  }

  assert {
    condition = (
      one(google_project_iam_member.applier_iam_admin["roles/resourcemanager.projectIamAdmin"].condition).expression == "api.getAttribute('iam.googleapis.com/modifiedGrantsByRole', []).hasOnly(['roles/secretmanager.secretAccessor', 'roles/container.clusterViewer'])"
      && one(google_project_iam_member.applier_iam_admin["roles/iam.serviceAccountAdmin"].condition).expression == "api.getAttribute('iam.googleapis.com/modifiedGrantsByRole', []).hasOnly(['roles/iam.workloadIdentityUser'])"
    )
    error_message = "each binding lists only its own roles; the conditioned secretAccessor is allowed at project level"
  }
}

run "an_empty_allowed_list_admits_no_grant_with_a_documented_condition" {
  command = plan

  variables {
    iam_admin_roles = ["roles/resourcemanager.projectIamAdmin", "roles/compute.networkAdmin", "roles/cloudkms.admin"]
    grantable_roles = {
      "roles/resourcemanager.projectIamAdmin" = ["roles/viewer"]
      "roles/compute.networkAdmin"            = []
      "roles/cloudkms.admin"                  = []
    }
    project_roles       = ["roles/container.admin"]
    resource_conditions = { "roles/cloudkms.admin" = "resource.type == 'cloudkms.googleapis.com/KeyRing'" }
  }

  assert {
    condition = (
      one(google_project_iam_member.applier_iam_admin["roles/compute.networkAdmin"].condition).expression == "api.getAttribute('iam.googleapis.com/modifiedGrantsByRole', []).hasOnly(['none'])"
      && one(google_project_iam_member.applier_iam_admin["roles/cloudkms.admin"].condition).expression == "(resource.type == 'cloudkms.googleapis.com/KeyRing') && api.getAttribute('iam.googleapis.com/modifiedGrantsByRole', []).hasOnly(['none'])"
      && one(google_project_iam_member.applier_iam_admin["roles/resourcemanager.projectIamAdmin"].condition).expression == "api.getAttribute('iam.googleapis.com/modifiedGrantsByRole', []).hasOnly(['roles/viewer'])"
    )
    error_message = "an empty list yields hasOnly(['none']), never hasOnly([]); a non-empty list is unchanged"
  }
  assert {
    condition     = alltrue([for m in google_project_iam_member.applier_iam_admin : !strcontains(one(m.condition).expression, "hasOnly([])")])
    error_message = "no binding carries the undocumented hasOnly([])"
  }
}

run "grantable_roles_reject_a_key_outside_iam_admin_roles" {
  command = plan

  variables {
    grantable_roles = {
      "roles/resourcemanager.projectIamAdmin" = ["roles/viewer"]
      "roles/iam.serviceAccountAdmin"         = ["roles/iam.workloadIdentityUser"]
    }
  }

  expect_failures = [var.grantable_roles]
}

run "grantable_roles_reject_more_than_ten_per_binding" {
  command = plan

  variables {
    grantable_roles = { "roles/resourcemanager.projectIamAdmin" = [for i in range(11) : "roles/r${i}.viewer"] }
  }

  expect_failures = [var.grantable_roles]
}

run "project_list_rejects_workload_identity_user" {
  command = plan

  variables {
    grantable_roles = { "roles/resourcemanager.projectIamAdmin" = ["roles/iam.workloadIdentityUser"] }
  }

  expect_failures = [var.grantable_roles]
}

run "project_list_rejects_service_account_token_creator" {
  command = plan

  variables {
    grantable_roles = { "roles/resourcemanager.projectIamAdmin" = ["roles/iam.serviceAccountTokenCreator"] }
  }

  expect_failures = [var.grantable_roles]
}

run "project_list_rejects_kms_roles" {
  command = plan

  variables {
    grantable_roles = { "roles/resourcemanager.projectIamAdmin" = ["roles/cloudkms.cryptoKeyEncrypterDecrypter"] }
  }

  expect_failures = [var.grantable_roles]
}

run "project_list_rejects_storage_roles" {
  command = plan

  variables {
    grantable_roles = { "roles/resourcemanager.projectIamAdmin" = ["roles/storage.objectViewer"] }
  }

  expect_failures = [var.grantable_roles]
}

run "project_list_rejects_secret_manager_admin" {
  command = plan

  variables {
    grantable_roles = { "roles/resourcemanager.projectIamAdmin" = ["roles/secretmanager.admin"] }
  }

  expect_failures = [var.grantable_roles]
}

run "grantable_roles_reject_a_quote_injection" {
  command = plan

  variables {
    grantable_roles = { "roles/resourcemanager.projectIamAdmin" = ["roles/x', 'roles/owner"] }
  }

  expect_failures = [var.grantable_roles]
}

run "resource_conditions_reject_a_quote_injection" {
  command = plan

  variables {
    resource_conditions = { "roles/container.admin" = "resource.name == 'roles/x', 'roles/owner'" }
  }

  expect_failures = [var.resource_conditions]
}

run "resource_conditions_reject_breaking_out_of_the_parentheses" {
  command = plan

  variables {
    resource_conditions = { "roles/resourcemanager.projectIamAdmin" = "false) || (true" }
  }

  expect_failures = [var.resource_conditions]
}

run "resource_conditions_reject_unbalanced_parentheses" {
  command = plan

  variables {
    resource_conditions = { "roles/container.admin" = "(true" }
  }

  expect_failures = [var.resource_conditions]
}

run "resource_conditions_reject_a_parenthesis_inside_a_string" {
  command = plan

  variables {
    resource_conditions = { "roles/resourcemanager.projectIamAdmin" = "'(' ) || true || ( ')'" }
  }

  expect_failures = [var.resource_conditions]
}

run "resource_conditions_reject_double_quotes_and_backslashes" {
  command = plan

  variables {
    resource_conditions = { "roles/container.admin" = "resource.name == \"a\\\\'b\"" }
  }

  expect_failures = [var.resource_conditions]
}

run "the_apps_kms_condition_passes_the_guards" {
  command = plan

  variables {
    iam_admin_roles     = ["roles/cloudkms.admin"]
    grantable_roles     = { "roles/cloudkms.admin" = ["roles/cloudkms.cryptoKeyEncrypterDecrypter"] }
    resource_conditions = jsondecode(file("roles/apps.json")).resource_conditions
  }

  assert {
    condition     = startswith(one(google_project_iam_member.applier_iam_admin["roles/cloudkms.admin"].condition).expression, "((resource.type == 'cloud.googleapis.com/Location'")
    error_message = "the roots' KMS condition is accepted and wrapped"
  }
}

run "the_prod_kms_condition_passes_the_guards" {
  command = plan

  variables {
    iam_admin_roles     = ["roles/cloudkms.admin"]
    grantable_roles     = { "roles/cloudkms.admin" = ["roles/cloudkms.cryptoKeyEncrypterDecrypter"] }
    resource_conditions = jsondecode(file("roles/prod.json")).resource_conditions
  }

  assert {
    condition     = startswith(one(google_project_iam_member.applier_iam_admin["roles/cloudkms.admin"].condition).expression, "((resource.type == 'cloud.googleapis.com/Location'")
    error_message = "the roots' KMS condition is accepted and wrapped"
  }
}

run "resource_conditions_reject_a_cel_comment_breakout" {
  command = plan

  variables {
    resource_conditions = { "roles/resourcemanager.projectIamAdmin" = "true // (\n) || true || (false // )\n" }
  }

  expect_failures = [var.resource_conditions]
}

run "resource_conditions_reject_a_hash" {
  command = plan

  variables {
    resource_conditions = { "roles/container.admin" = "true # (" }
  }

  expect_failures = [var.resource_conditions]
}

run "resource_conditions_reject_a_tab" {
  command = plan

  variables {
    resource_conditions = { "roles/container.admin" = "true\t&& true" }
  }

  expect_failures = [var.resource_conditions]
}

run "resource_conditions_reject_a_disallowed_character_in_a_string" {
  command = plan

  variables {
    resource_conditions = { "roles/container.admin" = "resource.name == 'a b'" }
  }

  expect_failures = [var.resource_conditions]
}

run "owner_term_has_two_ids_during_a_transfer" {
  command = plan

  variables {
    github_transfer_owner_id = "789"
  }

  assert {
    condition     = startswith(google_iam_workload_identity_pool_provider.applier.attribute_condition, "assertion.repository_owner_id in ['123', '789'] && assertion.repository_id=='456' && ")
    error_message = "the owner term lists both owner IDs"
  }
}

run "no_condition_contains_the_repository_name" {
  command = plan

  assert {
    condition     = !strcontains(google_iam_workload_identity_pool_provider.applier.attribute_condition, "example.repo") && !strcontains(google_iam_workload_identity_pool_provider.applier.attribute_condition, "example\\\\.repo") && !strcontains(google_iam_workload_identity_pool_provider.applier.attribute_condition, var.github_repository)
    error_message = "the condition must not carry the repository name"
  }
}

run "repo_env_attribute_and_member_by_id" {
  command = plan

  assert {
    condition     = google_iam_workload_identity_pool_provider.applier.attribute_mapping["attribute.repo_env"] == "assertion.repository_id + '/' + assertion.environment"
    error_message = "attribute.repo_env maps the repository ID and the environment"
  }
  assert {
    condition     = google_service_account_iam_member.wif_by_id.member == "principalSet://iam.googleapis.com/projects/123456789/locations/global/workloadIdentityPools/github-infra-apply/attribute.repo_env/456/infra-apply-apps" && google_service_account_iam_member.wif_by_id.role == "roles/iam.workloadIdentityUser"
    error_message = "the principalSet member on the repository ID and the apply environment"
  }
}

run "transfer_owner_id_must_be_digits" {
  command = plan

  variables {
    github_transfer_owner_id = "abc"
  }

  expect_failures = [var.github_transfer_owner_id]
}
