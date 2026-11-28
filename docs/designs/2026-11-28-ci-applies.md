# Design: OpenTofu applies from CI (plan, approve, apply)

Status: draft for the owner's approval, 2026-11-28. A builder check answered (5 questions, 2 decided by the owner).
After that, a controller self-review fixed 10 points:
- one change per rollout step, with exact counts;
- the planner module's whole resource set and its own pool;
- the `removed` mechanism verified on the pinned version;
- no OpenTofu output in public logs;
- the policy script prints addresses only;
- the identity guard aimed at the deploy and drift identities;
- the artifact's retention against the approval window;
- timeouts and the state lock;
- `APPLY_ENABLED` made three-state: unset, `plan` (dry runs), `true`;
- a bootstrap-change reminder.

## 1. Intent

Today, every apply runs on the owner's machine with the owner's login, following a runbook (README "Applying (by
hand, never from CI)"). CI only plans, as the read-only `tofu-planner`, and runs drift weekly.

This design moves the normal apply into GitHub Actions. A change merged to `main` is planned in CI, the owner
approves that exact plan in GitHub, and CI applies it. The result:

- **One path for every change.** The cloud follows `main`, with a run log and an approval record for each apply.
- **No cloud write credentials on a laptop** for day-to-day changes.
- **The same tool versions and inputs every time.**
- **The reviewed plan is the applied plan.** Nothing is re-planned between approval and apply.

## 2. Goals, non-goals, anti-goals

**Goals**
- Run plan and apply in CI for the roots `envs/apps` and `envs/prod`, each with its own approval and identity. The
  same pattern must later serve a Cloudflare root.
- Provide a dry run: a manual run in plan mode, which never applies.
- Apply exactly the bytes the owner approved, with stale plans refused.
- Put a hard human gate before any write: a GitHub environment with the owner as required reviewer.
- Give each project a least-privilege applier identity, which only this workflow on `main` can assume.
- Use automatic guards, so certain plans stop before approval: any destroy or replace, any grant of a privileged
  role, and any change to a CI identity. Each needs an explicit input on a manual run.
- Verify every apply by plan: the next plan must report "No changes".
- Keep it auditable: a job summary per run, the approval record, and a comment on the merged PR.

**Non-goals**
- Applying the `bootstrap/` roots from CI. They hold the state backend and the CI identities themselves, so they
  stay manual by design.
- Imports, undeletes, the Cloudflare token step and other one-off operations. These stay runbook steps.
- Applying from pull requests. PRs keep getting plans only.
- Building the Cloudflare root itself. That's Phase 2; this design only leaves room for it.

**Anti-goals** (any of these makes it a failure, even if it works)
- A path from a PR, a fork or any branch other than `main` to the applier identity.
- An unencrypted plan, or any input value, visible in an artifact or a log of this public repository.
- An apply that starts without the owner's approval in GitHub.
- An applier that can change its own identity, its own rights, or the state backend.
- An apply that silently destroys or replaces resources.

## 3. Constraints (how the repo works today)

- **`plan.yml`** has one job per root:
  - It logs in through WIF as `tofu-planner`. Each project has its own planner, defined by `modules/gcp-ci-planner`
    and called from `envs/apps` and from `envs/prod`.
  - It reads ~14 inputs as `TF_VAR_*` from repository secrets and variables, gated by a "configured" check.
  - It plans with `-lock=false`, because the planner only reads the state bucket.
  - It writes a redacted summary through `scripts/ci-plan.sh`. The plan file never leaves the runner.
- **The planner's WIF condition** admits only `plan.yml` or `drift.yml`, on `main` or a PR merge ref, for the events
  `pull_request`, `schedule` and `workflow_dispatch`.
- **Today the planner lives in the env roots.** It is called from `envs/apps` and `envs/prod`, together with its
  grants on the state bucket and the state key (`modules/gcp-ci-planner/main.tf`). So a CI apply of an env root
  would today be able to change access to the state backend. Section 5.7 moves it out.
