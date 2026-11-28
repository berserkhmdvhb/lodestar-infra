# The CI applier's roles, per root

This page explains the role lists in `modules/gcp-ci-applier/roles/apps.json` and `prod.json`. The bootstrap roots
read those files (design 5.7). `tests/applier-roles.bats` keeps each `grantable_roles` list equal to the roles
that each root's module tree grants.

- **Scope:** each root's tree is `envs/<root>/*.tf` plus every module it calls. `modules/gcp-ci-planner` is left
  out, because it moves to bootstrap (L5.3).
- **Choice:** each role is the narrowest *predefined* role that can create, update and delete the resource type,
  and read it for the plan. No custom roles, and never `roles/owner` or `roles/editor`.
- **Not listed:** the module itself grants `roles/storage.objectAdmin` on the state bucket and
  `roles/cloudkms.cryptoKeyEncrypterDecrypter` on the state key. Those two grants are the applier's only access to
  the state backend.
- **Resource types a root switches off are not given a role.** These are the registry in `envs/apps`
  (`enabled = false`), previews (`enable_previews = false`) and the custom role in `gcp-github-wif`
  (`create_custom_connect_role = false`). Turning one on means adding its role in bootstrap first.
- **`grantable_roles` is one list per IAM admin binding.** It is keyed by the `iam_admin_roles` entry, so each
  binding's `hasOnly` lists only the roles that the roots grant through the resource types that role administers.

Placeholders: `${project_id}` and `${region}` are the bootstrap root's variables of the same name. Bootstrap
substitutes them with `replace()` (L5.3). No real value is committed.

## Role permissions, sources

The permission lists below are from Google's role reference, read on 2026-11-28:
`https://cloud.google.com/iam/docs/roles-permissions/<service>`, with `<service>` one of `cloudkms`, `compute`,
`container`, `iam`, `resourcemanager`, `secretmanager`, `serviceusage` or `billing`. Conditions are from
"Resource attributes for IAM Conditions" (`https://cloud.google.com/iam/docs/conditions-resource-attributes`).
Grant limits are from "Attribute reference for IAM Conditions", section "IAM API attributes"
(`https://cloud.google.com/iam/docs/conditions-attribute-reference`), and "Set limits on granting roles"
(`https://cloud.google.com/iam/docs/setting-limits-on-granting-roles`).

## envs/apps

| Resource type | Role | Why |
| --- | --- | --- |
| `google_project_service` | `roles/serviceusage.serviceUsageAdmin` (project) | `serviceusage.services.enable/get/list`. It also gives `services.use`, which `user_project_override` needs. No narrower predefined role can enable services. It is an admin role without IAM power. |
| `google_project_iam_audit_config` | `roles/resourcemanager.projectIamAdmin` (IAM admin) | The audit config is part of the project allow policy (`projects.getIamPolicy/setIamPolicy`). |
| `google_project_iam_member` (node SA, deployers, drift readers, External Secrets) | `roles/resourcemanager.projectIamAdmin` (IAM admin) | `resourcemanager.projects.setIamPolicy`, the narrowest role for project bindings, as Google recommends for a limited IAM admin. |
| `google_kms_key_ring`, `google_kms_crypto_key` | `roles/cloudkms.admin` (IAM admin, resource-scoped) | `cloudkms.keyRings.create/get`, `cryptoKeys.create/get/update`. No narrower predefined role creates key rings. It holds `cryptoKeys.setIamPolicy`, so it is an IAM admin role. |
| `google_kms_crypto_key_iam_member` (GKE agent) | `roles/cloudkms.admin` | `cloudkms.cryptoKeys.getIamPolicy/setIamPolicy` on the GKE secrets key. |
| `google_compute_network`, `_subnetwork`, `_router`, `_router_nat` | `roles/compute.networkAdmin` (IAM admin) | `compute.networks.*`, `subnetworks.*`, `routers.*`. It holds `compute.subnetworks.setIamPolicy` and other `setIamPolicy` permissions, so it is an IAM admin role. |
| `google_service_account` (node SA, deployers, drift readers) | `roles/iam.serviceAccountAdmin` (IAM admin) | `iam.serviceAccounts.create/update/delete/get`. |
| `google_service_account_iam_member` (`iam.workloadIdentityUser`) | `roles/iam.serviceAccountAdmin` | `iam.serviceAccounts.getIamPolicy/setIamPolicy`. |
| `google_iam_workload_identity_pool`, `_provider` | `roles/iam.workloadIdentityPoolAdmin` (IAM admin) | `iam.workloadIdentityPools.*` and `workloadIdentityPoolProviders.*`. The pool resource has `setIamPolicy` (IAM REST reference), so it is treated as IAM-granting. |
| `google_secret_manager_secret` | `roles/secretmanager.admin` (IAM admin) | `secretmanager.secrets.create/delete/get/update`. No narrower predefined role creates secrets. It holds `secrets.setIamPolicy`. |
| `google_container_cluster`, `google_container_node_pool` | `roles/container.clusterAdmin` | `container.clusters.create/update/delete/get`. It has no Kubernetes RBAC write (unlike `container.admin`). Node pools use `clusters.update`. |
| (cluster and node pool) node service account | `roles/iam.serviceAccountUser` | `iam.serviceAccounts.actAs`: creating nodes that run as the node service account. |
| `google_billing_budget` | `roles/billing.costsManager` (billing account) | `billing.budgets.create/update/delete/get`. This is the narrowest budget role. |

