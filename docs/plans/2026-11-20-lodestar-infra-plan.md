# lodestar-infra: implementation plan

> **For agentic workers:** REQUIRED SUB-SKILL: use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to carry out this plan task by task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** the shared platform as code. That's the GKE cluster and its Google Cloud foundations, plus the Cloudflare zone, tunnel and Access, which host Kynosura and the fullstack template. All of it is written and tested **without applying anything**, so the owner's setup becomes a reviewed `tofu apply`.

**Architecture:**
- OpenTofu, with small modules (`modules/gcp-*`, `modules/cloudflare-*`) composed per environment (`envs/dev`).
- State in a versioned, locked GCS bucket, created by a one-time `bootstrap/` stack.
- Every resource maps to a step in the two setup guides, and the guides' verification steps stay the acceptance tests after apply.

**Tech stack:** OpenTofu (an exact version), the `hashicorp/google` provider (a pinned major), the `cloudflare/cloudflare` provider v5 (pinned), tflint (with the google ruleset), checkov, `tofu test` with mock providers, pre-commit and GitHub Actions.

**Spec:** these, in the fullstack template repository:
- `wiki/plans/2026-11-20-github-actions-migration-design.md`, v2.1, §7.9 and §11 item 11;
- the guides `wiki/gke-cluster-setup.md` and `wiki/cloudflare-setup.md`. They're the source of the resource settings.

## Global constraints

- **The agent never applies anything and never uses cloud credentials.** No agent step calls a cloud API, except provider downloads from the OpenTofu registry. Modules are proven with `tofu validate`, `tofu test` with mock providers, tflint and checkov. Since 2026-11-27, the owner runs plan and apply with their own login, and only after review:
  - the one-time bootstrap apply (the state bucket and its key);
  - the import apply, which writes state only.

  The owner's no-change `tofu plan` is the acceptance test of phase 1.
- **CI applies non-bootstrap roots after the owner's approval; the agent still never applies.** (Phase 5, 2026-11-28.)
- **Provider and tool versions:** pinned. `.terraform.lock.hcl` is committed for every root, with hashes for `linux_amd64` and `darwin_arm64`.
- **Never in Git:** `*.tfstate*`, `*.tfvars`, `.terraform/`, plan files, tokens, account IDs and project numbers. `*.tfvars.example` files carry placeholders only.
- **Security defaults are the guides' settings, or stricter:**
  - private nodes;
  - Dataplane V2;
  - Workload Identity;
  - Shielded nodes;
  - the release channel;
  - the DNS-based control-plane endpoint;
  - least-privilege node and deployer service accounts;
  - WIF conditions on `repository_owner_id` **and** `repository_id`, and one deployer per environment, bound to the repository's OIDC subject for that environment. Repositories created after 2026-07-15 use GitHub's immutable subjects, `repo:<owner>@<owner_id>/<repo>@<repo_id>:environment:<env>`. Older ones use `repo:<owner>/<repo>:environment:<env>` unless they opt in. The prefix is an input; never assume the old form;
  - Cloudflare Full (strict), TLS 1.2 minimum, DNSSEC, and CAA/SPF/DMARC.
- **This is a public repository:** no secrets, no real domains or IDs in examples, and every action pinned by SHA.
- **TDD:** every module has a `tofu test` file with mock providers, asserting its security settings.

## Progress

