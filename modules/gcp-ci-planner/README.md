# gcp-ci-planner

A read-only, keyless identity for this repository's CI: pull request plans and the weekly drift run
(`plan.yml`, `drift.yml`). It is separate from the pool of `gcp-github-wif` (which trusts only the
application deploy workflows) and creates its own pool (`github-infra`) and provider (`lodestar-infra`).

- The provider condition admits only the owner ID (and `github_transfer_owner_id`, while set), this repository's ID,
  a subject with no environment (`^repo:[^:]+:(pull_request|ref:refs/heads/main)$`, in both modes), a workflow file of
  this repository (`job_workflow_ref` starts with the repository claim), the events `pull_request`, `schedule` and
  `workflow_dispatch`, and the workflow refs `plan.yml` and `drift.yml` on `main` or a pull request merge ref. No
  name is in the condition.
- The service account `tofu-planner` may be impersonated by the repository ID alone: the member
  `attribute.planner_repo/<repo id>` (the provider maps `assertion.repository_id`), which survives a rename and a
  transfer. Until L6.3 the two subject members built from `sub_claim_prefix` (`<prefix>:pull_request` and
  `<prefix>:ref:refs/heads/main`) stay beside it. The jobs must not use GitHub environments.
- Roles: `roles/viewer`, `roles/iam.securityReviewer` and `roles/serviceusage.serviceUsageConsumer` on the
  project (the last because requests are billed to the project); `roles/storage.objectViewer` on the state
  bucket only; `roles/cloudkms.cryptoKeyEncrypterDecrypter` on the state key only (the `gcp_kms` key provider
  calls Encrypt as well as Decrypt); `roles/billing.viewer` on the billing account, which includes cost data
  (custom billing roles need an organization). Nothing writes; a test fails on any write or admin role.
- The module enables `cloudbilling.googleapis.com` in the project: requests are billed to the project
  (`user_project_override`), so the billing-account role binding fails with `SERVICE_DISABLED` otherwise.

Inputs: `project_id`, `project_number`, `github_owner_id`, `github_repo_id`,
`sub_claim_prefix`, `state_bucket`, `state_kms_key_id`, `billing_account` (all required), `pool_id`,
`provider_id`, `github_transfer_owner_id` (default empty: a second owner ID admitted during a transfer; empty or digits), `admits_apply` (default false: also admit `apply.yml` on `refs/heads/main` with `push` or `workflow_dispatch`, as a second clause) and display names. Outputs: `ci_workload_identity_provider`, `ci_service_account`.
