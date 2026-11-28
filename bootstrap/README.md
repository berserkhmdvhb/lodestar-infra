# bootstrap

The resources of the bucket and key live in `modules/gcp-state-backend` (the same module serves
[`prod/`](prod/README.md)); this root enables the APIs and calls it, with `moved` blocks that keep the live state.
Creates the GCS bucket that holds OpenTofu state for the other roots, enables the Cloud KMS, Cloud Storage and
Service Usage APIs (3 `google_project_service` resources; envs/apps needs Service Usage in the project), and the Cloud KMS key that
encrypts that state (OpenTofu native state encryption, `aes_gcm` with the `gcp_kms` key provider).

The bucket is versioned, uses uniform bucket-level access, enforces public access prevention and has
no retention policy (a locked policy cannot be undone). An old version is deleted only when at least
`noncurrent_versions_kept` newer versions exist and it has been noncurrent for `noncurrent_days`.
The key ring, key and bucket have `prevent_destroy`. With `bucket_cmek_enabled = true` the bucket's
default encryption uses the same key. `state_admins` get `roles/storage.objectAdmin` on the bucket
and `roles/cloudkms.cryptoKeyEncrypterDecrypter` on the key.

It also holds every CI identity of this project (`ci.tf`): the read-only planner `tofu-planner`, moved here from
`envs/apps` by the import blocks of `imports.tf`, and, with `enable_applier = true`, the applier `tofu-applier` in its
own pool. Their grants on the state bucket and key are made here, so no CI apply can change them. Setup and secrets:
[`docs/ci-identity-runbook.md`](../docs/ci-identity-runbook.md); the CI apply flow and its rollout:
[`docs/operations/ci-applies.md`](../docs/operations/ci-applies.md).

CI never applies this root. You run every command below yourself; a merge that changes it gets a reminder to.


## Prerequisites

- OpenTofu 1.13.9 (`make tools` from the repository root installs it into `./.tools/bin`).
- Your own credentials: `gcloud auth application-default login`.
- A project you own, with billing on. Export `PROJECT_ID` as its id.
- A project created through the API (not the console or gcloud) needs Service Usage first:
  `gcloud services enable serviceusage.googleapis.com --project="${PROJECT_ID}"`.

## 1. Variables

```bash
cp terraform.tfvars.example terraform.tfvars
```

The copy is git-ignored; never commit it.

Edit `terraform.tfvars`: at least `project_id`, a globally unique `state_bucket_name`, `project_number`,
`billing_account` and the four `ci_*` values of the CI identities ([CI identity runbook, section
2](../docs/ci-identity-runbook.md#2-add-the-variables-to-the-bootstrap)). On a project without a planner, set
`import_ci_planner = false`. On the `apps` project, whose planner `envs/apps` created, keep the default `true`: the
plan then imports it ([CI applies, rollout step 2](../docs/operations/ci-applies.md#step-2-the-apps-project-by-hand)).

## 2. First apply (local state)

From the repository root:

```bash
tofu -chdir=bootstrap init
tofu -chdir=bootstrap plan -out=bootstrap.tfplan
tofu -chdir=bootstrap apply bootstrap.tfplan
```

The state is a plain local `terraform.tfstate` (git-ignored) until step 3.

## 3. Migrate the state into the bucket, encrypted

The exact commands, with a proof after each step before anything is deleted, are in
[`docs/import-runbook.md`](../docs/import-runbook.md), section 1, "Move bootstrap's own state into the
bucket, encrypted". They write the git-ignored `bootstrap/override.tf` (the backend and the encryption
block). The backend needs the literal bucket name, so the commands read it from the `state_bucket` output.
Keep `override.tf`: it is the only record of the backend.

Other roots copy the final shape from `encryption.example.tf.txt`, with the key id in a variable.

## After the module refactor

The state resources now live in `modules/gcp-state-backend` and `main.tf` has `moved` blocks. On a state that
predates the refactor, run:

```bash
tofu -chdir=bootstrap init
tofu -chdir=bootstrap plan
```

`init` installs the module. The plan must show exactly 3 moves (key ring, key, bucket) and `0 to add, 0 to change,
0 to destroy`. Anything else: stop. Then persist the moves and check:

```bash
tofu -chdir=bootstrap apply
tofu -chdir=bootstrap plan
```

The last plan must say `No changes`.

## 4. Verify

```bash
source ~/gke-setup.env
BUCKET="$(tofu -chdir=bootstrap output -raw state_bucket)"
gcloud storage buckets describe "gs://${BUCKET}" --project "${PROJECT_ID}" \
  --format='yaml(versioning,uniform_bucket_level_access,public_access_prevention,retention_policy)'
```

`source ~/gke-setup.env` defines `PROJECT_ID`; or export `PROJECT_ID` yourself.

Expect `versioning.enabled: true`, uniform access enabled, `public_access_prevention: enforced` and
no `retention_policy`. An object under `bootstrap/` in the bucket should not be readable as plain text.

## Tests

`tests/state-moves.bats` (repository root) checks that every pre-refactor address is still here or has a `moved` block.
The state values are tested in the module.

`make test` runs `tofu test` here with a mock provider: no credentials, no API calls.