| Phase | Theme | Tasks | Status |
|---|---|---|---|
| 0 | Scaffold | L0.1 | **done** (2026-11-20) |
| 1 | State and Google Cloud | L1.1 to L1.7 | **done** (2026-11-27; see "Phase 1 closed" under L1.7). It imports the owner's by-hand GKE setup; see "Carried from the owner's by-hand setup" below |
| 2 | Cloudflare | L2.0 to L2.3 | L2.0 built (PR #7, 2026-11-27); the owner sets Cloudflare up by hand first, then L2.1 to L2.3 import it |
| 3 | Environments, CI and docs | L3.1 to L3.3 | not started (largely superseded by L1.5 to L1.7 and phase 4) |
| 4 | A separate production environment | L4.1 to L4.7 | L4.1 to L4.5 built and reviewed (PR #10, 2026-11-27); the owner applies after the Cloudflare setup; L4.6 and L4.7 after production is live |
| 5 | CI applies (plan in CI, the owner approves, CI applies) | L5.1 onward | L5.1 to L5.8 merged (PR #14, 2026-11-28); L5.9 steps 1 to 4 done (2026-12-05): CI applies are live (`APPLY_ENABLED=true`, the owner approves each apply). Step 5 waits for production |
| 6 | CI logins that survive a rename or a transfer | L6.1 to L6.4 | L6.1 and L6.2 merged (PR #19) and applied (2026-12-05). The same day this repository moved to `lodestar-platform/infra` and the template to `lodestar-platform/fullstack_template`, and both owner swaps are applied (`bootstrap/`, then `envs/apps`). Next: L6.3 |

### Task L0.1: Scaffold
**Files:** `README.md` (purpose, layout, the apply workflow, links to the guides), `LICENSE` (Apache-2.0), `.gitignore`, `.pre-commit-config.yaml` (tofu fmt and validate, tflint, checkov, gitleaks), `tools/pins.tsv` and `scripts/tools.sh` (checksum-verified install into `.tools/bin` of tofu, tflint and checkov through `uv tool`), and a `Makefile` (`tools fmt validate lint test check`).
- [x] **Verify:** `make tools check` passes on an empty tree.

**Executed (2026-11-20, commits e767ba5 and e68f124):**
- **What exists:** `README.md`, `LICENSE` (Apache-2.0, byte-identical to GitHub's text), `.gitignore`, `.pre-commit-config.yaml` (local hooks only, so pre-commit never downloads), `.tflint.hcl`, `tools/pins.tsv`, `tools/requirements/`, `scripts/tools.sh`, `scripts/safe_extract.py`, `tests/tools.bats` and a `Makefile`.
- **The installer** is ported from the fullstack template: each download is checked against its sha256 before it's unpacked, tar archives go through `filter="data"`, and the Python tools are hash-pinned.
- **A zip branch was added,** because tflint ships zips. It refuses `..` names, absolute names, symlinks and special files, and a setuid bit never survives.
- **Pins:** tofu 1.13.9, tflint 0.66.0, the google ruleset 0.41.0 (installed from a verified archive, so `tflint --init` fetches nothing), gitleaks 8.30.1, shellcheck 0.11.0, bats 1.14.0, checkov 3.4.5 and pre-commit 4.7.0.
- **Results:** `make check` on the empty tree exits 0, with a "no OpenTofu roots yet" line from each target. bats: 14/14.
- **Review:** one Important issue, the zip branch had a single test; it was fixed in round 1 with four more cases. The controller also fixed one trailing newline in the LICENSE. Re-reviewed clean.
- **Carried to L1.1:** the docstring wording, a comment on mode-less zip members, a note that the bats hash isn't vendor-attested, checkov `--skip-path .tools`, and a first `pre-commit run --all-files`.

### Task L1.1: The state bootstrap
**Files:** `bootstrap/` (a GCS bucket with versioning, uniform bucket-level access, public access prevention, an optional CMEK key, and a retention lock on noncurrent versions), plus `bootstrap/README.md` (a one-time apply with local state, then migrate).
- [x] **Tests:** the bucket is versioned, has uniform access and prevents public access.

**Executed (2026-11-27, commits 9c28345, 9363eb0 and 4da8033):**
- **What exists:** `bootstrap/`, with:
  - the `cloudkms` and `storage` APIs;
  - a KMS key ring and key (rotation a variable, 90 days by default; `prevent_destroy`);
  - the state bucket: versioned, uniform access, public access prevention enforced, `force_destroy = false`, `prevent_destroy`, and a noncurrent-version rule needing both age and count;
  - optional CMEK, with the storage agent granted before the bucket uses the key;
  - optional `state_admins` (bucket and key bindings), with a validation that refuses `allUsers` and `allAuthenticatedUsers`;
  - the `state_bucket` and `kms_key_id` outputs.
- **Shape:** the root is in its first-apply shape (local state). The README's migration step adds the `gcs` backend and the `aes_gcm` + `gcp_kms` encryption in an untracked `override.tf`. `encryption.example.tf.txt` holds the final block that other roots copy.
- **Pins:** google provider 8.12.0 (2026-11-17), tofu 1.13.9.
- **Results:** `tofu test` 9/9, with mock provider, plan only; `make check` and `pre-commit run --all-files` green. checkov skips only CKV_GCP_62 (bucket access logs), with the reason inline.
- **Also:** the L0.1 deferred minors (the `safe_extract.py` docs and comment, the bats pin note, checkov `--skip-path .tools`).
- **Review:** spec ✅. One Important finding: the public-member test asserted nothing. Fixed in round 1 with the validation and two `expect_failures` runs, and re-reviewed clean. Four minors are deferred to the phase review, one of them a README sentence to correct before the owner applies.

### Task L1.2: Google Cloud network and identity modules
**Files:**
- `modules/gcp-network` (VPC, subnet with secondary ranges, Private Google Access, router plus NAT with error logging);
- `modules/gcp-node-sa` (the minimal node roles);
- `modules/gcp-registry` (Artifact Registry with immutable tags, cleanup policies and the reader binding);
- `modules/gcp-github-wif` (the pool, the provider with the owner-ID and repository-ID condition, per-environment deployer service accounts with subject bindings, the registry writer role and the cluster viewer role).
- [x] **Tests:** the attribute condition includes both IDs; there's one service account per environment; no `roles/editor` or `roles/owner` is granted anywhere.

**Executed (2026-11-27). Three reviewed dispatches, each clean on the first review; the controller's `make check` exits 0:**

**L1.2a, `957860a`.** Each value matches the owner's live resources, and the optionals the owner never set stay unset:
- **`gcp-project`:** the nine APIs, `disable_on_destroy = false`.
- **`gcp-network`:**
  - `apps-vpc`;
  - `apps-subnet` with Private Google Access and `pods`/`services` in live order;
  - `apps-router`;
  - `apps-nat` (AUTO_ONLY, all subnets and ranges, logging `ERRORS_ONLY`);
  - an optional proxy-only subnet, off by default.
- **`gcp-node-sa`:** `gke-nodes` with `roles/container.defaultNodeServiceAccount`, or the four classic roles.
- **`gcp-registry`:** off by default, since the template uses GHCR.

**L1.2b, `b3fae3b` (`gcp-github-wif`):**
- the pool and the `github-oidc` provider;
- the exact stored condition (owner ID, repo ID, `deploy|deploy-ops` on `main` or `v*`, with doubled backslashes);
- `gh-deployer-<env>`, bound to `<sub_claim_prefix>:environment:<env>`, so it works with immutable subjects;
- `roles/container.clusterViewer`, or a custom connect-only role;
- no registry writer;
- optional previews and drift per guide §12.5 and §12.6.

**L1.2c, `0f4f633`:**
- **`gcp-secrets`:** five conditional secretAccessor bindings (`eso-<ns>`), plus the seven empty secrets with user-managed replication in the region. A Makefile grep fails the build if a `google_secret_manager_secret_version` ever appears.
- **`gcp-budget`:** optional; project filter, EUR amount, thresholds 0.5/0.9/1.0/1.5.

**Tests:** 3 + 6 + 4 + 3 + 12 + 6 + 4 runs.

**Deferred:** 10 minor findings, in the ledger for the phase review.

### Task L1.3: The GKE module
**Files:** `modules/gcp-gke`. It creates a Standard zonal cluster with:
- private nodes;
- the DNS-based endpoint, with the IP endpoint optionally disabled;
- Dataplane V2;
- the Workload Identity pool;
- Gateway API standard;
- Shielded nodes with Secure Boot;
- the release channel and a maintenance window;
- the node service account;
- a Binary Authorization evaluation mode (a variable, off until phase 11);
- managed Prometheus, and system plus workload logging;
- an autoscaled node pool, with an optional spot variant;
- labels.
- [x] **Tests:** every setting in the list above; the node service account isn't the default compute account.

**Executed (2026-11-27, commit 543e183):** `modules/gcp-gke`, import-shaped against the owner's live cluster. The values were written from the owner's private, read-only exports, and no identifying value is in Git.
- **Cluster:**
  - a zonal `apps`, built without an inline pool;
  - it ignores `node_pool`, `node_config`, `initial_node_count` and `remove_default_node_pool`;
  - STABLE channel, private nodes, the DNS endpoint with external traffic allowed, the IP endpoint kept (a variable can close it later);
  - Dataplane V2, Workload Identity, Gateway API standard;
  - system and workload logging, plus managed Prometheus;
  - the Sat/Sun 00:00 to 08:00 UTC window, the `cluster=apps` label, cost allocation, `deletion_protection`;
  - Binary Authorization is a variable, unset.
- **Separate `default-pool`:**
  - spot e2-standard-2, pd-balanced 50 GB, COS_CONTAINERD, autoscaling 1 to 3 with `ANY`;
  - the node SA (a validation refuses the default compute account);
  - exactly the two live OAuth scopes, legacy metadata endpoints disabled, shielded secure boot and integrity, GKE_METADATA;
  - auto repair and upgrade, SURGE 1;
  - it ignores `node_count` and `initial_node_count`.
- **Results:** 14 tests; `make check` green.
- **Review:** clean. Every value the module sets equals live, and the sections it leaves unset are Optional+Computed in provider 8.12.0.
- **Carried to L1.5:** an "expected or possible diff" checklist for the owner's first plan, and a hard stop on any replacement.
- **Carried to L1.4 (post-import hardening):** the insecure RBAC bindings, security posture, application-layer secrets encryption, and the node scopes.

**Order (ruling 2026-11-27):** L1.5, the import, runs before L1.4, because L1.4 changes live resources.

### Task L1.4: The GKE security baseline extras
**Files:** VPC flow logs on the subnet, Data Access audit logging for the container API, and the `gke-security-posture` settings where the provider supports them.
- [x] **Tests and checkov:** checkov is clean, with documented skips only.

**Executed (2026-11-27, commits 51a1450, 8850f53 and a42e52b; owner go on the proposed defaults):**
- **RBAC:** the insecure bindings to `system:authenticated` and `system:unauthenticated` are refused.
- **Secrets encryption:** application-layer encryption with a new `gcp-gke-secrets-key` module (ring `gke`, key `secrets` in the cluster's region, 90-day rotation, `prevent_destroy`). The GKE service agent gets EncrypterDecrypter, and the cluster only uses the key after that grant. `key_id` is built from the inputs, so the plan shows `ENCRYPTED`.
- **Flow logs:** on the subnet, 10-minute aggregation and 0.1 sampling.
- **Container API audit config:** `ADMIN_READ` and `DATA_WRITE`, with no `DATA_READ`.
- **Security posture:** `BASIC`. Vulnerability scanning stays off, because GKE retired both tiers.
- **Deferred:** node scopes and spot to on-demand, to one pool swap before go-live.
- **Runbook:** `docs/hardening-runbook.md`. The expected plan is 4 to add, 2 to change, 0 to destroy. It covers:
  - the control-plane restart of a zonal cluster;
  - the RBAC leftover check;
  - partial-failure and rollback paths.
- **Results:** `make check` green (checkov 71 passed, 0 failed).
- **Review:** the opus review found two Important runbook and plan-visibility issues, fixed in one round; the re-review is clean.
- **Owner apply (2026-11-27): done.**
  - The plan matched exactly: 4 to add, 2 to change, 0 to destroy, `DECRYPTED -> ENCRYPTED` with the literal key, and both RBAC switches `true -> false`.
  - After the apply, `tofu plan` reports **No changes**.

### Task L1.5: The `envs/apps` composition and the import (added 2026-11-27)
**Files:**
- `envs/apps/{versions.tf,main.tf,variables.tf,outputs.tf,backend.tf,imports.tf,terraform.tfvars.example}` and its `.terraform.lock.hcl`;
- `docs/import-runbook.md`.

This pulls the Google half of L3.1 forward, because the import needs a root. `envs/apps` is the one shared cluster that hosts the dev, qa and production namespaces; it is not "dev".

`imports.tf` holds one `import` block per hand-built resource. Each block's `id` is built from variables, so no project ID, number or account ID ever enters Git.

**The runbook:** the owner's exact commands, written for bash and zsh alike, with every variable before a `:` in braces:
- `tofu init` with the bucket backend and encryption;
- `tofu plan`;
- the expected summary line;
- `tofu apply`, which imports only;
- `tofu plan` again, expecting "No changes";
- then the guides' checks.
- [x] **Tests:** `tofu validate` on the root; a test that every import `id` uses variables, with no literal project ID; the outputs map onto the template's GitHub variables table.
- [x] **Owner acceptance** (reworded 2026-11-27 by the L1.2a ruling and the phase review):
  - The first plan shows "41 to import, 0 to add, 0 to destroy".
  - In-place updates are state-only, at most 10, and nothing else:
    - the 9 `google_project_service` (`disable_on_destroy`, `disable_dependent_services`);
    - the cluster's `resource_labels` and `terraform_labels` gaining `cluster = "apps"`.
  - After the import apply, `tofu plan` shows "No changes".
  - Any replacement or destroy is a hard stop.

**Owner-run acceptance (2026-11-27): PASSED.**
1. **Bootstrap.** The bucket, key ring, key and two APIs (5 added). The state moved into the bucket, proven encrypted (`encrypted_data` present, no plain resources). The final override is enforced, and the local state was removed.
2. **First import plan: failed.** The provider bills requests to the project, and the Service Usage API was off there, so the 9 API reads failed (403). The fix (commit 76ecf0c, reviewed) has the bootstrap enable `serviceusage.googleapis.com`: 1 added.
3. **Import plan: `41 to import, 0 to add, 1 to change, 0 to destroy`.** The only change was the cluster's state-only `cluster = "apps"` labels. The APIs showed no change.
4. **After the import apply,** `tofu plan` reports **No changes. Your infrastructure matches the configuration.**

**Executed (2026-11-27, commits 7dc7a6e and b3d996e, plus the phase-1 fix wave):**
- **Module fixes from the owner's live exports:** the NAT's `enable_endpoint_independent_mapping = false`; the budget's `calendar_period = "MONTH"` and `credit_types_treatment = "INCLUDE_ALL_CREDITS"`.
- **The `envs/apps` root:**
  - Pins: tofu 1.13.9 and google 8.12.0.
  - Backend: the `gcs` backend from variables.
  - Encryption: `gcp_kms` + `aes_gcm`, enforced for state and plans.
  - Provider: `user_project_override` and `billing_project`, for the budget.
  - Wiring: every module, with the registry, previews and drift off and the deployer role `clusterViewer`.
  - Outputs: mapped onto the template's GitHub variables, plus `dns_endpoint`.
  - Placeholders: in `terraform.tfvars.example` only.
- **`imports.tf`:** 41 instances in 18 blocks. Every id is built from variables or locals, and a bats test with a negative case guards that.
- **Tests:** a mock `tofu test` panics on import blocks, so the composition is tested on a copy of the root without `imports.tf` and `backend.tf`. `make check` is green.
- **`docs/import-runbook.md`:** the owner's zsh-safe steps, with a hard stop on replace or destroy.
- **Review:** clean.
- **The phase review** found four Important issues: a wrong expected cluster diff; a bootstrap migration that could silently do nothing and then lose the state; no attribute-level check of in-place updates; and this plan not being updated. One fix wave corrected the runbook and READMEs. The controller updated this plan.

### Task L1.6: Static CI and repository hygiene (added 2026-11-27, owner go; supersedes L3.2)
The repository is public and manages live infrastructure, so CI moves from the last phase to now. It uses no cloud credentials.
**Files:** `.github/workflows/ci.yml`, `.github/workflows/pr-title.yml`, `.github/workflows/scorecard.yml`, `.github/dependabot.yml`, `.github/zizmor.yml`, `.github/CODEOWNERS`, `.github/pull_request_template.md`, `scripts/github-settings.sh`, and README.
- [x] **`ci.yml`:** the same gates as `make check`, with the same pinned tools installed by `make tools` (local and CI parity). That is fmt-check, validate with `-backend=false`, tflint, checkov, `tofu test`, bats, shellcheck and gitleaks, plus actionlint and zizmor. One aggregated required check, `CI OK`. Every action is SHA-pinned; there are timeouts, `concurrency`, read-only `permissions`, and `persist-credentials: false`.
- [x] **PR title check** (Conventional Commits), **Dependabot** (GitHub Actions, plus the OpenTofu/Terraform providers for each root and module), and **OpenSSF Scorecard**. The template's patterns are reused, adapted to this repository.
- [x] **`scripts/github-settings.sh`:** dry-run by default, `--apply` explicit. It sets a `main` ruleset (PRs only, `CI OK` and the PR-title check required, squash only, no force-push or deletion), security settings, and Dependabot alerts. The owner runs it once with their own `gh` login.
- [x] **Tests:** bats for the settings script's dry run, and actionlint and zizmor clean. Before it is called green, CI parity is checked in a runner-like fresh clone with only CI's tools.

**Executed (2026-11-27, commits 3cf8bae, 0ca2c44, eb92707, a09cff2 and 42da6b4; built in an isolated worktree and rebased onto main):**
- **`ci.yml`:** runs the exact `make check` targets, with the tools from `make tools`. `make check` now includes `make actions` (actionlint plus a hash-locked zizmor).
  - The single required check is `CI OK`, with `if: always()`; any non-success fails it.
  - Top-level `permissions: {}`, `persist-credentials: false`, timeouts and concurrency.
- **PR title:** `PR title (Conventional Commits)`, with the title read from `env` and job `permissions: {}`.
- **Scorecard:** with SARIF upload.
- **Dependabot:** github-actions, plus the `opentofu` ecosystem (per dependabot-core; a manual-bump fallback is documented). The PR template and the zizmor config come from the template patterns. No CODEOWNERS (ruling).
- **`scripts/github-settings.sh`:**
  - Dry run by default. It does a read-only GET to say whether it would create or update.
  - The `main` ruleset: PRs required with 0 approvals; strict `CI OK` and PR-title checks (GitHub Actions app); squash only; no force-push or deletion; no bypass.
  - Squash commits take the PR title and body.
  - It also turns on secret scanning, push protection, Dependabot alerts and security fixes, and private vulnerability reporting.
- **Parity proof:** a fresh worktree with no tfvars gives `make check` rc 0.
- **Review:** one Important finding (the squash title) and four small items, fixed in one round; the re-review is clean. Action pins are reused from the template; `setup-uv` was verified against its tag.
- **Owner steps:** push; a green first run; then `bash scripts/github-settings.sh` (dry run) and `--apply`.

### Task L1.7: PR plans and weekly drift, with a read-only keyless identity (added 2026-11-27, owner go)
**Files:** `modules/gcp-ci-planner` (or an extension of `gcp-github-wif`), the `envs/apps` wiring, `.github/workflows/plan.yml`, `.github/workflows/drift.yml`, and docs.
- [x] **Identity:** a Workload Identity provider and a planner service account limited to this repository, using its immutable owner and repository IDs, `job_workflow_ref` pinned to `plan.yml` and `drift.yml`, and the PR and `main` refs. Read-only roles: viewer-level reads, the state bucket's object read, KMS decrypt on the state key, and nothing that writes. Plans run with `-lock=false`.
- [x] **`plan.yml`:** on PRs from this repository (never from forks), `tofu plan` for `envs/apps`. The summary goes into the job summary, never the full plan in a public log. The plan file is never uploaded.
- [x] **`drift.yml`:** weekly and on demand. `tofu plan -detailed-exitcode`; on drift it opens or updates one issue, with the summary only.
**Executed (2026-11-27, commits 397a759, 6743687, 8e8fde3, de446c0, 2f6ba97 and 292bdb9; built in an isolated worktree, opus security review plus one fix round, re-review clean):**
- **`modules/gcp-ci-planner`:**
  - a new pool `github-infra` and provider `lodestar-infra` (owner ID, repo ID, `job_workflow_ref` limited to plan.yml/drift.yml on `main` or `refs/pull/N/merge`, and an event allow-list);
  - SA `tofu-planner`, with exactly two WIU subjects (`<immutable prefix>:pull_request` and `:ref:refs/heads/main`);
  - roles: viewer, iam.securityReviewer and serviceUsageConsumer; objectViewer on the state bucket; EncrypterDecrypter on the state key (OpenTofu's gcp_kms calls Encrypt on every run, and nothing grants state writes); billing.viewer for the budget;
  - a forbidden-roles test.
- **`plan.yml` and `drift.yml`:**
  - same-repo PRs only (never forks, never Dependabot); a "not configured yet" skip;
  - identifying inputs are individual secrets (masked); region and zone are variables;
  - no plan text in logs: only an address/action summary; error lines are redacted literally and never truncated;
  - drift keeps one issue, filtered by the github-actions author, opened or closed by exit code.
- **`docs/ci-identity-runbook.md`:** the owner's steps.
- **Results:** `make check` green with no tfvars (bats 44).
- **Expected owner plan:** 11 to add.

- [x] **Owner acceptance:** the owner applies the identity from a reviewed plan ("N to add, 0 to change, 0 to destroy"). A PR shows its plan summary, and a drift run reports "No changes".

**Executed (2026-11-27):**
- Applied 2026-11-27: 12 added, including the Cloud Billing API (`google_project_service.cloudbilling`, added by a fix PR after the first plan failed with `SERVICE_DISABLED`; the earlier estimate was 11).
- 16 secrets and 2 variables set; the workflows no longer skip.
- The first drift run succeeded with no drift (`No changes`).
- The public log was scanned for every identifying value: 0 identifiers.
- Follow-up: the tfvars append in the runbook is now idempotent (the owner's second run hit "Attribute redefined"); the operations runbook has the sequence in 12.4.

**Phase 1 closed (2026-11-27).**
- **Live:** the state bucket and key (bootstrap); the imported project APIs, network, node service account, cluster and secrets (envs/apps, "No changes"); the GKE hardening of L1.4; the budget; the application deploy identity; the read-only CI identity with PR plan summaries and the weekly drift run. The registry stays off.
- **Deferred:**
  - `roles/viewer` for the planner, to a possible custom role;
  - an optional separate service account for PR plans (today one planner serves PRs and `main`);
  - the `startsWith` condition on the secrets bindings: changing it would replace the bindings;
  - the node scopes and spot to on-demand, at the one pool swap before go-live.

### Task L2.0: The tunnel token's secret container and access grant (added 2026-11-27)
**Files:** `modules/gcp-platform-secret`, the `envs/apps` wiring, tests, and `docs/operations/`.
- [x] **The module:** a map of secret IDs to namespaces. For each secret:
  - one Secret Manager container, with user-managed replication in the region;
  - one conditional `secretAccessor` member for the namespace's `external-secrets` principal, titled `eso-<namespace>`, with the expression `resource.name.startsWith("projects/<number>/secrets/<id>/")`;
  - no version resource: the token value never enters OpenTofu.
- [x] **`envs/apps`:** `cloudflared-tunnel-token` for namespace `cloudflared`. `modules/gcp-secrets` and `imports.tf` are untouched.
- [ ] **Owner acceptance:** at the tunnel step of the Cloudflare setup, the plan shows `2 to add, 0 to change, 0 to destroy`; then apply; then "No changes". The token version is added by hand, from stdin.

**Executed (2026-11-27, commits 04d3440 and ea1977d, PR #7):**
- Tests pin the principal, title, expression, role and region, and cover sibling-secret exclusion and the 63-character namespace cap.
- The `envs/apps` composition still has 7 app secrets and 5 bindings.
- `make check` is green with no tfvars. The review was approved; its 3 minor findings were fixed.

### Task L2.1: Cloudflare zone baseline
**Files:** `modules/cloudflare-zone`. It covers:
- the zone settings: Full (strict), Always Use HTTPS, TLS 1.2 minimum, TLS 1.3, Automatic HTTPS Rewrites, and HSTS staged through a variable;
- DNSSEC;
- the CAA, SPF and DMARC records;
- the WAF managed ruleset.

The registrar stays manual.
- [ ] **Tests:** each setting.

### Task L2.2: Tunnel and Access
**Files:** `modules/cloudflare-tunnel` (the tunnel, its routes as input data, and the proxied CNAMEs) and `modules/cloudflare-access` (Access applications per hostname, with policies and an optional service token for CI smoke tests).
- [ ] **Tests:** every route hostname gets a proxied record; every non-public hostname is covered by an Access application.

### Task L2.3: R2 (optional)
**Files:** `modules/cloudflare-r2` (a private bucket and lifecycle rules). No public domain is allowed: a variable validation refuses one.
- [ ] **Tests:** the validation refuses a public domain.

### Task L3.1: The `envs/dev` composition
**Files:** `envs/dev/{main.tf,variables.tf,outputs.tf,backend.tf,terraform.tfvars.example}`. The outputs map one-to-one onto the GitHub variables table in the template's `wiki/platform-setup.md`.
- [ ] **Also add a service-level module** for routes and Access applications per app, used by the template and Kynosura (`modules/app-edge`).

### Task L3.2: CI
**Superseded (2026-11-27) by L1.6 and L1.7.** What remains here: extend the CI to the Cloudflare roots once phase 2 exists.
**Files (original):** `.github/workflows/ci.yml`, with no credentials. It runs fmt-check, validate (with `-backend=false`), tflint, checkov, `tofu test`, gitleaks and actionlint, plus zizmor on itself. Every action is SHA-pinned; there are timeouts, `concurrency`, and read-only permissions.

### Task L3.3: Docs
**Files:** `docs/apply-runbook.md` and `docs/mapping.md`.
- **The apply runbook:** bootstrap; set `TF_VAR_*` or local tfvars; `tofu plan` reviewed; apply; then run the guides' checks.
- **The mapping:** each guide step mapped to its resource.

Also cover drift detection, which runs as `tofu plan` on a schedule once credentials exist; that's for later.

### Task L3.4: Split the operations runbook into `docs/operations/` (added 2026-11-27, owner "yes")
**Files:** `docs/operations/{README,workstation,gcp-foundation,gke,github-identity,secrets,github-settings,opentofu,troubleshooting,glossary}.md`, the `docs/operations-runbook.md` stub, inbound references, `tests/operations-docs.bats` and its fixture.
- [x] **The split preserves the content, proven by tests against a byte-identical copy of the original:**
  - every code block (116), Expect line (70), table row, heading and prose line survives;
  - the only exceptions are an explicit, documented list (the old contents list, intro, production pointer and two link rewrites).
- [x] **Six pre-existing zsh traps fixed:** 3 comments in code blocks moved to prose, and 3 `echo` lines became `printf`. A guard stops new ones.
- [x] **Section numbers and anchors are kept,** so references like "ops 5.3" stay valid.

**Executed (2026-11-27):**
- Built in an isolated worktree.
- The review approved it; the controller verified the fixture with `cmp` and ran the tests (21/21).
- Two fix rounds: the prose-preservation test, the zsh traps, the stub table, and two prose lines aligned with `printf`.
- `cloudflare.md` is written from the owner's real Cloudflare run.

## Phase 4: A separate production environment (added 2026-11-27, owner-approved design)

**Spec:** `docs/designs/2026-11-27-production-environment.md`, approved 2026-11-27. The owner answered:
- the production cluster hosts **all three projects**;
- the pool is capped at **4 nodes in total**;
- it uses the **same billing account** as `apps`, in EUR.

**Order:**
- The code can be built now.
- The owner applies after the Cloudflare by-hand setup, and before the first production deploy.
- Every task's PR shows the `apps` plan as **"No changes"**, except L4.6.

**Review focus (phase 4):**
1. **`apps` drift from a new module input.** Every new input's default must render `apps` byte-identically. The PR plan job and a drift run prove it.
2. **A fresh-project creation order.** Resources are created, not imported, so the APIs, the container service agent and the cluster's Workload Identity pool must exist before the grants that need them. Explicit `depends_on`, with a test that the graph has them.
3. **A production identity reachable from `apps`.** No `apps` principal may get a role on production resources, and the production provider must admit only `environment:production` subjects of the listed repositories.
4. **The state migration of the production bootstrap**, with the same proof as `bootstrap/` before any local state is deleted.
5. **A public control-plane IP on a newly created cluster.** Production must set `enable_public_endpoint = false`, with a test.

### Task L4.1: Module inputs with byte-identical defaults
**Files:** `modules/gcp-gke`, `modules/gcp-github-wif`, their tests, and the envs/apps composition test.
- [x] **`gcp-gke`:**
  - `node_locations` (default `null`);
  - `location_policy` (default `"ANY"`; validation `ANY` | `BALANCED`);
  - `oauth_scopes` (default: today's two scopes);
  - the maintenance window days and times (default: today's weekend window);
  - the pool's `initial_node_count = var.min_node_count` (already ignored in `lifecycle`);
  - the `location` description says "zone or region".
- [x] **`gcp-github-wif`:**
  - an optional `allowed_environment` term in the provider's attribute condition (default `null`: unchanged);
  - one pool serving **several repositories**, each with its owner and repository IDs, its immutable subject prefix and its own deployer;
  - deployer IDs as an input, validated at 30 characters or fewer (the service account limit).

  Choose between one provider per repository and one provider with a repository list, record the ruling, and keep `apps` byte-identical.
- [x] **Tests:** for each input, the default renders today's exact values, and the production values render as specified. For WIF: a two-repository case, a foreign repository refused, and a non-production environment refused when `allowed_environment` is set.

**Executed (2026-11-27, PR #10; review plus 1 fix round, re-review clean):** the `gcp-gke` inputs `node_locations`, `location_policy`, `oauth_scopes`, the maintenance window (with a 48h-per-32-days validation) and the per-zone, create-only `initial_node_count`; the `gcp-github-wif` inputs `allowed_environment` (CEL-safe, refusing previews and drift in a production call) and `deployer_account_ids` (6–30 characters), with the multi-call rules in its README. Ruling: per-zone limits 1–2 across 2 zones instead of a total cap, because only per-zone limits guarantee a node in each zone. All defaults keep `apps` byte-identical.

### Task L4.2: The state module and the production bootstrap
**Files:** `modules/gcp-state-backend` (new), `bootstrap/` (refactored), a production bootstrap root, the Makefile root discovery if needed, `dependabot.yml`, and tests.
- [x] **The module:** the bucket, the KMS ring and key, `state_admins` (objectAdmin) and `state_readers` (objectViewer plus EncrypterDecrypter), with the bootstrap's existing validations.
- [x] **`bootstrap/` calls the module, with `moved` blocks for every resource.** Its tests move with the resources they check. Owner acceptance is the owner's local plan: moves only, 0 to add, 0 to change, 0 to destroy. Hard stop otherwise.
- [x] **The production bootstrap root:** the same module for the production project, with a git-ignored `override.tf` backend and the same state-migration proof steps as `bootstrap/`. Its lock file carries the linux_amd64 and darwin_arm64 hashes, and the Makefile validates, lints, scans and tests it.

**Executed (2026-11-27, PR #10; review plus 1 fix round):** `modules/gcp-state-backend`. `bootstrap/` calls it with `moved` blocks, so the expected owner plan is exactly 3 moves (key ring, key, bucket) and 0 / 0 / 0; a bats test proves every live address is covered. `bootstrap/prod` (prefix `bootstrap-prod`) enables 4 APIs, including Cloud Resource Manager. Ruling: no `state_readers` input, because the CI planner grants itself read access. Owner step pending: init, the 3-move plan and apply (production runbook step 0).

### Task L4.3: The `envs/prod` composition
**Files:** `envs/prod/{versions,providers,backend,main,variables,outputs}.tf`, `terraform.tfvars.example`, and tests under `tests/envs-prod/`.
- [x] **Modules:**
  - `gcp-project` (no `artifactregistry`; no `cloudkms`, which the bootstrap owns);
  - `gcp-network`: `prod-vpc`, `prod-subnet` 10.40.0.0/20, pods 10.50.0.0/16, services 10.60.0.0/20, `prod-router`, `prod-nat`;
  - the node service account;
  - `gcp-gke`: cluster `prod`, regional `europe-west1`, nodes in `-b` and `-c`, `spot = false`, `location_policy = "BALANCED"`, `min_node_count = 1` and `max_node_count = 2` per zone (a cap of 4, with a node guaranteed in each zone), the Tuesday/Wednesday window, `enable_public_endpoint = false`, `deletion_protection`;
  - `gcp-gke-secrets-key`;
  - `gcp-github-wif`: the three repositories, production only;
  - `gcp-secrets`: one instance per service with `app_environments = ["production"]` and `db_environments = []`;
  - `gcp-platform-secret`: the production tunnel token;
  - `gcp-ci-planner`;
  - `gcp-budget`: €250, with alerts at 50/90/100/150 %.
- [x] **Explicit `depends_on`:** everything on `module.project`; the secrets key's agent grant on the container API; the External Secrets grants on `module.gke`.
- [x] **Tests:**
  - every setting above;
  - no `apps` identifier or principal anywhere in the root;
  - no forbidden role;
  - the `depends_on` edges;
  - `make check` green with no tfvars.

**Executed (2026-11-27, PR #10; review plus 1 fix round):** `envs/prod` for 3 services. One `gcp-github-wif` call per service (`for_each`), with the custom role created once in `modules/gcp-gke-connect-role`, so adding or renaming a service never recreates another pool. Exact-string tests cover each pool's condition and each deployer's subject. The `depends_on` chain is explicit (APIs, then the cluster, then the Workload Identity bindings). The audit config waits for the APIs. A first plan creates 36 + 6S + K resources (58 for 3 services and 4 keys).

### Task L4.4: CI for the production root
**Files:** `.github/workflows/plan.yml`, `.github/workflows/drift.yml`, `scripts/ci-plan.sh` (if needed), the bats tests, and `docs/ci-identity-runbook.md`.
- [x] **Separate explicit production jobs:**
  - each has its own "configured yet?" check and its own `TF_PROD_*` secrets, and authenticates through production's own planner;
  - drift has its own issue title per root;
  - no dynamic `secrets[...]` lookup, no `&&/||` fallback between roots, and no reusable workflow.
- [x] **The runbook:** the production planner's secrets (names only), and the first production drift run with the public-log identifier scan.
- [x] **Tests:** actionlint and zizmor clean; bats asserting that each job reads only its own root's secrets.

**Executed (2026-11-27, PR #10; review plus 1 fix round):** `plan-prod` and `drift-prod` with their own `TF_PROD_*` secrets (12 secrets, 2 variables) and production's own planner. A per-job path filter (`scripts/ci-changed.sh`). Every leaf of `TF_PROD_SERVICES` is masked before any tofu command and redacted longest first, including the regex-escaped forms. Summaries and drift issue bodies are redacted for both roots (also shipped to `main` as PR #9).

### Task L4.5: The owner's production runbook
**Files:** `docs/production-runbook.md`, and the operations-runbook index.
- [x] **Steps, in order:**
  1. create the project and link billing;
  2. the production bootstrap apply and state migration, with its proof;
  3. the `envs/prod` plan, apply and "No changes";
  4. the cluster add-ons: the namespaces bootstrap per service, External Secrets with a `secret-manager` SecretStore per namespace, and `cloudflared` with 2 or more replicas across zones and a PDB;
  5. verification, with the same checks as `apps`: private endpoint only, Secrets encryption, flow and audit logs, the Workload Identity probe per namespace;
  6. entering the production secret values;
  7. the template's environment-level variables.

  Expected output for every step, zsh-safe, no comments in code blocks, and no real values.

**Executed (2026-11-27, PR #10; review plus 2 fix rounds):** `docs/production-runbook.md`, steps 0 to 10 with Expect lines and a troubleshooting table. A bats test runs `zsh -n` and `bash -n` on every block and checks that nothing is echoed. It verifies the template's zone spread before applying `deploy/cloudflared/`. A final whole-phase review followed; its fix wave added `envs/prod` to Dependabot, plus a test that covers every root.

### Task L4.6: Remove production from `apps`
**Files:** `envs/apps/main.tf` (`local.environments`, the `app_environments` passed to `module.secrets`, `local.secret_keys`), its tests, and the runbook.
- [ ] **Code:** the plan destroys exactly the production-only `apps` resources: the production deployer and its IAM members, the production External Secrets grant, and the production secret containers. Tests list the exact remaining addresses.
- [ ] **Owner acceptance:**
  - the reviewed destroy list matches, resource by resource; anything else is a hard stop;
  - apply, then "No changes";
  - the `apps` production namespaces are deleted by hand, following the runbook.
  - **Precondition:** production is verified (L4.5) and its secret values are entered.

### Task L4.7: The `apps` budget
- [ ] Raise the `apps` budget from €20 to its real non-production cost, read from its first full months of bills. Owner acceptance: the plan shows only the budget amount changing.

### Task L4.8: Live-drift identities for the template's drift check (added 2026-11-27, owner "yes")
**Files:** `modules/gcp-github-wif` (`drift_environments`, `drift_account_ids`, the relaxed production guard, new outputs), `envs/apps`, `envs/prod`, tests, `docs/operations/github-identity.md` and `docs/production-runbook.md`.
- [x] **The module:** drift on a subset of environments, with drift account IDs as an input. Defaults keep both roots byte-identical. A production call may enable drift on exactly `[production]`; previews are still refused.
- [x] **`envs/apps`:** drift on dev and qa only. The expected owner plan is 8 to add (a provider, SA, WIU member and connect-role member per environment), 0 to change, 0 to destroy.
- [x] **`envs/prod`:** one `drift-production` reader per service (`gh-drift-<key>`). A deployer ID may not start with `gh-drift-`. A first plan creates 36 + 10S + K resources.
- [x] **Runbooks:**
  - a read-only pre-check for hand-made drift identities, with a `tofu import` path (never delete: a deleted provider ID stays reserved);
  - the `drift-<env>` environment variables;
  - production's in-cluster drift binding and its `can-i` check;
  - `DRIFT_ENABLED` only after the first deploy.
- [ ] **Owner acceptance (`apps`):** the pre-check finds nothing (or the imports are done); the plan shows the 8 adds; apply; then "No changes"; the `drift-dev` and `drift-qa` variables are set.

**Executed (2026-11-27):**
- Built in an isolated worktree.
- The opus review found 3 Important runbook gaps (the hand-made pre-check, production's RBAC name, the part-4 pointer); one fix round addressed all 9 items, and the re-review is clean.
- The docs-preservation test now checks old blocks are a subset of new.

**Executed (2026-11-28):**
- **PR #12:** squash-merged by the owner as 187f15a, after PR #13 and an update-branch. Its CI plan for `envs/apps`
  showed 8 to add, 0 to change, 0 to destroy, the expected 8 resources.
- **The owner's apply, following `docs/operations/github-identity.md` §6.8:**
  - the pre-check found nothing;
  - the local plan matched CI's;
  - the apply added 8, and the verify plan reported `No changes`.
- **Not done yet:** the `drift-dev` and `drift-qa` GitHub environments. That §6.8 block needs each environment's
  `EDGE_DOMAIN`, which the Cloudflare setup sets (template guide §9.3), so it runs after that. `DRIFT_ENABLED`
  stays off until the first deploy.
- **Docs gaps found in §6.8** while running it, to fix with the Phase 5 docs work:
  - why the plan file is deleted;
  - a read-only check of the environments' variable names afterwards;
  - how to undo;
  - a direct pointer to the env file's variables;
  - a note on the `remove_default_node_pool` deprecation warning that the verify plan prints.

### Task L4.9: A bare `make` lists the commands (added 2026-11-28, owner)
- [x] `.DEFAULT_GOAL := help`, plus a `help` target with one aligned row per target. `make check` stays the gate.
- [x] bats: the default goal is checked by a dry run (`make -n`), so a regression can't recurse into the gates. A
  drift guard ties every `.PHONY` target to a help row.

**Executed (2026-11-28):** PR #13, squash-merged by the owner as 484e47a. Review plus 1 fix round; bats 130 ok and a
full `make check` passed offline. CI: 5/5 green.

## Phase 5: CI applies (added 2026-11-28, owner-approved design)

> **For agentic workers:** use superpowers:subagent-driven-development (chosen by the owner) to implement this phase
> task by task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** a merge to `main` plans the changed env root in CI. The owner approves that exact encrypted plan in GitHub,
and CI applies it. A manual run can dry-run any root.

**Architecture:**
- **New workflow `apply.yml`:** plan jobs run as the read-only planner; apply jobs run as a new `tofu-applier` behind
  the GitHub environments `infra-apply-<root>`.
- **Every CI identity moves into the manual bootstrap roots:** the planner, from `envs/*`, and the new applier. The
  applier's IAM-admin grants carry a `modifiedGrantsByRole` condition.
- **Plans are already KMS-encrypted** by the enforced `plan` block. They travel as a 2-day artifact with a SHA-256
  check.

**Tech stack:** OpenTofu 1.13.9 (`tools/pins.tsv`), the google provider, GitHub Actions, bash, jq, bats, `tofu test`
with mock providers.

**Spec:** [`docs/designs/2026-11-28-ci-applies.md`](../designs/2026-11-28-ci-applies.md) (approved by the owner on
2026-11-28). Read it before any task. Its sections are cited as §5.x below.

**Global constraints (in addition to this plan's own):**
- **The agent never applies and uses no cloud credentials.** Every bootstrap and env apply in L5.9 is the owner's.
- **No OpenTofu output in a public log:** neither plan nor apply detail. Only redacted counts, addresses, actions and
  role names. The plan JSON and apply output live in runner files and are deleted.
- **No path from a PR, a fork, another workflow or another branch to the applier** (§2 anti-goals). Each WIF
  condition and subject is pinned in `tofu test`.
- **The applier never holds Owner or Editor,** and can grant only the roles on the allowed list.
- **Actions pinned by SHA; `permissions` minimal per job;** actionlint and zizmor clean.
- **Workflow and script names:** `.github/workflows/apply.yml`; environments `infra-apply-apps` and `infra-apply-prod`;
  the repository variable `APPLY_ENABLED`; the dispatch inputs `root`, `mode` (`plan`|`apply`), `allow_destroy`,
  `allow_privileged_iam` and `allow_identity_change`.

**Review focus** (the failure modes most likely to bite; each has its test in the owning task):
1. **A change touching both roots, where apps has no changes:** `apply-apps` is skipped, and `apply-prod` must still
   run. Test in L5.6.
2. **A policy or apply error must not print a value.** The error path redacts too, tested with a fixture holding a
   sentinel value. Tests in L5.4 and L5.5.
3. **Re-running an apply job after a successful apply** (the artifact deleted) must fail clearly with "no plan:
   re-run the workflow". Never a partial action. Test in L5.5.
4. **An `infra-apply-<root>` environment missing its secrets** fails before authentication, with a named message.
   Test in L5.6.
5. **A dispatch with `mode=plan`** never uploads and never requests approval, even with `APPLY_ENABLED=true`. Test in
   L5.6.

### Task L5.1: The applier module, and the planner admitting `apply.yml`
**Files:**
- `modules/gcp-ci-applier/` (new: `main.tf`, `variables.tf`, `outputs.tf`, `versions.tf`, a README, and
  `tests/gcp-ci-applier.tftest.hcl`);
- `modules/gcp-ci-planner/main.tf` and `variables.tf`, and its tests.

**Interfaces, produced:**
- **`gcp-ci-applier` inputs:**
  - `project_id`, `project_number`, `github_repository`, `github_owner_id`, `github_repo_id`, `sub_claim_prefix`;
  - `pool_id`: the applier's **own** pool, which the module creates, default `github-infra-apply`. It's never the
    planner's pool (design §5.7, amended after review).
  - `root` (`apps`|`prod`; the environment is `infra-apply-<root>`);
  - `project_roles` (list), `iam_admin_roles` (list: the roles that get the condition), `grantable_roles` (list:
    the condition's allowed list);
  - `state_bucket`, `state_kms_key_id`;
  - `billing_account` and `billing_roles` (list, may be empty);
  - `provider_id` (default `lodestar-infra-apply-<root>`).
- **`gcp-ci-applier` outputs:** `applier_workload_identity_provider`, `applier_service_account`,
  `applier_attribute_condition`.
- **`gcp-ci-planner`:** a new bool input `admits_apply` (default `false`). When true, the condition becomes
  `ids && sub in [<prefix>:pull_request, <prefix>:ref:refs/heads/main] && (<today's event and workflow clause> ||
  (event in ['push','workflow_dispatch'] && job_workflow_ref == …/apply.yml@refs/heads/main))`. When false, it's
  today's condition byte for byte. No new output.

- [x] **Tests first** (mock providers, `command = plan`), in `gcp-ci-applier.tftest.hcl`:
  - **The exact condition:** owner and repo id; `event_name in ['push', 'workflow_dispatch']`; `job_workflow_ref` exactly
    `^<repo-regex>/\.github/workflows/apply\.yml@refs/heads/main$`, with the repository name's dots escaped.
  - **The WIU member:** exactly one, `principal://…/subject/<sub_claim_prefix>:environment:infra-apply-<root>`.
  - **No forbidden role anywhere:** no `roles/owner` or `roles/editor` in any binding.
  - **Every `iam_admin_roles` binding** carries a condition whose expression contains
    `modifiedGrantsByRole` and `hasOnly(` with exactly `grantable_roles`. Every other binding has none.
  - **The state grants:** `roles/storage.objectAdmin` on the bucket and `roles/cloudkms.cryptoKeyEncrypterDecrypter`
    on the key.
  - **`root` validation:** anything other than `apps` or `prod` is rejected, and so is `sub_claim_prefix` with an
    environment suffix, as the planner's test does.
- [x] **Extend `gcp-ci-planner.tftest.hcl`:**
  - `admits_apply = false` gives exactly today's condition string;
  - `true` admits `push` and `apply.yml` on `refs/heads/main` only, never a PR ref.
- [x] **Implement both modules** to pass. `make test` is green, and `tofu fmt` / `tflint` / `checkov` are clean
  (`make check`).
- [x] **Commit:** `feat(ci-identity): an applier module, and the planner admitting apply.yml on main`.

**Executed (2026-11-28):** b659a8a..a33de0c. The applier module and the planner's `admits_apply`. The review found a pool-scoped principal issue (C1): the applier now has its own pool `github-infra-apply`. The planner pins its subjects and uses two exact clauses; role, prefix and grantable-role validations added. 3 fix rounds, all findings addressed; applier tests 26, planner 11, `make check` green.

### Task L5.2: The applier's roles, derived and kept in sync
**Files:**
- `docs/operations/ci-applier-roles.md` (new): one table per root, of resource type → narrowest predefined role →
  why. Plus the list of resource types whose IAM endpoints honour `modifiedGrantsByRole`, each with its Google source.
- `modules/gcp-ci-applier/roles/apps.json` and `prod.json` (new): the single source of each root's role lists. L5.3's
  bootstrap roots read them with `jsondecode(file(...))`, and this task's test reads them too.
- `tests/applier-roles.bats` (new).

**Interfaces:**
- **Produced:** `modules/gcp-ci-applier/roles/<root>.json`, holding `{"project_roles": [...], "iam_admin_roles":
  [...], "grantable_roles": [...], "billing_roles": [...], "resource_conditions": {"<role>": "<CEL>"}}`.
  - Values may hold the placeholders `${project_id}` and `${region}` (and any other bootstrap variable the doc
    names); the bootstrap roots substitute them with `replace()`. Nothing project-specific is committed.
- **Produced, in `gcp-ci-applier`:** a new input `resource_conditions` (map(string), default `{}`; every key must be
  in `project_roles` or `iam_admin_roles`, validated). A role's binding gets `(<resource CEL>)`, and for an
  `iam_admin_roles` binding it's ANDed with the `modifiedGrantsByRole` clause.

**Rulings (2026-11-28, from the builder's NEEDS_CONTEXT):**
- **The state backend is never reachable through a role.** The goal behind the old `roles/cloudkms.*` exclusion was
  that CI can't destroy, disable or re-permission the state key or bucket. A role-name ban doesn't achieve that.
  - Every applier role that can act on Cloud KMS or Cloud Storage at project level carries a resource-name
    condition that admits only the root's own resources. For KMS: the location (for `keyRings.create`) and the GKE
    secrets key ring, never the state key ring.
  - Its only state access is the module's two state grants.
  - With that in place, `roles/cloudkms.cryptoKeyEncrypterDecrypter` is allowed in `grantable_roles`. The root
    grants it to the GKE service agent on the GKE secrets key.
- **Check each admin role for the same reach.** For every admin role, record in the doc whether it can reach the
  CI identities, the state backend or audit settings. Where Google supports a resource-name condition for that
  service, add one. Where it doesn't, list the role in the doc's "not enforced by IAM" section and in L5.4's
  privileged guard.
  - Cite Google's "Resource attributes for IAM Conditions" page per service, and the `modifiedGrantsByRole` support
    per resource type.
- **The custom role** in prod goes in as `projects/${project_id}/roles/gkeDnsConnect`.
- **Role extraction** reads variable defaults too (`roles/container.clusterViewer` is granted only through one).
- **`google_project_iam_audit_config` and custom-role changes** aren't limited by `modifiedGrantsByRole`. They go in
  the doc's "not enforced by IAM" section and L5.4's guard.

**Rulings, round 2 (2026-11-28, from the builder's concerns on effc712):**
- **One allowed list per IAM-admin binding, not one shared list.** `grantable_roles` becomes
  `map(list(string))`, keyed by the `iam_admin_roles` entry. Each binding's `hasOnly` names only the roles the
  roots grant through the resource types that role administers, so:
  - the project-level IAM admin can never grant `roles/iam.workloadIdentityUser` or
    `roles/cloudkms.cryptoKeyEncrypterDecrypter` project-wide (that would reach every service account, and the
    state key);
  - **its list excludes** `roles/iam.workloadIdentityUser`, `roles/iam.serviceAccountUser`,
    `roles/iam.serviceAccountTokenCreator`, `roles/iam.serviceAccountKeyAdmin`, `roles/cloudkms.*`,
    `roles/storage.*`, and every `roles/secretmanager.*` role except `roles/secretmanager.secretAccessor` (a
    module validation). If a root grants one of these at project level, stop with NEEDS_CONTEXT;
  - **`roles/secretmanager.secretAccessor` is allowed** (round-3 ruling). The roots grant it at project level with
    a secret-name `startsWith` condition, the workload-identity pattern for the app's secrets. Secret Manager
    isn't the state backend or a CI identity.
    - The applier can already reach the roots' secrets through its Secret Manager and GKE admin roles, so the grant
      adds no reach there.
    - The residual risk is a compromised applier granting it unconditioned, project-wide, to reach secrets the
      roots don't manage. L5.4's privileged guard fires on any project-level `secretAccessor` grant without a
      condition, and the doc lists the risk.
    - Per-secret grants are recorded as an owner follow-up;
  - each list has at most 10 roles, Google's `hasOnly` limit (a module validation).
- **The sync test** checks each list against the roles granted through that admin role's resource types (a
  commented map from resource type to admin role in the test), and still fails on any unmapped type.
- **The prod custom role's definition moves to `bootstrap/prod`** (L5.3), so prod's applier holds no
  `roles/iam.roleAdmin`. Being able to both edit a role and grant it is a full escalation. `gkeDnsConnect` stays in
  the project-level list.
- **Accepted, documented risks** in the doc's "not enforced by IAM" section, each with what still controls it (the
  approval, the L5.4 guards, the audit logs):
  - service-account-level IAM can't be resource-scoped;
  - neither can Service Usage or Billing;
  - `cloudkms.keyHandles.*` in two admin roles (Autokey, which can't reach the state ring);
  - the KMS location-name format (it fails closed).
- **Open issue for the owner:** a detection control for the CI identities' IAM, e.g. a scheduled read-only check of
  `bootstrap/`'s state.

- [x] **Derive** each root's resource types from its module tree (`envs/<root>/*.tf` and every module it calls,
  excluding `modules/gcp-ci-planner`), and map each to the narrowest predefined role.
  - `grantable_roles` is exactly the set of roles granted under that tree.
  - Record every role's reason in the doc. No `roles/owner`, `roles/editor` or `*Admin` role outside
    `iam_admin_roles` without a reason.
- [x] **Extend `gcp-ci-applier`** with `resource_conditions`, tests first:
  - an exact expression for a project role;
  - an exact expression for an IAM-admin role (both clauses);
  - an unknown key rejected.
- [x] **`tests/applier-roles.bats`** (tests first):
  - each JSON parses and has the five keys;
  - `grantable_roles` equals the roles found under that root's module tree: `roles/…` literals in `role =` lines,
    role lists and variable defaults, plus an explicit, commented map from each non-literal role reference (e.g.
    `module.connect_role.role_name`) to its JSON form. An unmapped non-literal reference fails the test. The test
    names the missing or extra role;
  - none of the lists contains `roles/owner` or `roles/editor`;
  - `grantable_roles` excludes `roles/storage.admin`, `roles/storage.objectAdmin`, `roles/cloudkms.admin` and
    `roles/iam.*Admin`;
  - if any `roles/cloudkms.*` or `roles/storage.*` admin role is in `project_roles` or `iam_admin_roles`, it has a
    `resource_conditions` entry, and that entry never names the state key ring or bucket variables;
  - with the test fixtures, no placeholder is left unsubstituted after the bootstrap's `replace()` chain. That
    check lives in L5.3's bootstrap test; here, assert that only known placeholders appear.
- [x] **Commit:** `feat(ci-identity): the applier's roles per root, resource-scoped, derived and tested`.

**Executed (2026-11-28):** af728ad..b0fda07. Three builder stops, each ruled (above): KMS reached by resource, not role name; one allowed list per IAM-admin binding; the conditioned project-level `secretAccessor` allowed. The review verified every Google-doc claim. 2 fix rounds: the sync test keys on resource type (9 mutations caught), and resource conditions pass an allowlist (a CEL `//` comment breakout closed). Module tests 49, bats 10, `make check` green. Open for the owner: a detection control for the CI identities' IAM; per-secret grants.

### Task L5.3: The bootstrap roots hold every CI identity
**Files:**
- `bootstrap/ci.tf` and `bootstrap/prod/ci.tf` (new): the planner module call with `import` blocks, and the applier
  call;
- `bootstrap/variables.tf` and `bootstrap/prod/variables.tf`: the planner's inputs, plus two flags;
- the outputs and `terraform.tfvars.example` files;
- the bootstrap tests;
- `envs/apps/main.tf` and `envs/prod/main.tf` (the planner call removed), their outputs, and their tests;
- `tests/state-moves.bats`.

**Interfaces:**
- **Consumes:** L5.1's modules, and L5.2's `roles/<root>.json` via `jsondecode(file(...))`.
- **Produced:** bootstrap variables `enable_applier` (bool, default `false`) and `planner_admits_apply` (bool, default
  `false`), so the owner applies L5.9's steps one change at a time. New bootstrap outputs `ci_*` (the planner's,
  moved) and `applier_*`.

- [x] **The planner, moved, without destroying it.**
  - Bootstrap calls `modules/gcp-ci-planner` with the same inputs as today. The state bucket and key come from
    `module.state`'s outputs; the rest become bootstrap variables, with placeholders in `terraform.tfvars.example`.
  - It has one `import` block per resource **instance**, so each per-role binding gets its own. Their ids are built
    from variables, never literals.
  - The env roots drop the call and the planner's outputs.
  - **Verify on OpenTofu 1.13.9** that a `removed` block forgets without destroying. If it can't, use no `removed`
    block, and L5.8's runbook gives `tofu state rm` instead. Record which in the commit body.
- [x] **The applier:** `module "applier"` with `count = var.enable_applier ? 1 : 0`, its roles from
  `roles/<root>.json`, and its own pool (the module's default `github-infra-apply`).
- [x] **The prod custom role moves to `bootstrap/prod`** (the L5.2 round-2 ruling).
  - The `modules/gcp-gke-connect-role` call leaves `envs/prod`.
  - `envs/prod` builds the role's full name from `var.project_id` and the role id.
  - If production state already exists, the move uses the same import-and-release path as the planner. Otherwise
    it's a plain create in `bootstrap/prod`. The builder checks the plan's L4 Executed notes to tell which, and
    the runbook covers both.
- [x] **Tests** (tests first, mock providers):
  - With both flags `false`, the bootstrap plan has the planner's resource instances, no applier and today's planner
    condition.
  - With `planner_admits_apply = true`, the condition admits `apply.yml`.
  - With `enable_applier = true`, the applier exists.
  - The env roots' tests assert no `ci_planner` module and no planner outputs.
  - `state-moves.bats` asserts the import block addresses match the module's resource addresses one to one.
- [x] **Commit:** `feat(bootstrap): every CI identity in the bootstrap roots; the applier behind a flag`.

**Executed (2026-11-28):** 3b91c19..ea51af4. `bootstrap/` imports the apps planner (12 import blocks, ids from variables; `import_ci_planner`, default true, gates them because mock-provider tests panic on imports). `envs/apps` forgets it with `removed { destroy = false }`, proven a forget on OpenTofu 1.13.9 offline. `bootstrap/prod` creates the prod planner and the custom role (prod isn't built). The applier sits behind `enable_applier`. Review: no destroy path, and the 9 import-id formats were verified. 1 fix round: quota project in the bootstrap providers, the prod token-exchange APIs, the 2a count corrected to 1 state-only change. 16 `tofu test` roots and 145 bats green. One read-only API call slipped through in an experiment (owner told; credentials now blocked in every brief).

### Task L5.4: Plan-side scripts: keep the encrypted plan, check it, and the policy guards
**Files:**
- `scripts/ci-plan.sh`: when the optional env `CI_PLAN_OUT` is set, the encrypted plan file is kept there and
  `tofu show -json` goes to `CI_PLAN_JSON`. Its default behaviour is unchanged.
- `scripts/ci-plan-encrypted.sh` (new; usage `<plan-file>`): exits 0 only for an OpenTofu encrypted plan, and 1 for
  a plain plan zip or anything else.
- `scripts/ci-plan-policy.sh` (new; usage `<plan-json> <summary-file>`):
  - env inputs: `ALLOW_DESTROY`, `ALLOW_PRIVILEGED_IAM`, `ALLOW_IDENTITY_CHANGE` (`true`|`false`);
  - exits 0 to pass and 3 for a guard hit;
  - appends one line per hit to the summary.
- `scripts/ci-privileged-roles.txt` (new): the privileged roles from §5.4, one per line, plus each role L5.2's doc
  lists as "not enforced by IAM".
- The privileged guard also fires on any change to `google_project_iam_audit_config`, to
  `google_project_iam_custom_role`, or to the resource types in L5.2's "not enforced by IAM" list.
- bats: `tests/ci-plan-policy.bats` and `tests/ci-plan-encrypted.bats` (new), plus `tests/ci-plan.bats` (extended),
  with fixtures under `tests/fixtures/plans/`.

- [x] **Tests first.**
  - **Each guard firing:** a `delete`; a replace; a privileged role granted; a `modules/gcp-github-wif` resource
    changed; `deletion_protection` going from true to false; an audit-config change; a custom-role change.
  - Each passes with its own `allow_*` and still fails without it, and a clean plan passes.
  - **Output contains only addresses, actions and role names:** a fixture with a sentinel value in an attribute must
    never echo it, even when jq errors (Review focus 2).
  - The encrypted check refuses a plain zip and an empty file.
  - `ci-plan.sh` with `CI_PLAN_OUT` keeps the file. Without it, its behaviour is unchanged (the existing tests stay
    green).
- [x] **Implement,** then shellcheck. Detect "encrypted plan" by the OpenTofu 1.13.9 file shape. Record the detected
  marker and a fixture made by that version.
- [x] **Commit:** `feat(ci): keep the encrypted plan, check it, and guard the plan before approval`.

**Executed (2026-11-28):** 3c4464d..e939c06. `ci-plan.sh` keeps the encrypted plan (absolute paths) and writes its JSON. `ci-plan-encrypted.sh` accepts only the OpenTofu 1.13.9 encrypted shape (one JSON object with `encrypted_data`, `encryption_version` and `meta`), and its test plans are generated at test time, so plan files never enter Git. `ci-plan-policy.sh` runs four guards (destroy, privileged IAM narrowed to the grants IAM can't limit, identity, `deletion_protection`). One shared address sanitiser keeps `for_each` keys from injecting workflow commands or markdown: addresses go only to the summary in a fenced block, and the log gets counts. 1 ruling round and 1 fix round; 60 bats, and 186/186 in a fresh clone.

### Task L5.5: Apply-side script: apply the exact plan, verify, and keep logs clean
**Files:** `scripts/ci-apply.sh` (new; usage `<plan-file> <expected-sha256> <summary-file>`; env `CI_PLAN_DIR`),
`tests/ci-apply.bats` (new), and fixtures.

**Interfaces, produced:** exit codes:

| Code | Meaning |
|---|---|
| 0 | applied, and the verify plan reported "No changes" |
| 4 | missing or wrong digest, nothing done |
| 5 | apply failed |
| 6 | the apply left changes |

- [x] **Tests first** (a stub `tofu` on PATH):
  - a digest mismatch exits 4 and never calls `tofu apply`;
  - a missing plan file exits 4 with "no plan: re-run the workflow" (Review focus 3);
  - a successful apply plus verify exit code 0 gives exit 0 and a summary of counts and addresses;
  - a verify exit code 2 gives exit 6;
  - an apply failure gives exit 5, and only a redacted `Error:` line is printed;
  - a sentinel value in the stub's output never reaches stdout, stderr or the summary;
  - the output file is deleted on every path.
- [x] **Implement,** reusing `ci-plan.sh`'s `redact()` (move it to `scripts/lib-redact.sh` if both need it), then
  shellcheck.
- [x] **Commit:** `feat(ci): apply the approved plan, verify it, and keep the log value-free`.

**Executed (2026-11-28):** e798672..8923c86. `ci-apply.sh` refuses a missing plan, a symlink, a bad digest or an unencrypted plan before tofu runs. It applies a private copy (the TOCTOU gap closed), runs the verify plan, and deletes every file on every path. Service leaves are masked inside the job (`mask_json` shared, and also called by the policy step). Only the clause before the first `": "` of an error line is printed, through a shared helper that `ci-plan.sh` uses too. 1 fix round; 15 bats, and 203/203 in a fresh clone. Parked for the final review: an error headline with no `": "` is printed whole, through `redact()`.

### Task L5.6: The `apply.yml` workflow
**Files:**
- `.github/workflows/apply.yml` (new);
- `tests/workflows.bats` (extended; the "no environment" and "no reusable workflow" assertions are scoped to
  `plan.yml` and `drift.yml`);
- `.github/zizmor.yml` if needed.

**Ruling:** the `TF_VAR_*` mapping stays inline in each workflow, so it isn't shared through an action.
- A composite action can't read `secrets`, and the repo deliberately keeps `plan.yml` and `drift.yml` free of reusable
  workflows.
- A test keeps the three copies identical instead.

**Interfaces:**
- **Consumes:** L5.4 and L5.5's scripts and exit codes; the bootstrap outputs, as secrets:
  - repository secrets `GCP_CI_WIF_PROVIDER` / `GCP_CI_SA`, and `TF_PROD_CI_*` (unchanged);
  - environment secrets `APPLY_WIF_PROVIDER` and `APPLY_SA` on each `infra-apply-<root>`.

- [x] **Tests first** (`tests/workflows.bats`), asserting:
  - **Triggers:** `push` to `main` with root paths, and `workflow_dispatch` with the 5 inputs (defaults `mode: plan`,
    the `allow_*` false). No `pull_request`.
  - **Gates:** every apply job has `environment: infra-apply-<root>`, and the `allow_*` inputs are read only on
    dispatch.
  - **Concurrency:** group `apply-<root>` with `cancel-in-progress: false` on the apply jobs.
  - **Order:** `apply-prod` needs `apply-apps`, with an `if:` that runs it when apps succeeded or was skipped (Review
    focus 1).
  - **`APPLY_ENABLED` is three-state:**
    - unset: every job skips, with a notice;
    - `plan`: merges and dispatches plan and summarise only;
    - `true`: the full flow.
  - **No upload when:** `mode=plan`, `APPLY_ENABLED` isn't `true`, or the plan has no changes (Review focus 5).
  - **The `TF_VAR_*` env keys** for each root are identical in `plan.yml`, `drift.yml` and `apply.yml`.
  - **The configured gate** checks `APPLY_WIF_PROVIDER` and `APPLY_SA` before auth, naming the missing one (Review
    focus 4).
  - **Permissions:** `actions: write` only on the apply jobs; `pull-requests: write` and `issues: write` only on the
    jobs that comment and open issues.
  - **Timeouts:** plan 15, apply 90.
  - **The bootstrap reminder job,** for `bootstrap/**` changes.
- [x] **Implement.** Artifact `tfplan-<root>-<run_id>`, `retention-days: 2`; digest as a job output; artifact deleted
  after a successful apply.
  - On a push, the merged PR (the commit's associated PR) gets the comment.
  - The issue "Apply failed in envs/<root>" opens on failure and closes on the next green apply, in `drift.yml`'s
    style.
  - "Newest wins" uses concurrency groups; record the behaviour in the workflow's header comment.
- [x] **actionlint and zizmor clean;** `make check` green.
- [x] **Commit:** `feat(ci): apply.yml, plan then the owner's approval then apply`.

**Executed (2026-11-28):** faa24c4..1861208. `apply.yml`: push to main and dispatch only; a three-state `APPLY_ENABLED`; the planner plans, then the encrypted check, the guards, the digest and a 2-day artifact; the owner approves `infra-apply-<root>`; the applier applies the exact plan and verifies; prod runs after apps, or after apps was skipped or superseded. Comments and issues come from jobs with no cloud token (tested). There are no concurrency groups: an apply is superseded only by a later commit to its root (design §5.8 amended), and the state lock plus stale-plan refusal keep applies safe. 1 ruling round and 2 fix rounds. The review caught that `actions/checkout` re-points `origin/main` (the superseded check now reads the real main tip). 234 bats; fresh clone, actionlint and zizmor clean.

### Task L5.7: GitHub environments as code
**Files:** `scripts/github-settings.sh`, `tests/github-settings.bats`.

- [x] **Tests first:**
  - The dry run prints the `PUT /repos/<repo>/environments/infra-apply-apps` and `…/infra-apply-prod` bodies.
  - Each environment has: reviewers (the repository owner, whose user id is read from the API at run time; nothing
    hard-coded), `prevent_self_review: false`, custom branch policies with `main` only; `wait_timer: 5` on prod only.
  - `--apply` is idempotent.
  - An owner that's an organization, not a user, stops `--apply` with a named message (the team reviewer would be a
    choice to make).
  - The script never sets secrets. It prints which environment secrets to set, by name.
- [x] **Implement** with the existing `call()` helper.
- [x] **Commit:** `feat(settings): the infra-apply environments, with the owner as reviewer`.

**Executed (2026-11-28):** c4f05fe..9def624. `github-settings.sh` creates `infra-apply-apps` and `infra-apply-prod`: the repository owner (read from the API) as reviewer, self-review allowed, a `main`-only branch policy, and a 5-minute wait on prod. An Organization owner stops `--apply`. Secrets are printed by name, never set. The review approved it; 1 follow-up commit (fail closed on an unreadable policy list, and match the policy type). 25 bats; fresh clone clean.

### Task L5.8: Docs: the CI flow, break-glass, and the rollout runbook
**Files:**
- `README.md`: "Applying" becomes the CI flow, plus "Break-glass"; line 7 is rewritten.
- `docs/operations/ci-applies.md` (new):
  - how to approve and read the summary;
  - dry runs and the `allow_*` inputs;
  - a stale plan, a missing artifact, a failed apply or verify;
  - `force-unlock`;
  - the bootstrap reminder;
  - the apply-failure issue;
  - the rollout steps, with each plan's exact expected counts (§5.12).
- `docs/ci-identity-runbook.md`: the planner now lives in bootstrap.
- `docs/production-runbook.md` and every `docs/operations/*` step that applies an env root: it becomes "merge, then
  approve the run". The bootstrap and import steps stay by hand.
- `docs/operations/github-identity.md` §6.8: the five gaps from L4.8's Executed note.
- The design file, committed. This plan's Global constraints gain one line: CI applies non-bootstrap roots after the
  owner's approval; the agent rule is unchanged.
- `tests/operations-docs.bats`.

- [x] **Tests first:**
  - `operations-docs.bats`: the new page's anchors and links resolve, and every rollout step names its expected
    `Plan:` line;
  - the README no longer says "never from CI".
- [x] **Write the docs.** zsh-safe commands (braced variables, `printf`, no comments in code blocks); no values.
- [x] **Commit:** `docs: CI applies, break-glass, and the rollout runbook`.

**Executed (2026-11-28):** a3faf30..cb4ffdf. `docs/operations/ci-applies.md` is the single runbook: approving and reading a run, dry runs and `allow_*`, the three `APPLY_ENABLED` states, superseded and stale runs, failures and exit codes, force-unlock, the bootstrap reminder, the rollout with counts derived from the code (12 / 12 forget / 16; prod 39 and 23, computed), and the risks IAM can't enforce, each mapped to its control. The README covers the CI flow and break-glass (`APPLY_ENABLED=plan` dry run). The runbooks and bootstrap READMEs are updated, and the §6.8 gaps are fixed. `TF_VAR_ci_*` and 7 unused secret gates are removed; the subject prefix stays masked (masking-only `REDACT_CI_*`) until step 2b. 1 ruling round and 1 fix round; 257 bats, and a fresh clone clean.

### Task L5.9: The owner's rollout (owner-run; ticked as each step is done)
Per §5.12, from `docs/operations/ci-applies.md`:
- [x] **1. Phase 5 merged,** with `APPLY_ENABLED` unset. *Executed (2026-11-28): squash-merged as 44abc02; the
  post-merge Apply run skipped every job.*
- [x] **2a. `bootstrap/`, flags false:** 12 to import, 0 to add, 1 to change (`google_project_service.cloudbilling`:
  `disable_on_destroy` and `disable_dependent_services`, state only), 0 to destroy. Any create is a stop.
  *Executed (2026-12-05, by the owner):* `Plan: 12 to import, 0 to add, 0 to change, 0 to destroy.`, then
  `Resources: 12 imported, 0 added, 0 changed, 0 destroyed.` and `No changes.` The pinned google provider (8.12.0)
  already reads both cloudbilling fields on import, so the one predicted in-place change did not appear; the runbook
  now accepts either count.
  Phase 6 (PR #19) had been merged first, so 2a to 2c ran from 535a3f9, the last commit before it (from 44abc02 to
  535a3f9 there are no `.tf` changes, so every count above held).
- [x] **2b. `envs/apps`:** the planner leaves the state, 0 to destroy, then `No changes`. *Executed (2026-12-05, by
  the owner, at 535a3f9):* 12 to forget, 0 to destroy, then `No changes.`
- [x] **2c. `bootstrap/`, `planner_admits_apply = true`, `enable_applier = true`:** adds for the applier, 1 in-place
  update, 0 to destroy. *Executed (2026-12-05, by the owner, at 535a3f9):* 16 added, 1 changed, 0 destroyed; the lint
  step printed `0` for every allowed list.
- [x] **2d. Environments and secrets:** `github-settings.sh --apply`, then the `infra-apply-apps` secrets set.
  *Executed (2026-12-05, by the owner, from main):* the settings apply (which now also turns on auto-merge, PR #21)
  and the two `infra-apply-apps` secrets, piped from the bootstrap outputs.
- [x] **3.** `APPLY_ENABLED=plan`, then a dispatch with `mode=plan`, `root=apps`: `No changes`. *Executed
  (2026-12-05), after Phase 6's applies:* run 47530084998 planned `envs/apps` only, with 0 guard hits and no approval
  asked. The log scan found none of the tfvars values in the run's log. The step summary can't be read through the
  API, so a drift run right after it (47530285422) confirmed `envs/apps` had no changes.
- [x] **4.** `APPLY_ENABLED=true`; a first harmless change, through merge, approve and apply. Verify reports
  `No changes`. *Executed (2026-12-05):* PR #24 (a description on the GKE node service account). The owner approved
  Apply run 47540146413: `Apply: 0 added, 1 changed, 0 destroyed.`, `Verify: No changes.` The log scan found none of
  the tfvars values or bootstrap outputs. `APPLY_ENABLED` stays `true`.
- [ ] **5. Prod:** the same steps, when production is built (`bootstrap/prod`, `infra-apply-prod`).

### Phase 5 close
A whole-branch review on the most capable model and its single fix wave, a CI-parity replay (`make check`, plus
actionlint and zizmor), the plan ticked, then the push and PR on the owner's approval.

**Executed (2026-11-28):** the whole-branch review of 187f15a..ff01495 on the most capable model found no Critical, 1 Important (the bootstrap reminder missed bootstrap-only modules) and 6 Minor. One fix wave, bed43e4, fixed them all; it also reorders the apply job so every script runs from the approved commit, and turns an empty allowed list into `hasOnly(['none'])` with a lint step in 2c. Its scoped re-review: all addressed. The controller's CI-parity replay in a fresh clone (credentials blocked): fmt, validate, tflint, checkov (115/0), test (261/261), shellcheck, secrets and actions all green. gitleaks is clean on 41 commits, the authorship is noreply only, and no owner value appears in added lines. Waiting for the owner's approval to push and open the PR.

## Phase 6: CI logins that survive a rename or a transfer (added 2026-12-04)

The repositories move into the GitHub organization `lodestar-platform`, and their names lose the `lodestar` prefix. Today
every CI login breaks when that happens. A rename on 2026-12-04 was rejected by the attribute condition, and the owner
renamed the repository back.

**Why logins break.** Each provider's condition checks the numeric owner and repository IDs, which is right. Two other
parts carry names or the owner ID:
- **The workflow pin** matches `job_workflow_ref` against `<owner>/<repo>/.github/workflows/…`, so the names are in it.
- **The IAM members** are subjects. Both repositories use GitHub's immutable subject,
  `repo:<owner>@<owner id>/<repo>@<repo id>:<context>`. It carries both names and the owner ID, so a rename or a transfer
  changes every subject.

The repository ID survives both a rename and a transfer; the owner ID changes on a transfer.

**Decisions:**
- **Members are keyed on the repository ID only**, as `principalSet://…/attribute.<name>/<value>` members on mapped
  attributes:
  - Providers whose jobs always run in a GitHub environment (deploy, preview, drift and the applier) map
    `attribute.repo_env = assertion.repository_id + '/' + assertion.environment`. Their members are
    `attribute.repo_env/<repo id>/<environment>`.
  - The planner's jobs run without an environment, so the planner maps `attribute.planner_repo =
    assertion.repository_id` and binds `attribute.planner_repo/<repo id>`. (The applier has a pool of its own,
    `github-infra-apply`.)
  - The mappings use only documented CEL: field selection and `+` concatenation, as in Google's AWS mapping example. A
    token without an environment maps no `repo_env`, matches no member, and is refused.
- **The conditions:**
  - **Owner:** the owner term accepts an optional second owner ID, for the transfer. With it set, the term is
    `assertion.repository_owner_id in ['<id>', '<transfer id>']`; unset, the term stays as it is.
  - **Repository ID:** unchanged.
  - **The workflow pin** has two parts:
    - `assertion.job_workflow_ref.startsWith(assertion.repository + '/.github/workflows/')`: the workflow file is this
      repository's own. The repository ID belongs to the calling repository, while `job_workflow_ref` names a called
      reusable workflow, which could live anywhere. Without this term, a branch could call another repository's
      `deploy.yml@main` and receive the deploy account; the old name pin refused that. Both claims carry the current
      name, so the term survives a rename and a transfer.
    - `job_workflow_ref.matches('^[^/]+/[^/]+/\.github/workflows/<file>@<ref>$')`, with the same files and refs as
      today.

    Google documents `+` in mappings. If its API refuses `+` in a condition, the in-place update fails, the old
    condition stays, and the fallback is to map `attribute.workflow_home` (`'self'` or `'other'`, computed with the same
    `startsWith`) and check `attribute.workflow_home == 'self'` in the condition.
  - **The planner's subject term**
    (`assertion.sub in ['<prefix>:pull_request', '<prefix>:ref:refs/heads/main']`) becomes
    `assertion.sub.matches('^repo:[^:]+:(pull_request|ref:refs/heads/main)$')`. It has the same meaning: a job with no
    environment, on a pull request or on main. Its owner and repository part is already checked by the ID terms. It is
    in the planner's condition in both modes (with and without `admits_apply`): the old subject members refused an
    environment-bound job in `plan.yml` or `drift.yml`, and the single `planner_repo` member would not.
- **Additive first.** The new members are added beside the subject members; nothing is destroyed in this phase. The
  subject members, the `sub_claim_prefix` inputs and the old owner ID go in L6.3, after the transfer.
- **Sequencing:** L5.9 2a to 2c and L4.8's owner acceptance are applied before this phase merges. Merge gate: L5.9 2a-2c ticked. Their expected counts
  assume the current modules and stay as they are. Production is built later, so its counts (L5.9 step 5,
  `docs/production-runbook.md`) are the new modules' counts.

### Task L6.1: The modules
**Files:** `modules/gcp-github-wif`, `modules/gcp-ci-planner`, `modules/gcp-ci-applier`: `main.tf`, `variables.tf`,
`outputs.tf`, `tests/*.tftest.hcl`.
- [x] A `github_transfer_owner_id` input in each module: a string, default `""`, validated as empty or digits.
- [x] The owner term, the workflow pins and the planner's subject term, as decided above, in every provider: the
  deploy, preview and drift providers in `gcp-github-wif`, the planner's `ci` provider and the applier.
- [x] The mappings: `attribute.repo_env` on the deploy, preview, drift and applier providers; `attribute.planner_repo`
  on the planner's provider. The existing mappings stay.
- [x] New `google_service_account_iam_member` resources beside each subject member, with the same keys and the same
  role, and `principalSet` members built from the pool's name and the repository ID. The existing members are untouched.
- [x] **Tests:**
  - every exact condition string updated;
  - a run with `github_transfer_owner_id` set asserts the two-ID owner term;
  - a run asserts that no condition contains the repository name;
  - a run asserts each new member's exact `principalSet` string;
  - the validation rejects a non-numeric transfer ID;
  - `make check` passes.

**Executed (2026-12-04):** 71d865a and the fix round d877d5c. The task review found one Critical: without the name, a reusable
workflow from any repository satisfied the pin, so every condition now also requires `job_workflow_ref` to start with
the calling repository's workflows path. It found two Important issues: the planner's subject term was missing without `admits_apply`, and
the counts in the docs were wrong (apps 2c stays 16, `bootstrap/prod` 41, `envs/prod` 11 per service). The scoped re-review addressed all
three, with no new breakage. `make check` passes with credentials blocked: tofu test 215/215, bats 261. Deferred to the
phase review: stale test names about escaping the repository name, and a comment at `gcp-github-wif/main.tf:15`.

### Task L6.2: The roots, CI and the runbook
**Files:** `bootstrap/`, `bootstrap/prod/`, `envs/apps/`, `envs/prod/` (variables, module calls, tests),
`.github/workflows/{plan,drift,apply}.yml`, `docs/operations/` (a new page and its index entry), `tests/`.
- [x] Each root passes a transfer owner ID to its module calls. The name follows the root's existing pattern
  (`ci_github_transfer_owner_id` in the bootstrap roots, `github_transfer_owner_id` in `envs/apps`, an optional field
  of each service in `envs/prod`), with default `""`.
- [x] The workflows pass it from a new secret, `TF_GITHUB_TRANSFER_OWNER_ID`, beside every
  `TF_VAR_*github_owner_id` line. Unset, the secret is an empty string and the conditions keep one owner.
- [x] An input that no longer feeds anything (for example a repository-name input used only by the old pins) is
  removed, with its `TF_VAR_` lines, example tfvars and tests. Each removal is listed in the report.
- [x] **The runbook** `docs/operations/moving-repositories.md`:
  - the owner sets the transfer ID in the untracked tfvars and in the secret;
  - the apply order is `bootstrap/`, `bootstrap/prod/`, `envs/apps`, `envs/prod`, with each root's expected counts
    (in-place provider updates and member adds, 0 to destroy);
  - before the transfer: a `drift.yml` dispatch and a pull request plan still log in;
  - the transfer itself, in the order the platform design gives: infra, then the template once its release App moves;
  - after the transfer: the same checks, then the owner-ID swap, per identity: the bootstrap roots after infra's
    move, each service's identities only after that service's repository has moved (see L6.3);
  - a rename test: rename to a scratch name, run the checks, rename back.
- [x] `make check` passes, plus actionlint and zizmor on the changed workflows.

**Executed (2026-12-04):** c736636, 1cb11d6 and e2a1887, a fmt fix in 129c9ef, and the fix round 8bb6045. The task review
confirmed every count from the code and the workflow wiring. It found one Critical: the `sub_claim_prefix` validations
blocked the owner-ID swap, so they now accept either owner ID, with swapped and neither-matches tests. It found two
Important: the CI dispatch needed the `allow_identity_change` and `allow_privileged_iam` inputs, and the swap must follow
each repository's own move. The scoped re-review addressed all three, with no new breakage. `make check` passes with
credentials blocked: tofu test 215/215, bats 270. `ci_github_repository` and `services[*].github_repository` stay for the
prefix validation until L6.3. Deferred to the phase review: the runbook's minor items (file guards, environment secrets
in the step 6 check, the PR plan in the rename test, a weak `envs/prod` count assertion, a `mode=plan` hint in 7b) and
`expect_failures` runs for the transfer-ID validations.

### Task L6.3: Remove the transition (after every repository has moved)
Each identity's owner ID is swapped only after its own repository has moved and passed its checks: the bootstrap roots
after infra, and each service's identities (`envs/apps`, `envs/prod`) after that service's repository. L6.3 starts only
when every repository whose identity lives here has moved.
- [ ] The subject members, every `sub_claim_prefix` input and its secret, and `github_transfer_owner_id` removed. The
  import blocks keyed by subject are removed too (they are in state since L5.9 2a). So are the remaining
  `github_repository` inputs (`ci_github_repository`, `services[*].github_repository`) and the docs that still set or
  require `TF_GITHUB_REPOSITORY` (`docs/import-runbook.md`, `docs/ci-identity-runbook.md`, `docs/operations/opentofu.md`).
- [ ] The owner's apply shows only destroys of subject members and in-place condition updates.

### Task L6.4: The owner's rollout (owner-run)
- [x] L6.1 and L6.2 merged after L5.9 2c, with `APPLY_ENABLED` as the owner left it. *Executed (2026-12-05):* PR #19
  was merged (3313266) before L5.9 2a; nothing was planned or applied on that push (`APPLY_ENABLED` unset). The gate
  was kept by running L5.9 2a to 2c from 535a3f9, the commit before the merge, and only then the applies below from
  main.
- [x] The applies in the runbook's order, each with its expected counts. *Executed (2026-12-05):*
  - `bootstrap/`: 2 added, 2 changed, 0 destroyed, then `No changes`.
  - `envs/apps`: 5 added, 3 changed, 0 destroyed, then `No changes`.
  - Google accepted the new conditions (`+` and `startsWith`).
  - `envs/prod` and `bootstrap/prod` are not built.
- [x] Per repository: the checks before the transfer, the rename test (only the by-ID members can match), the transfer,
  the checks after it, then that repository's owner-ID swap. *Executed for this repository (2026-12-05), from the
  agent's terminal, on the owner's confirmation of each listed command:*
  - **Checks before the transfer:**
    - drift was green;
    - no custom OIDC subject template on the repository or the organization;
    - the organization's allow-list already covered the 7 actions.
  - **Rename test, as `scratch-rename-test`:**
    - drift was green, and its login step ran;
    - PR #25's plan passed;
    - the owner approved its apply (run 47550573505): `Apply: 0 added, 1 changed, 0 destroyed.`, `Verify: No changes.`
  - **Transfer** to `lodestar-platform/infra`:
    - the repository ID is unchanged;
    - the secrets, variables, environments and their secrets, the ruleset, the settings and the environments'
      reviewer and branch rules all came along;
    - Actions now use the organization's allow-list, which covers every action used here.
  - **Checks after the transfer:**
    - drift was green;
    - PR #26's plan passed (it was closed unmerged);
    - a rename to `lodestar-platform/scratch-rename-test` kept drift green.
  - **Swap (step 8a):** `bootstrap/` 0 added, 2 changed, 0 destroyed. The two owner IDs traded places in both
    conditions and nothing else changed. `No changes` afterwards, and drift was green.

  *Executed for the template (2026-12-05), by the owner from a checklist the agent wrote, with the agent checking each
  result:*
  - **Checks before the transfer:** no custom OIDC subject template; no open pull requests; the organization's
    allow-list already covered every action the template uses; only the README's two badges named the old owner, and
    the deploy and pipelines repositories named it nowhere.
  - **No rename test:** nothing in the template logs in to Google yet (deploys and drift are off), so a rename had no
    by-ID member to exercise (runbook step 6a). Its members get their first test when deploys or drift are turned on.
  - **Transfer** to `lodestar-platform/fullstack_template`: the variables, the `release` environment's secret, the five
    environments and both rulesets came along; it is still public and still a template.
  - **Release App:** moved to the organization and installed on the template only; its App ID is unchanged. The
    transfer had emptied the `release-tags` ruleset's bypass list; the App was put back (`Integration`, `always`).
  - **Renovate:** installed on the organization (Mend: Renovate Only, Interactive). It opened its first pull requests
    within minutes.
  - **Docs site:** rebuilt at `https://lodestar-platform.github.io/fullstack_template/`; the Website field points there.
  - **Swap (step 8b):** the `envs/apps` tfvars and the two owner-ID secrets swapped; the dispatched apply (run
    47577300559), approved by the owner: `Apply: 0 added, 3 changed, 0 destroyed.`, `Verify: No changes.` No private
    value appeared in its log.
  - **Open:** the README badge pull request (template PR #38), whose merge runs `release-please.yml`, the release App's
    first run in the organization.
- [ ] L6.3 merged and applied, once every repository has moved.

### Phase 6 close
A whole-branch review on the most capable model and its single fix wave, a CI-parity replay (`make check`, actionlint,
zizmor) with provider credentials blocked, the plan ticked, then the push and PR on the owner's approval.

**Executed (2026-12-04), for L6.1 and L6.2:** the whole-branch review of 44abc02..e23249d, on the most capable model, found
no Critical and four Important issues:
- the planner's subject term was unanchored (an environment named `pull_request` matched);
- before the transfer, the by-ID members were never exercised;
- the merge gate on L5.9 2a-2c was missing;
- the module READMEs were stale.

It also found seven Minor issues. One fix wave, 8bb3f0f, fixed them all plus the deferred minors it triaged as "fix before merge". Its scoped
re-review: all addressed, no new breakage. A last scoped pass, 2236961, fixed the residuals:
- a rename test before each service repository's move;
- a check that no custom OIDC subject template exists;
- both `APPLY_ENABLED` paths;
- the pinned tools on PATH;
- default-format subject samples in the pattern test.

The CI-parity replay in a fresh clone at 8bb3f0f, with credentials blocked, passed: fmt, validate, tflint, checkov 115/0, tofu
test, bats 272/272, shellcheck, gitleaks, actionlint and zizmor. `make check` passes again at 2236961. gitleaks is clean
on the 15 commits, the authorship is noreply only, and no owner value appears in added lines or messages. Merge gate: L5.9 2a-2c ticked.
Waiting for the owner's approval to push and open the PR.

## Carried from the setup-guide fixes (2026-11-25)

The guides were corrected before the owner's by-hand setup. Their settings are this plan's source, so these land in the modules:
- **L1.3, the maintenance window:** 00:00 to 08:00 UTC on Saturday and Sunday. GKE needs at least 48 hours of maintenance time in any 32 days, counted in blocks of 4 hours or more; the old 4-hour window is refused. Add a test that the window meets the rule.
- **L1.2, `gcp-github-wif`:** a second provider for pull request previews (`github-oidc-preview`, condition on `assertion.environment=='preview'` and `preview.yml` on a pull request merge ref or `main`), and a `preview` deployer. The deployers' cluster role is `roles/container.clusterViewer` if it still holds `container.clusters.connect`, otherwise a custom role with exactly `container.clusters.get` and `container.clusters.connect`.
- **L1.2, `gcp-network`:** an optional proxy-only subnet (`10.129.0.0/23`, `REGIONAL_MANAGED_PROXY`) for the previews' internal Gateway.
- **L2.1, the zone:** the encryption mode set explicitly (Custom, Full (strict)); new zones start in Automatic SSL/TLS.
- **L2.2, tunnel and Access:** the optional wildcard preview route (last in the route list), its wildcard Access application with an `owner` Allow policy and a `preview-smoke` Service Auth policy, and the service token.
- **A new platform add-ons task** (already noted): the in-cluster connector now also has a NetworkPolicy (no ingress; egress to kube-dns, 7844 TCP and UDP and 443 outside private ranges, and the `tier` app namespaces), and the Kyverno install.

## Carried from the template's secrets and drift work (2026-11-26)

The template now reads its app secrets through External Secrets from Google Secret Manager by default, and it has an optional read-only live-drift check. Its GKE guide (sections 12.6 and 14) is the source of these settings:
- **L1.2, `gcp-project` (or a new `gcp-secrets` module):** enable `secretmanager.googleapis.com`. For each app namespace `<service>-<env>` (dev, qa, production), grant `roles/secretmanager.secretAccessor` to `principal://iam.googleapis.com/projects/<number>/locations/global/workloadIdentityPools/<project>.svc.id.goog/subject/ns/<service>-<env>/sa/external-secrets`, with the condition `resource.name.startsWith("projects/<number>/secrets/<service>-<env>-")` and the title `eso-<service>-<env>`. Each database namespace `<service>-<env>-db` (dev, qa) gets the same binding, limited to the exact name `<service>-<env>-db-password`. Use project-level conditional bindings (`google_project_iam_member` with `condition`), never an unconditioned one. Add tests: exactly five bindings, each with its condition, and none without one.
- **Secret values never go through OpenTofu.** A `google_secret_manager_secret_version` with `secret_data` puts the value in state. The module may create the empty secrets (`google_secret_manager_secret`, with replication set). The owner adds the versions by hand, as in guide 14.4. Add a test that no `google_secret_manager_secret_version` resource exists.
- **The platform add-ons task:** install External Secrets from the template's pinned chart, with the template's values file `deploy/external-secrets/external-secrets-values.yaml` (`processClusterStore: false`) and `--server-side=true --force-conflicts`. The per-namespace `ServiceAccount` named `external-secrets` and its `SecretStore` (`deploy/external-secrets/secretstore-secret-manager.yaml`) stay with the template, not here, because the app's namespaces belong to the template's bootstrap.
- **L1.2, `gcp-github-wif`, optional live drift:** one provider per environment, `github-oidc-drift-<env>`, with the attribute condition on the owner ID, the repository ID, `assertion.environment=='drift-<env>'` and `assertion.job_workflow_ref` equal to `<owner>/<repo>/.github/workflows/drift.yml@refs/heads/main`. Grant the provider's principal only the cluster-connect role the deployers use. The drift Role (get and list only, no secrets) comes from the template's bootstrap. Off by default: a variable, `enable_drift`, creates nothing when false.

## Carried from the owner's by-hand setup (2026-11-27)

The owner built the GKE side by hand from the template's guides (owner decision 2026-11-26, option A), and every guide check passed. That includes the first keyless `check` run from GitHub for dev and qa. Phase 1 now **imports** that setup. The modules must describe the live resources exactly, so that the owner's plan shows no change. The inventory (names and settings, no IDs) is in the template's SDD ledger, entry "IMPORT INVENTORY", 2026-11-27. These carry into the tasks:

- **L1.1, the state bootstrap:**
  - The bucket name is a variable (globally unique).
  - Add OpenTofu's native state encryption, with the `gcp_kms` key provider: a key ring and a key in the bootstrap, and rotation set. The bootstrap's own local state migrates into the bucket after the first apply.
  - This is the only new resource of phase 1. The owner applies it, on an explicit go.
- **L1.2, the modules,** with defaults set to the guide's values and every name a variable:
  - **`gcp-project`:** the APIs the owner enabled: compute, container, artifactregistry, iam, iamcredentials, sts, cloudresourcemanager, billingbudgets and secretmanager. `disable_on_destroy = false`.
  - **`gcp-network`:**
    - VPC `apps-vpc`;
    - subnet `apps-subnet`, with `pods`/`services` secondary ranges and Private Google Access;
    - router `apps-router`;
    - NAT `apps-nat`, with auto-allocated IPs, all subnets and ranges, and logging `ERRORS_ONLY`.
  - **`gcp-node-sa`:** `gke-nodes` with `roles/container.defaultNodeServiceAccount`, or the four classic roles where that role doesn't exist.
  - **`gcp-registry`:** optional and **off by default**. The template pushes to GHCR, and the owner created no registry.
  - **`gcp-github-wif`:**
    - The WIF subject prefix is an input (`sub_claim_prefix`, read by the owner from `GET repos/{repo}/actions/oidc/customization/sub`). The members are `<prefix>:environment:<env>`.
    - The deployers get **no** registry writer role (the guide grants none).
  - **`gcp-secrets`:**
    - the ESO bindings as already carried;
    - the secret containers with user-managed replication in the region;
    - the owner's seven secrets (dev/qa db-user, db-password and stats-pass, plus production stats-pass); production's db-user and db-password come with Cloud SQL;
    - never a secret version.
  - **`gcp-budget`** (optional): the project-scoped budget, with the billing account a variable kept in untracked tfvars.
- **L1.3, the cluster:**
  - Name `apps`; channel a variable (the owner chose `STABLE`); spot a variable (on); `enable_cost_allocation`; labels a variable (`cluster=apps`).
  - The node pool is `e2-standard-2`, `pd-balanced` 50 GB, autoscaling 1 to 3, starting at 2.
  - gcloud created the cluster with an inline `default-pool`. Model it so the import shows no change: manage the pool as its own `google_container_node_pool`, and have the cluster ignore its node-pool fields, or match whatever the provider needs. The no-change plan decides.
  - Ignore `node_count` drift from the autoscaler.
- **The edge is the Cloudflare tunnel.** The cluster needs no public Gateway or load balancer from this repository.
- **Shell:** the owner uses zsh. Runbook commands brace every variable that a `:` follows, and print values with `printf`, not `echo`.
- **Not in OpenTofu, now or later:**
  - secret values;
  - the template's namespace bootstrap, the External Secrets release and the SecretStores (Helm and kubectl, later GitOps);
  - the GitHub repository settings, which the template's `scripts/github-settings.sh` already holds as code.