**Lists:**
- `project_roles`: `container.clusterAdmin`, `iam.serviceAccountUser`, `serviceusage.serviceUsageAdmin`.
- `iam_admin_roles`: `cloudkms.admin`, `compute.networkAdmin`, `iam.serviceAccountAdmin`,
  `iam.workloadIdentityPoolAdmin`, `resourcemanager.projectIamAdmin`, `secretmanager.admin`.
- `billing_roles`: `billing.costsManager`.
- `resource_conditions`: `cloudkms.admin` is limited to the key ring `gke` (see "The state backend is out of
  reach").

**Not given a role, because it is switched off:** `google_artifact_registry_repository` and its IAM member. That
would need `roles/artifactregistry.admin`.

## envs/prod

The same lists as `envs/apps`. The registry module is not called.
- **The custom role:** `google_project_iam_custom_role` (`gkeDnsConnect`, `modules/gcp-gke-connect-role`) gets **no
  applier role.** Task L5.3 moves its definition to `bootstrap/prod`. Editing a role and granting it from one
  identity is a full escalation ("Set limits on granting roles"), so prod's applier holds no `roles/iam.roleAdmin`.
  Until L5.3, `envs/prod` still declares the role, and a CI apply could not change it.
- **The grant:** `projects/${project_id}/roles/gkeDnsConnect` stays in the project-level list, because the deployers
  and drift readers are granted it.
- **`resource_conditions`** limits `cloudkms.admin` to the key ring `prod-gke`.

## grantable_roles, per binding

Each list holds the roles granted through that admin role's resource types. These include variable defaults and
switched-off branches, because the test counts role literals, not instances. `tests/applier-roles.bats` maps each
IAM grant resource type to its admin role, and an unmapped type fails it.

| Binding (`iam_admin_roles`) | Resource types it grants through | apps | prod |
| --- | --- | --- | --- |
| `resourcemanager.projectIamAdmin` | `google_project_iam_member` | `container.clusterViewer` (the `deployer_cluster_role` default), `container.defaultNodeServiceAccount` and the four classic node roles (`logging.logWriter`, `monitoring.metricWriter`, `monitoring.viewer`, `stackdriver.resourceMetadata.writer`), `secretmanager.secretAccessor` | the same, plus `projects/${project_id}/roles/gkeDnsConnect` |
| `iam.serviceAccountAdmin` | `google_service_account_iam_member` | `iam.workloadIdentityUser` | the same |
| `cloudkms.admin` | `google_kms_crypto_key_iam_member` | `cloudkms.cryptoKeyEncrypterDecrypter` | the same |
| `compute.networkAdmin`, `iam.workloadIdentityPoolAdmin`, `secretmanager.admin` | none in the trees | empty: they grant nothing | empty |

**Not in any list:** `roles/artifactregistry.reader` (`gcp-registry`, off in apps). No applier role administers
the registry, and Artifact Registry does not honour `modifiedGrantsByRole`.

**The project-level list never holds** `iam.workloadIdentityUser`, `iam.serviceAccountUser`,
`iam.serviceAccountTokenCreator`, `iam.serviceAccountKeyAdmin`, any `cloudkms.*`, any `storage.*`, or any
`secretmanager.*` other than `secretAccessor`. A module validation enforces this.
- Project-wide, those roles would reach every service account, the state key or bucket, or every secret.
- `secretAccessor` is allowed because the roots grant it at project level only with a secret-name `startsWith`
  condition (the workload-identity pattern).

**Limit:** each list has at most 10 roles. Google allows at most 10 values in `hasOnly()` ("Set limits on granting
roles"), and the module validates this. The longest list today is prod's project-level list, with 8.

**An empty allowed list.** Three bindings may grant nothing: `compute.networkAdmin`,
`iam.workloadIdentityPoolAdmin` and `secretmanager.admin` (an empty list in `roles/<root>.json`). Google documents
`hasOnly()` only with a non-empty list of role names; it never says whether `hasOnly([])` is accepted:
- "Set limits on granting roles" (<https://cloud.google.com/iam/docs/setting-limits-on-granting-roles>, "Write a
  condition expression to limit role granting"): "replace roles with a list of the roles that the principal is
  allowed to grant or revoke ... You can include up to 10 values in the list of allowed roles. All of these values
  must be string constants."
- "Attribute reference for IAM Conditions" (<https://cloud.google.com/iam/docs/conditions-attribute-reference>,
  `hasOnly()`): "items: A list of items with type T. Each item is a value that the API attribute is allowed to
  contain." Its examples all have at least one role.
- "Lint conditions in allow policies" (<https://cloud.google.com/iam/docs/linting-policies>): `HasOnlyListLengthCheck`
  flags more than 10 elements, and names no minimum.

So the module never writes `hasOnly([])`. An empty list becomes `hasOnly(['none'])`, a documented form: one string
constant. It admits no grant, because no role is named `none`: a role name is always a full path, `roles/...`,
`projects/{PROJECT_ID}/roles/...` or `organizations/{ORGANIZATION_ID}/roles/...` (the `name` field of the IAM `Role`
resource, <https://cloud.google.com/iam/docs/reference/rest/v1/roles>). A request that modifies no binding still
passes, as documented ("If the iam.googleapis.com/modifiedGrantsByRole attribute contains the default value ([]),
the function returns true"). Rollout step 2c (and step 5) lints every applier condition before the apply.

## Where modifiedGrantsByRole is honoured

Per "Attribute reference for IAM Conditions" ("IAM API attributes"):
- **Accepted on:** only projects, folders and organizations accept the condition in their allow policies. The
  applier's IAM admin bindings are project bindings.
- **Recognised by services:** these include Cloud KMS, Compute Engine, IAM, Resource Manager and Secret Manager.
- **A service that does not recognise it fails the request.**

| Resource type in the trees | Service | Honoured |
| --- | --- | --- |
| `google_project_iam_member` | Resource Manager | yes |
| `google_service_account_iam_member` | IAM | yes |
| `google_kms_crypto_key_iam_member` | Cloud KMS | yes |
| `google_artifact_registry_repository_iam_member` (off in apps) | Artifact Registry | **no**: not in the list, so the request fails. It's off, and no applier role can set registry IAM. |
| `google_project_iam_audit_config` | Resource Manager | **no**: an audit-config-only change modifies no role binding, so the attribute is `[]` and `hasOnly` is true |

## The state backend is out of reach

Every applier role that can act on Cloud KMS or Cloud Storage at project level is checked here:
- **`roles/cloudkms.admin`** carries a resource condition in `resource_conditions` (KMS names use the project ID).
  It admits only:
  - the location `projects/${project_id}/locations/${region}`, as type `cloud.googleapis.com/Location`. Google
    lists that type as the parent of key rings, for `keyRings.create`;
  - the GKE key ring, by exact name: `gke` in apps, `prod-gke` in prod;
  - that ring's keys and key versions, by name prefix.

  It never admits the state ring (`tofu-state` by default). Requests on any other KMS type (import jobs, EKM) are
  denied.
- **No other role holds `storage.*`**, or `cloudkms.*` on key rings or keys.
- **The project-level IAM admin can't grant a KMS or Storage role** (see its list above). So the state key and
  bucket can't be reached through a project-wide grant either.
- **`container.clusterAdmin` and `secretmanager.admin` hold `cloudkms.keyHandles.*`** (Autokey). Key handles can
  only create new keys in an Autokey project; they cannot touch an existing ring. `KeyHandle` is not a resource
  type that conditions can name. This is accepted below.

## Admin roles: reach to the CI identities, the state backend and audit settings

The CI identities (`tofu-planner`, `tofu-applier`, pools `github-infra` and `github-infra-apply`) live in the same
projects, in bootstrap. Resource attributes exist for KMS, Compute (some types), GKE clusters, Resource Manager
projects and Secret Manager, but **not for IAM, Service Usage, Artifact Registry or Cloud Billing**.

| Role | CI identities | State backend | Audit settings | Scoped by IAM |
| --- | --- | --- | --- | --- |
| `resourcemanager.projectIamAdmin` | no: its list holds no impersonation role | no: its list holds no KMS or Storage role | yes: `google_project_iam_audit_config` | its own list of roles; the project is the only resource |
| `iam.serviceAccountAdmin` | yes: it can delete, disable or re-permission `tofu-planner` and `tofu-applier`. That includes granting `iam.workloadIdentityUser` on them. | no | no | its own list of roles; IAM has no resource attributes |
| `iam.workloadIdentityPoolAdmin` | yes: it can change or delete the CI pools and providers, for example by widening a provider's condition | no | no | no |
| `iam.serviceAccountUser` | yes: `actAs` on every service account, so a node pool could run as `tofu-applier` | no | no | no |
| `serviceusage.serviceUsageAdmin` | yes: disabling `iam`/`sts`/`iamcredentials` | yes: disabling `cloudkms` or `storage` makes the backend unusable | no | no |
| `cloudkms.admin` | no | **no**: resource-scoped away | no | yes, by resource and by role |
| `compute.networkAdmin` | no | no | no | roles (empty list: `hasOnly(['none'])`, above); the network types are not in the resource list |
| `container.clusterAdmin` | no | no, but `keyHandles` (above) | no | not needed |
| `secretmanager.admin` | no | no, but `keyHandles` (above) | no | roles (empty list: `hasOnly(['none'])`). It can also read every secret value (`versions.access`) |
| `billing.costsManager` | no | no | no | no. It covers every budget on the billing account |

## Not enforced by IAM

These risks are accepted. What still controls each one:
- the owner's approval of every apply (design 5.5);
- the plan's privileged-IAM and identity-change guards (design 5.4, task L5.4);
- the audit logs.

1. **Service-account-level IAM.**
   - `iam.serviceAccountAdmin` can grant `iam.workloadIdentityUser` on *any* service account, including
     `tofu-planner` and `tofu-applier`. It can also delete or disable them. `iam.workloadIdentityPoolAdmin` can
     change the CI pools and providers, and `iam.serviceAccountUser` can attach any service account to nodes.
   - Google offers no resource scoping for IAM resources.
   - Control: L5.4's privileged guard fails on any service-account-level IAM (`google_service_account_iam_*`) and
     any `google_service_account_key`. Its identity guard fails on any change under `modules/gcp-github-wif` and on
     any workload identity pool or provider. A service account itself is not guarded.
2. **Service Usage.**
   - `serviceusage.serviceUsageAdmin` can disable `cloudkms`, `storage`, `iam` or `sts`, which breaks the backend
     or the CI identities.
   - Control: disabling a service is a delete of its `google_project_service`, which the destroy guard catches.
3. **Billing.**
   - `billing.costsManager` covers every budget on the billing account; Billing has no resource attributes.
   - Control: the approval and the audit logs for budgets. The privileged guard fails on any billing-account IAM
     (`google_billing_account_iam_*`).
4. **Audit config.**
   - `google_project_iam_audit_config` changes aren't limited by `modifiedGrantsByRole`.
   - Control: the privileged guard fails on any audit config change, and on any change to a project, folder or
     organization IAM policy (its `auditConfigs`).
5. **`cloudkms.keyHandles.*`** (Autokey), in `container.clusterAdmin` and `secretmanager.admin`.
   - It can't be named by a condition, and it can't reach the state ring. The trees don't use it.
   - Control: the approval and the audit logs.
6. **The KMS location-name format.**
   - Google's page doesn't list the name format for `cloud.googleapis.com/Location`. The condition assumes
     `projects/<project-id>/locations/<region>`.
   - It fails closed: a wrong format only blocks `keyRings.create`. The first apply that creates a key ring
     proves it.
7. **An unconditioned project-wide `secretAccessor` grant.**
   - A compromised applier could grant `secretAccessor` project-wide without a condition, and reach secrets the
     roots don't manage. The applier already reaches the roots' own secrets through `secretmanager.admin` and its
     GKE admin role.
   - Control: L5.4's privileged guard catches an unconditioned project-level `secretAccessor` at plan time.
   - Follow-up: move to per-secret grants (`google_secret_manager_secret_iam_member`).

8. **Principal Access Boundary policy bindings.**
   - `resourcemanager.projectIamAdmin` also holds `resourcemanager.projects.createPolicyBinding`,
     `updatePolicyBinding` and `deletePolicyBinding`, and `modifiedGrantsByRole` does not limit them.
   - A PAB policy only narrows access. The policies themselves live in an organization
     (`organizations/<org>/locations/global/principalAccessBoundaryPolicies`), and a binding needs one.
   - Control: L5.4's guard fails on any `google_iam_principal_access_boundary_policy` or policy-binding resource.

**Open issue for the owner:** a detection control for the CI identities' IAM, for example a scheduled read-only
check of `bootstrap/`'s state.
