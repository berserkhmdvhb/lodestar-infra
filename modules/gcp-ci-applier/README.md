# gcp-ci-applier

The keyless identity that applies a reviewed plan from CI (`apply.yml`). It has its **own pool**
(`github-infra-apply`), never the planner's. A `principal://` member belongs to the pool, not to one provider, so in a
shared pool a pull request job naming the environment could mint the applier's principal through the planner's
provider. One pool per trust boundary closes that.

- The provider condition pins the owner ID (and `github_transfer_owner_id`, while set) and the repository ID, the
  events `push` and `workflow_dispatch`, a workflow file of this repository (`job_workflow_ref` starts with the
  repository claim) and `job_workflow_ref` matching `^[^/]+/[^/]+/\.github/workflows/apply\.yml@refs/heads/main$`.
  No name is in the condition.
- The service account `tofu-applier` has two impersonation members, both only for a job that passed the
  environment's approval gate: `attribute.repo_env/<repo id>/infra-apply-<root>` (survives a rename and a transfer) and,
  until L6.3, `<sub_claim_prefix>:environment:infra-apply-<root>`.
- `project_roles` are bound as they are. Each `iam_admin_roles` binding carries an IAM condition,
  `modifiedGrantsByRole ... hasOnly(grantable_roles[<that role>])`, so it can grant or revoke only the roles of its
  own list (one list per binding, at most 10). An empty list becomes `hasOnly(['none'])`, which admits no grant
  (Google documents `hasOnly()` only with a non-empty list; no role is named `none`).
- A role named in `resource_conditions` is limited to the resources its CEL names: `(<cel>)` on a project role,
  `(<cel>) && <the grant limit>` on an IAM admin role. Each root's lists are in `roles/<root>.json`
  ([`docs/operations/ci-applier-roles.md`](../../docs/operations/ci-applier-roles.md) says why).
- `roles/storage.objectAdmin` on the state bucket (the lock), `roles/cloudkms.cryptoKeyEncrypterDecrypter` on the
  state key, and `billing_roles` (may be empty) on the billing account. Never Owner or Editor.

Inputs: `project_id`, `project_number`, `github_owner_id`, `github_repo_id`,
`sub_claim_prefix`, `github_transfer_owner_id` (default empty), `root` (`apps` or `prod`), `project_roles`, `iam_admin_roles`, `grantable_roles`,
`state_bucket`, `state_kms_key_id`, `billing_account`, `billing_roles`; optional `resource_conditions` (`{}`), `pool_id` (`github-infra-apply`), `pool_display_name` and
`provider_id` (`lodestar-infra-apply-<root>`). Outputs: `applier_workload_identity_provider`,
`applier_service_account`, `applier_attribute_condition`.

Validations: no `roles/owner` or `roles/editor` in any role list; `project_roles` and `iam_admin_roles` must not overlap;
`grantable_roles` has exactly one list per `iam_admin_roles` entry, each at most 10 roles, and the
`roles/resourcemanager.projectIamAdmin` list holds no impersonation, `cloudkms`, `storage` or Secret Manager role
(the conditioned `secretmanager.secretAccessor` aside); every `resource_conditions` key is in `project_roles` or
`iam_admin_roles`; `pool_id` and `provider_id` match `^[a-z0-9-]{4,32}$`.