- **The planner's roles:** `roles/viewer`, `iam.securityReviewer` and `serviceusage.serviceUsageConsumer`; object
  viewer on the state bucket; encrypter/decrypter on the state key; billing viewer.
- **`envs/*/backend.tf`** uses `gcs` with variables (OpenTofu ≥ 1.8). The `encryption` block enforces
  `aes_gcm` + `gcp_kms` for **both state and plan** (`plan { … enforced = true }`), so OpenTofu cannot write an
  unencrypted plan file.
- **`bootstrap/` and `bootstrap/prod/`** keep their backend and encryption in a git-ignored `override.tf`, and the
  owner applies them by hand.
- **There are no GitHub environments yet.** `scripts/github-settings.sh` (dry run by default, `--apply`) manages
  the ruleset: `CI OK` and the PR-title check are required, merges are squash only, and there are no bypass actors.
- **The repository is public.** Workflow artifacts and logs can be read by anyone, so everything uploaded must be
  encrypted or free of values.
- **The plan's Global Constraint stays in force:** the agent never applies and never uses cloud credentials. CI
  applying, after the owner's approval, does not change that.

## 4. Approaches

**How the approved plan reaches the apply job.**
- **A. An encrypted saved plan — chosen by the owner.**
  - The plan job writes the plan, which is already KMS-encrypted by the enforced `plan` block, and uploads it as a
    short-lived artifact.
  - The apply job downloads it after approval and runs `tofu apply` on exactly those bytes. OpenTofu refuses a
    stale plan.
- **B. Re-plan in the apply job, and apply only if a fingerprint of the changes matches the approved plan.**
  - No artifact, but what gets applied is a second, equivalent plan, not the approved one.
  - Fingerprints break on harmless differences, or are too coarse if they ignore values.
  - Rejected.

**What starts an apply.**
- **1. Every merge to `main` that touches a root — chosen by the owner.** Manual runs stay available for dry runs
  and retries.
- **2. Manual runs only.** Merged changes can sit unapplied, and the cloud drifts from `main`. Rejected.

**Other options considered:**
- **Atlantis or a hosted TACOS:** another service to run and secure, or a third party holding cloud credentials.
  Out of scope for a single-owner platform.
- **Folding apply into `plan.yml`:** that mixes the PR path with the write path, and the anti-goals need them apart.
  Rejected.

## 5. Design

### 5.1 Flow

```
merge to main (paths of a root)      manual run (root, mode=plan|apply, allow_* inputs)
            \                          /
             v                        v
  plan-<root>  [tofu-planner, read-only]
     tofu plan -out (encrypted by the enforced plan block)
     summary (redacted) + policy checks (5.4)
     exit 0 (no changes) ............................................. stop, nothing to approve
     exit 2 + policy pass + mode=apply: upload encrypted plan (1 day) + digest
            |
            v
  apply-<root>  environment: infra-apply-<root>   <- the owner approves in GitHub
     [tofu-applier-<project>, write]
     download, verify the digest, tofu apply <plan>        (stale plan: refused)
     tofu plan -detailed-exitcode must be 0 ("No changes"), else the run fails
     summary + comment on the merged PR
```

### 5.2 Triggers and modes

- **`push` to `main`:**
  - It runs for paths under `envs/<root>/**`, `modules/**` and `scripts/ci-*.sh`, decided per root by the existing
    `scripts/ci-changed.sh`.
  - This always uses `mode=apply`, so the run waits for approval.
  - The `allow_*` inputs are always false on this path.
- **`workflow_dispatch`** has these inputs:
  - `root` (`apps`, `prod`);
  - `mode`: `plan` (the default, a dry run) or `apply`;
  - `allow_destroy`, `allow_privileged_iam` and `allow_identity_change`, all false by default.
- **Never on `pull_request`.** The WIF conditions enforce this, not only the workflow (5.6).

