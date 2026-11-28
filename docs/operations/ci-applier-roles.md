# The CI applier's roles, per root

This page explains the role lists in `modules/gcp-ci-applier/roles/apps.json` and `prod.json`. The bootstrap roots
read those files (design 5.7). `tests/applier-roles.bats` keeps `grantable_roles` equal to the roles that each
root's module tree grants.

- **Scope:** each root's tree is `envs/<root>/*.tf` plus every module it calls. `modules/gcp-ci-planner` is left
  out, because it moves to bootstrap (L5.3).
- **Choice:** each role is the narrowest *predefined* role that can create, update and delete the resource type,
  and read it for the plan. No custom roles, and never `roles/owner` or `roles/editor`.
- **Not listed:** the module itself grants `roles/storage.objectAdmin` on the state bucket and
  `roles/cloudkms.cryptoKeyEncrypterDecrypter` on the state key. Those two grants are the applier's only access to
  the state backend.
- **Resource types a root switches off are not given a role.** These are the registry in `envs/apps`
  (`enabled = false`), previews (`enable_previews = false`) and the custom role in `gcp-github-wif`
  (`create_custom_connect_role = false`). Turning one on means adding its role in bootstrap first. Their *granted*
  roles are still in `grantable_roles`, because the test compares role literals, not instances.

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

The same as `envs/apps`, without the registry module, and with:

| Resource type | Role | Why |
| --- | --- | --- |
| `google_project_iam_custom_role` (`gkeDnsConnect`, `modules/gcp-gke-connect-role`) | `roles/iam.roleAdmin` (project) | `iam.roles.create/update/delete/get`. It is an admin role without IAM power. |

`resource_conditions` limits `cloudkms.admin` to the key ring `prod-gke`.

## grantable_roles

These are the roles granted under each tree, including the defaults of variables and the branches that are
switched off.

| Role | Granted by | apps | prod |
| --- | --- | --- | --- |
| `roles/cloudkms.cryptoKeyEncrypterDecrypter` | `gcp-gke-secrets-key`, GKE agent on the GKE key | yes | yes |
| `roles/container.defaultNodeServiceAccount` | `gcp-node-sa` | yes | yes |
| `roles/logging.logWriter`, `roles/monitoring.metricWriter`, `roles/monitoring.viewer`, `roles/stackdriver.resourceMetadata.writer` | `gcp-node-sa` when `use_default_node_role = false` | yes | yes |
| `roles/iam.workloadIdentityUser` | `gcp-github-wif`, on the deployer and drift service accounts | yes | yes |
| `roles/secretmanager.secretAccessor` | `gcp-secrets`, `gcp-platform-secret` (conditioned) | yes | yes |
| `roles/container.clusterViewer` | `gcp-github-wif`, `deployer_cluster_role` default | yes | yes |
| `roles/artifactregistry.reader` | `gcp-registry` (off in apps) | yes | no |
| `projects/${project_id}/roles/gkeDnsConnect` | `envs/prod` passes `module.connect_role.role_name` | no | yes |

**Limit:** each list has 10 roles. Google allows at most 10 values in the `hasOnly()` list ("Set limits on granting
roles"). A new role needs one removed first: for example, the four classic node roles can go if
`use_default_node_role` stays `true`.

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
| `google_project_iam_custom_role` (prod) | IAM | **no**: role edits are not IAM-policy changes |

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
- **`container.clusterAdmin` and `secretmanager.admin` hold `cloudkms.keyHandles.*`** (Autokey). Key handles can
  only create new keys in an Autokey project; they cannot touch an existing ring. `KeyHandle` is not a resource
  type that conditions can name, so this stays unscoped. It is listed below.

## Admin roles: reach to the CI identities, the state backend and audit settings

The CI identities (`tofu-planner`, `tofu-applier`, pools `github-infra` and `github-infra-apply`) live in the same
projects, in bootstrap. Resource attributes exist for KMS, Compute (some types), GKE clusters, Resource Manager
projects and Secret Manager, but **not for IAM, Service Usage, Artifact Registry or Cloud Billing**.

| Role | CI identities | State backend | Audit settings | Scoped by IAM |
| --- | --- | --- | --- | --- |
| `resourcemanager.projectIamAdmin` | yes: a project-level grant of `iam.workloadIdentityUser` (grantable) would let any principal impersonate them | yes: a project-level grant of `cloudkms.cryptoKeyEncrypterDecrypter` (grantable) covers the state key | yes: `google_project_iam_audit_config` | roles only (`modifiedGrantsByRole`); the project is the only resource |
| `iam.serviceAccountAdmin` | yes: it can delete, disable or re-permission `tofu-planner` and `tofu-applier` | no | no | roles only; IAM has no resource attributes |
| `iam.workloadIdentityPoolAdmin` | yes: it can change or delete the CI pools and providers, for example by widening a provider's condition | no | no | no |
| `iam.serviceAccountUser` | yes: `actAs` on every service account, so a node pool could run as `tofu-applier` | no | no | no |
| `iam.roleAdmin` (prod) | yes, indirectly: see below | no | no | no |
| `serviceusage.serviceUsageAdmin` | yes: disabling `iam`/`sts`/`iamcredentials` | yes: disabling `cloudkms` or `storage` makes the backend unusable | no | no |
| `cloudkms.admin` | no | **no**: resource-scoped away | no | yes, by resource and by role |
| `compute.networkAdmin` | no | no | no | roles only; the network types are not in the resource list |
| `container.clusterAdmin` | no | no, but `keyHandles` (above) | no | not needed |
| `secretmanager.admin` | no | no, but `keyHandles` (above) | no | roles only. It can also read every secret value (`versions.access`) |
| `billing.costsManager` | no | no | no | no. It covers every budget on the billing account |

## Not enforced by IAM

These are left to the plan's privileged-IAM and identity-change checks (design 5.4, task L5.4), the approval
gate and the audit logs. L5.4's guard should fail on each:

1. **Any `google_project_iam_audit_config` change.** `modifiedGrantsByRole` does not limit it.
2. **Any custom role change** (`google_project_iam_custom_role`).
   - Google warns not to let a limited IAM admin grant a custom role they can modify ("Set limits on granting
     roles"). Prod's applier both edits and grants `gkeDnsConnect`, so an edit could add `setIamPolicy` to it and
     give full IAM power.
3. **A project-level grant (`google_project_iam_*`) of `iam.workloadIdentityUser` or
   `cloudkms.cryptoKeyEncrypterDecrypter`.** The trees grant these only on a service account and on the GKE key.
4. **Any service account, its IAM, or any pool or provider** that the env inventory doesn't list, above all
   `tofu-planner`, `tofu-applier`, `github-infra` and `github-infra-apply`.
5. **A node service account other than the root's node SA** on a cluster or node pool (`actAs`).
6. **Disabling a service**, or `disable_on_destroy = true`, on `google_project_service`.
7. **Key handles** (`cloudkms.keyHandles.*` via `container.clusterAdmin` and `secretmanager.admin`). The trees
   don't use them.
