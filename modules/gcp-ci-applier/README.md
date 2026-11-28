# gcp-ci-applier

The keyless identity that applies a reviewed plan from CI (`apply.yml`). It adds a provider to the pool
`github-infra`, which `gcp-ci-planner` creates (call the planner with `admits_apply = true` in the same root).

- The provider condition pins the owner ID and repository ID, the events `push` and `workflow_dispatch`, and
  `job_workflow_ref` exactly `<owner>/<repo>/.github/workflows/apply.yml@refs/heads/main` (dots escaped).
- The service account `tofu-applier` has one impersonation member:
  `<sub_claim_prefix>:environment:infra-apply-<root>`, so only a job that passed the environment's approval gate.
- `project_roles` are bound as they are. Each `iam_admin_roles` binding carries an IAM condition,
  `modifiedGrantsByRole ... hasOnly([grantable_roles])`, so it can grant or revoke only those roles.
- `roles/storage.objectAdmin` on the state bucket (the lock), `roles/cloudkms.cryptoKeyEncrypterDecrypter` on the
  state key, and `billing_roles` (may be empty) on the billing account. Never Owner or Editor.

Inputs: `project_id`, `project_number`, `github_repository`, `github_owner_id`, `github_repo_id`,
`sub_claim_prefix`, `root` (`apps` or `prod`), `project_roles`, `iam_admin_roles`, `grantable_roles`,
`state_bucket`, `state_kms_key_id`, `billing_account`, `billing_roles`; optional `pool_id` (`github-infra`) and
`provider_id` (`lodestar-infra-apply-<root>`). Outputs: `applier_workload_identity_provider`,
`applier_service_account`, `applier_attribute_condition`.