### 5.3 Plan job (per root)

- **Identity:** it runs as the existing `tofu-planner`, which moves to the bootstrap roots (5.7). Its WIF condition
  is extended there to admit `apply.yml@refs/heads/main` for the events `push` and `workflow_dispatch`. It keeps
  `-lock=false`; staleness is caught at apply time.
- **Inputs:** the same `TF_VAR_*` inputs and the same "configured" gate as `plan.yml`. These are factored into one
  shared script or step, so plan, drift and apply cannot drift apart.
- **Plan file:** `tofu plan -out=<root>.tfplan -detailed-exitcode`. The file is encrypted, because the enforced plan
  block guarantees it.
- **Summary:** the redacted summary from `ci-plan.sh`, written to the job summary. No OpenTofu output goes to the
  log (5.6, "Logs").
- **`APPLY_ENABLED` is three-state** (5.12):
  - **unset:** the workflow skips with a notice, because the planner doesn't admit `apply.yml` before rollout step
    2c;
  - **`plan`:** merges and dispatches plan and summarise only, a free dry run, and never upload or request approval;
  - **`true`:** the full flow.
- **Upload guard:** before any upload, a check confirms the file is an OpenTofu encrypted plan, not a plain plan
  zip. If it isn't, the job fails. This defends against someone weakening the encryption block.
- **Upload:** the artifact `tfplan-<root>-<run_id>`, kept for 2 days, plus its SHA-256 passed as a job output.
  An approval after that finds no artifact, and fails safely with nothing applied. The runbook says: re-run. An
  older plan is likely stale by then anyway.
- **No changes:** with exit code 0, nothing is uploaded and no apply job runs, so the owner gets no approval request.

### 5.4 Policy checks on the plan (before approval)

A script (`scripts/ci-plan-policy.sh`, jq over `tofu show -json`) fails the plan job, with a clear summary line,
when:

- **Destroy or replace:** any `delete` action, including the delete half of a replace. It passes only with
  `allow_destroy`.
- **Privileged IAM:** any IAM binding or member created or changed that grants `roles/owner`, `roles/editor`,
  `roles/iam.securityAdmin`, `roles/iam.serviceAccountTokenCreator` or `roles/resourcemanager.projectIamAdmin`, at
  any scope. It passes only with `allow_privileged_iam`. The list lives in one file, tested.
- **Identity change:** any change to a workload identity the env roots manage: the deployers, the previews' deployer
  and the `drift` identities (`modules/gcp-github-wif`), with their WIF providers and bindings. It passes only with
  `allow_identity_change`. The planner and the applier live in bootstrap (5.7), so an env plan never contains them.
  The guard also fails on them defensively, in case they ever reappear in an env root.
- **Deletion protection:** any resource whose `deletion_protection` goes from true to false. It passes only with
  `allow_destroy`.

The `allow_*` inputs exist only on manual runs, so a merge can never pass these checks. Each `allow_*` used is
printed in the summary and in the PR comment.

The script reads the plan JSON on the runner and prints **only** resource addresses, actions and role names, never
an attribute value. The JSON (which holds values) is never uploaded and is deleted at the end of the job.

**A bootstrap reminder:** a merge that touches `bootstrap/**` triggers nothing to apply. It gets a PR comment and a
summary line instead: "bootstrap changed: apply it by hand, runbook <section>". So a bootstrap change can't sit
unapplied silently.

### 5.5 Approval

- **GitHub environments:** one per root, `infra-apply-apps` and `infra-apply-prod`.
- **Required reviewer:** the owner, with self-review allowed, since there is one maintainer.
- **Deployment branches:** `main` only.
- **Production:** `infra-apply-prod` adds a 5-minute wait timer, a pause to abort before a production write.
- **Who creates them:** `scripts/github-settings.sh`, in the same dry-run-first style as the ruleset.
- **Secrets:** the applier's WIF provider and service account are **environment secrets** of that environment,
  so only a job that passed the gate can read them.

### 5.6 Apply job (per root)

- **Gate:** `environment: infra-apply-<root>`, so it starts only after approval.
- **Concurrency, "newest wins":** a newer plan for a root already contains every older merged change. So when a
  newer run for the same root reaches its approval step, any older run still **waiting** for approval is cancelled
  and never asks again. An apply that is already **running** is never cancelled.
  - **Amended 2026-11-28 (L5.6 review): no concurrency groups on the apply jobs.** GitHub keeps one pending job per
    group and cancels the older pending one by queue time, not by commit. And a push plans only the roots its own
    commit touched. So a group can cancel the newer change, or a run for another root. Both lose a change.
  - **Instead, "superseded" is decided per root.** After approval and before download, the apply job checks
    whether any commit on `main` after this run's commit changed that root's paths (the same path rules as the
    plan's filter). If one did, it skips with a notice ("superseded by <short sha>; that run applies it"): that
    run's plan for the root contains this one. Otherwise it applies.
  - **Amended 2026-11-28 (final review): the check runs the approved commit's scripts.** The job checks out `main`
    (`ref: main`, `fetch-depth: 0`, so `origin/main` is main's tip), detaches to this run's commit and asserts
    `HEAD` is it, and only then runs `scripts/ci-superseded.sh` against `origin/main`. No script from main's tip runs
    in a job that holds `id-token: write`.
  - **Safety doesn't depend on ordering.** The state lock (`-lock-timeout=5m`) serialises applies, and OpenTofu
    refuses a stale saved plan. That's reported as "stale: re-run the workflow".
  - A stale plan, from a race the groups don't cover, is refused by OpenTofu with nothing applied. The runbook
    says: re-run.
- **Order across roots:** when one change touches both roots (for example `modules/**`), `apply-prod` runs only
  after `apply-apps` has applied **and** verified in the same run (`needs:`). If apps fails, prod doesn't apply,
  and the summary says why. When only one root changes, that root runs alone.
- **Identity:** `tofu-applier`, in that root's project.
- **Steps:**
  1. Download the artifact and verify its SHA-256 against the plan job's output.
  2. `tofu init`, then `tofu apply <root>.tfplan`, with locking on. A stale plan fails here, and nothing is applied.
  3. Run `tofu plan -detailed-exitcode` again. It must exit 0; exit 2 fails the job with "apply left changes".
  4. Delete the artifact (the API, so the job also needs `actions: write`) after a successful apply, and post the
     result.
- **Logs:** `tofu apply` and the verify plan write their full output to a file on the runner, never to the log.
  Apply lines carry ids that contain the project ID and service-account emails, and this repository is public.
  - The job prints only a redacted result: counts, resource addresses, and on failure the error's summary line,
    passed through the same redaction as `ci-plan.sh`.
  - GitHub's automatic masking of secret values stays as a second layer, not the only one.
  - The output file is deleted at the end of the job.
- **Timeouts:** the plan job 15 minutes; the apply job 90 minutes, because GKE node-pool and cluster changes can
  take long.
  - A job that times out or is killed may leave the state lock held. The runbook's break-glass section covers
    `tofu force-unlock`, by hand, with the lock id from the error.

### 5.7 Identities

- **Every CI identity lives in the bootstrap roots** (owner decision). That covers the applier and the planner, with
  their WIF providers and their grants. They're defined in `bootstrap/` (apps project) and `bootstrap/prod/`, which
  stay manual, next to the state backend. The env roots then hold no CI identity and no grant on the state bucket or
  key, so no CI apply can touch them.
  - **The planner module moves whole.** It owns its own WIF pool: id `github-infra` (resource
    `google_iam_workload_identity_pool.ci`), separate from the app pool `github` that `modules/gcp-github-wif`
    creates. It also owns its provider, the service account and its WIU binding, its
    project roles, its bucket and key grants, the `cloudbilling` service and the billing-viewer grant. Every one of
    these moves together.
    - The builder checks that nothing else in `envs/*` manages the same objects (for example the `cloudbilling`
      service through the project module), and resolves any overlap before the move.
    - The service account, the provider and their names don't change, so `plan.yml` and `drift.yml` keep their
      secrets as they are.
  - **The planner moves once, by hand, with nothing destroyed.** In this order, per project:
    1. In `bootstrap/` (later `bootstrap/prod/`), call the planner module with `import` blocks, its configuration
       unchanged. The plan shows **12 to import, 0 to add, 1 to change, 0 to destroy**. The 1 change is
       `google_project_service.cloudbilling` gaining `disable_on_destroy` and `disable_dependent_services`, which the
       importer leaves unset (state only, no API call). Any other change, or any create, is a stop. Apply.
       (Corrected 2026-11-28, from the L5.3 review.)
    2. In `envs/apps` (later `envs/prod`), drop the call and remove the planner from that state **without
       destroying it**. The plan shows **0 to destroy**. Apply.
       - The builder verifies the mechanism on the OpenTofu version pinned in `scripts/tools.sh`: a `removed` block
         that forgets without destroying, or else `tofu state rm` in the runbook.

    No env apply runs between the two steps. The builder writes both plans' exact expected lines into the runbook.
- **The applier** is a service account `tofu-applier` per project, in the same bootstrap roots. It has **its own
  pool**, `github-infra-apply`, with its own provider and role bindings.
  - **Why its own pool:** a WIF principal (`principal://…/workloadIdentityPools/<pool>/subject/<sub>`) belongs to
    the pool, not to one provider. A token exchanged through any provider in a pool matches that pool's principals.
  - In the planner's pool, the planner's provider admits pull-request runs. So a PR job naming
    `environment: infra-apply-<root>` could mint the applier's principal through it, leaving only GitHub's
    environment gate in the way. One pool per trust boundary closes that path (Google, "Best practices for using
    Workload Identity Federation"). Amended 2026-11-28, from the L5.1 review.
  - **A second layer:** when the planner admits `apply.yml`, its condition also pins `assertion.sub` to its own two
    subjects (`<prefix>:pull_request`, `<prefix>:ref:refs/heads/main`). Its event and workflow clauses become two
    exact disjuncts: the existing one, and `push`/`workflow_dispatch` with `apply.yml@refs/heads/main`.
- **The applier's WIF condition:**
  - repository owner id and repository id match;
  - `event_name in ['push','workflow_dispatch']`;
  - `job_workflow_ref` is `…/.github/workflows/apply.yml@refs/heads/main`;
  - the principal subject is `<sub_prefix>:environment:infra-apply-<root>`.

  A PR, a fork, another workflow or another branch cannot get a token.
- **The applier's roles are derived from the resource types the root manages**, not Owner or Editor.
  - The builder lists every resource type in each root's module tree and maps each to the narrowest predefined role.
    That list goes in the module as data, and a `tofu test` asserts it.
  - Plus: object admin on the state bucket (for the lock), and encrypter/decrypter on the state key (state and
    plans).
  - Plus, where the root manages a budget: billing roles on the billing account. The builder documents why each role
    is needed.
- **The applier can grant only the roles the roots use** (owner decision). The env roots manage IAM grants, so the
  applier needs IAM-admin-class roles. Each of those bindings carries an IAM condition, so the applier can grant or
  revoke only an allowed list of roles:
  `api.getAttribute('iam.googleapis.com/modifiedGrantsByRole', []).hasOnly([...])`.
  - **Amended 2026-11-28 (final review):** an empty allowed list is written as `hasOnly(['none'])`, never
    `hasOnly([])`, which Google doesn't document (docs/operations/ci-applier-roles.md, "An empty allowed list").
  - **The allowed list** is exactly the roles the env roots grant today. It lives in the bootstrap root as one
    variable.
  - **A test compares** that list with every role literal granted under `envs/` and `modules/`, and fails on any
    difference. So a root that needs a new role first gets it added to the list in bootstrap, by hand.
  - **What it rules out:** CI can never grant Owner, Editor or IAM admin roles, even with an approved plan.
  - **The state backend stays out of reach by resource, not by role name** (amended 2026-11-28, from L5.2):
    - the root grants `roles/cloudkms.cryptoKeyEncrypterDecrypter` to GKE's service agent on the GKE secrets key, so
      that role is on the allowed list;
    - every applier role that can act on Cloud KMS or Cloud Storage at project level carries a resource-name
      condition admitting only the root's own resources (for KMS, the location and the GKE secrets key ring);
    - so the applier can never destroy, disable or re-permission the state key or bucket. Its only state access is
      its two state grants.
  - **One allowed list per IAM-admin binding** (amended 2026-11-28, L5.2 round 2). Each binding admits only the
    roles granted through the resource types it administers. So the project-level IAM admin can never grant
    `roles/iam.workloadIdentityUser` or the KMS encrypter role project-wide; those are granted only on a service
    account or a key.
  - **The prod custom role's definition lives in `bootstrap/prod`**, so the applier can grant it but never edit it.
  - **Custom roles and audit settings:** `modifiedGrantsByRole` doesn't limit custom-role definitions or a project's
    audit-log configuration. Changes to either are privileged (5.4): they need `allow_privileged_iam` and the
    approval.
  - **Where Google can't enforce it:** some resource types don't honour the condition on their IAM endpoints. The
    builder lists those, with the source. For them, the privileged-IAM and identity-change checks (5.4), the approval
    gate and the audit logs remain the control. The runbook says so plainly.

### 5.8 Observability

- **Every run** writes a job summary: root, mode, counts, the policy result, any `allow_*` used, and the plan digest.
- **On a merge,** the workflow comments on the merged PR: "plan: N to add / M to change / K to destroy, waiting for
  approval", then the apply result. This needs `pull-requests: write` on that job only.
- **Failure:** a failed apply or verify keeps the run red. It also opens (or updates) an issue "Apply failed in
  envs/<root>", like `drift.yml`'s issues, and closes it on the next green apply.

### 5.9 Failure, rollback, break-glass

- **A failed apply leaves a partially applied state.** That's consistent, because OpenTofu writes state per
  resource. The verify step shows what's left. Fix forward with a PR, or re-run the workflow.
- **Rollback is a revert PR,** which goes through the same flow. The state bucket's object versions remain the
  last resort, documented, by hand.
- **Break-glass:** the owner's local apply stays documented as an emergency path. It's the old runbook section,
  renamed. It records why it was used, in an issue.

### 5.10 Docs that change

- **README:** "Applying" describes the CI flow. The local apply becomes "Break-glass", and line 7's "CI never runs
  `tofu apply`" is rewritten.
- **Runbooks** (`docs/operations/*`, `docs/production-runbook.md`, `docs/ci-identity-runbook.md`): steps that
  apply a root become "merge, then approve the run", except the bootstrap and import steps.
- **A new runbook section:** how to approve, read the summary, use dry runs and the `allow_*` inputs, and what to do
  when apply or verify fails.
- **The plan's Global Constraints:** add that CI applies non-bootstrap roots after the owner's approval. The agent
  rule is unchanged.

### 5.11 Testing

- **bats:**
  - `ci-plan-policy.sh`, against fixture plan JSONs: each guard firing, each `allow_*`, and a clean plan;
  - the encrypted-plan upload guard, with a plain plan zip refused;
  - the digest check.
- **`tofu test` (mock providers):**
  - the bootstrap applier module: its roles list, the exact WIF condition and subject, no Owner or Editor;
  - the IAM condition on every IAM-admin binding, with exactly the allowed-role list;
  - the planner's extended condition, and the planner no longer called from `envs/*`.
- **A sync test:** the allowed-role list in bootstrap equals every role literal granted under `envs/` and
  `modules/`. It fails, naming the role, on a missing or extra entry.
- **Workflow checks:** actionlint and zizmor, plus a bats or yq test that asserts the structural invariants:
  - no `pull_request` trigger;
  - the apply jobs have `environment:`;
  - the `allow_*` inputs exist only on dispatch;
  - concurrency set;
  - minimal `permissions`.

### 5.12 Rollout

1. **Code and tests merged,** with `APPLY_ENABLED` unset, so the workflow skips with a notice.
2. **Owner, by hand, the apps project** (a normal runbook step, not break-glass). Each step is its own reviewed plan
   and apply, so each plan's expected counts are exact and simple:
   1. **`bootstrap/`, the move.** Import the planner as it is. Expect **12 to import, 0 to add, 1 to change
      (`cloudbilling`'s two state-only attributes), 0 to destroy**.
   2. **`envs/apps`, the release.** The planner leaves that state. Expect **0 to destroy**, then a plan reporting
      `No changes`.
   3. **`bootstrap/`, the new parts.** The applier, with its conditional IAM-admin grants, and the planner's WIF
      condition extended for `apply.yml`. Expect **adds for the applier and one in-place update** (the planner's
      provider condition), **0 to destroy**.
   4. **`github-settings.sh --apply`** creates `infra-apply-apps`, and the environment secrets get set.
3. **Dry run:** set `APPLY_ENABLED=plan`, then a manual run with `mode=plan` for `apps`. Expect `No changes`: the
   live-drift identities are already applied, and step 2 left nothing pending.
4. **First real run:** set `APPLY_ENABLED=true`. The first harmless change, for example a label, goes through merge,
   approve and apply, with verify reporting `No changes`.
5. **Prod:** the same steps, when production is built (`bootstrap/prod`, `infra-apply-prod`).
6. **Docs flip** (5.10) in the same PR as step 1. Steps 2–5 get ticked in the plan as the owner runs them.

## 6. Decisions

**By the owner (2026-11-28):**
- CI applies, with a dry-run mode and production-grade guards.
- A: an encrypted saved plan, the exact approved bytes.
- Every merge to `main` starts the flow, with manual runs for dry runs and retries.
- Every CI identity lives in the bootstrap roots: the applier, and the planner moved there with its state-backend
  grants.
- The applier's IAM-admin roles carry a condition, so it can grant only the roles the roots use.

**Calls made in this design** (open to the owner's correction):
- **Both roots, each separate;** `bootstrap/` stays manual.
- **No new KMS key:** plans reuse the enforced plan encryption with the state key.
- **The plan job runs as the planner,** and only the apply job uses the applier.
- **The applier** has derived roles (never Owner or Editor), and logs in only through its environment subject.
- **"Newest wins":** an older run waiting for approval is superseded by a newer plan for the same root, and a
  running apply is never cancelled.
- **Apps before prod** when one change touches both roots.
- **The four policy guards,** passable only by explicit inputs on manual runs.
- **Prod:** a 5-minute wait timer.
- **A PR comment and an apply-failure issue.**
- **A three-state `APPLY_ENABLED`** (unset, `plan`, `true`) for the rollout.

## 7. Left to the builder

- The exact role list per root, with the reason for each role.
- Which resource types' IAM endpoints honour `modifiedGrantsByRole`, with the source for each.
- How to detect "this is an encrypted plan" robustly, with the OpenTofu version pinned in `scripts/tools.sh`.
- The `removed`-without-destroy mechanism on that version (5.7), and any overlap between the planner module and the
  rest of `envs/*`.
- The redaction filter for apply output: reuse `ci-plan.sh`'s, extended to apply's line shapes, with bats fixtures.
- Factoring the `TF_VAR_*` mapping shared by `plan.yml`, `drift.yml` and `apply.yml`.
- How the workflow finds the merged PR for the comment (the commit's associated PR).
- Wording and placement of the runbook sections.
