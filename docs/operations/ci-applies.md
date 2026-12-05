# Operations: CI applies (plan, approve, apply)

Part of the [operations runbook](README.md). This page is the one runbook for the CI apply flow of `envs/apps` and
`envs/prod`: how a change reaches the cloud, how you approve it, what to do when something fails, and the rollout
that switches it on. Other pages link here instead of repeating it. The design, with its reasons, is
[`docs/designs/2026-11-28-ci-applies.md`](../designs/2026-11-28-ci-applies.md); the applier's roles are in
[ci-applier-roles.md](ci-applier-roles.md).

What stays by hand, always: the `bootstrap/` and `bootstrap/prod/` roots (they hold the state backend and every CI
identity), imports, undeletes and other one-off operations. The agent that wrote this code never applies anything;
CI applies a non-bootstrap root only after your approval in GitHub.

Conventions, as in the rest of the runbook: 🔍 read-only, ✏️ changes something, every block is followed by an
`Expect` line, and commands are written for zsh (braced variables, `printf`, no comments in blocks). Run them from
this repository's root. The `apps` terminal loads `~/gke-setup.env`, which sets `LODESTAR_REPO` (the CI identity
runbook, [step 1](../ci-identity-runbook.md#1-this-repositorys-ids-and-subject-prefix)); `gh` must not see the
template's `GH_REPO`, so every block that calls `gh` unsets it or passes `-R`. A production terminal loads
`~/prod-setup.env` instead (production runbook, step 0.3).

## 1. How it works

```text
merge to main (a change under envs/<root>/, modules/ or the CI scripts)
manual run: gh workflow run apply.yml -f root=<root> -f mode=plan|apply [-f allow_*=true]
        |
        v
plan-<root>    as the read-only planner (tofu-planner), no approval needed
  tofu plan -out (the file is encrypted with the state key), redacted summary, policy guards
  no changes ................................................. stop: nothing to approve
  guard hit without its allow_* input ........................ stop: the job is red
  mode=plan, or APPLY_ENABLED=plan ........................... stop: summary only
  changes + guards pass + mode=apply + APPLY_ENABLED=true .... upload the encrypted plan (2 days) and its SHA-256
        |
        v
apply-<root>   environment infra-apply-<root>: waits for your approval (prod: then a 5-minute timer)
  superseded by a later commit to this root? ................. skip with a notice
  as the applier (tofu-applier), with the environment's secrets APPLY_WIF_PROVIDER and APPLY_SA:
  download, check the digest and the encryption, tofu apply <exactly that file>
  verify: tofu plan -detailed-exitcode must report No changes
  delete the artifact, comment on the merged PR, close (or open) the issue "Apply failed in envs/<root>"
```

- **Triggers:** a push to `main` (a squash merge) and `workflow_dispatch` only. Never a pull request: the planner's
  and the applier's Workload Identity conditions admit `apply.yml` only on `main`, and the applier only through its
  environment's subject.
- **Which roots plan:** `scripts/ci-changed.sh` decides, with `bootstrap/**` filtered out first. `envs/apps/` plans
  apps; `envs/prod/` plans prod; `modules/` and the CI scripts plan both. A manual run plans the root you name. A
  change under `bootstrap/` or `bootstrap/prod/` plans no env root here (section 8); a pull request's `plan.yml` does
  plan prod for `bootstrap/prod/`.
- **Both roots in one merge:** `apply-prod` waits for `apply-apps`. It runs when apps applied, was skipped (no
  changes) or was superseded, and never after an apps failure.
- **Logs:** the public log gets counts only. The job summary, the PR comment and the issue hold counts, resource
  addresses, actions, role names and error headlines, all redacted; never an attribute value. The plan, its JSON and
  the apply output live in runner files that are deleted.
- **Timeouts:** 15 minutes to plan, 90 to apply (GKE changes are slow). The state lock waits up to 5 minutes.

## 2. Approving a run and reading the summary

A merge that changes a root ends its plan job with the summary and, on the merged PR, a comment
`### envs/<root>: plan, waiting for approval` with the same summary and a link to the run. GitHub also notifies you
that a deployment is waiting for review.

The summary of `Plan envs/<root>` reads, top to bottom:

- `### Plan for envs/<root>` and `Mode: apply; APPLY_ENABLED: true.`;
- `Plan: N to add, M to change, K to destroy, R to replace.` (from the plan JSON; imports and forgets aren't counted
  in it, but they are listed);
- one line per changed resource, `- <address>: <actions>`, in a text block;
- any `allow_*` input used (`` - `allow_destroy` used ``), then the policy hits, one per line,
  `- <guard>: <address> (<actions>[, <role>])`;
- `Plan digest (SHA-256): <64 hex characters>`, the exact file the apply job will use.

Before you approve, check:

1. The addresses and actions are what the PR meant to change. Compare them with the PR's own plan (the `Plan`
   workflow on the PR): they can differ if another change merged in between, and then you need to know why.
2. No destroy and no replace you didn't expect. A destroy can't reach the approval step without `allow_destroy`,
   which only a manual run can set.
3. On production: the same, and you have time for the 5-minute wait timer that follows the approval.

✏️ Approve in the browser: the run's page, **Review deployments**, tick `infra-apply-<root>`, then **Approve and
deploy** (or **Reject**). The same from the terminal: first the waiting environment's id.

```bash
unset GH_REPO
RUN_ID="$(gh run list --workflow apply.yml -R "${LODESTAR_REPO}" --limit 1 --json databaseId --jq '.[0].databaseId')"
gh api "repos/${LODESTAR_REPO}/actions/runs/${RUN_ID}/pending_deployments" --jq '.[] | [.environment.id, .environment.name] | @tsv'
```

Expect: one line, a number and `infra-apply-apps` (or `infra-apply-prod`). No line: nothing is waiting in that run
(check `RUN_ID` is the run you mean, with `gh run list --workflow apply.yml -R "${LODESTAR_REPO}" --limit 5`).

✏️ Approve it (use `state=rejected` to reject; the comment is required and is stored with the approval record):

```bash
ENV_ID="$(gh api "repos/${LODESTAR_REPO}/actions/runs/${RUN_ID}/pending_deployments" --jq '.[0].environment.id')"
gh api -X POST "repos/${LODESTAR_REPO}/actions/runs/${RUN_ID}/pending_deployments" -F "environment_ids[]=${ENV_ID}" -f state=approved -f comment="plan summary reviewed" --jq '.[].id'
gh run watch "${RUN_ID}" -R "${LODESTAR_REPO}"
```

Expect: a deployment id, then the run proceeds to `Apply envs/<root>` and ends green. Its summary says
`### Apply of envs/<root>`, `Apply: N added, M changed, K destroyed.` and `Verify: No changes.`; the merged PR gets
a comment `### envs/<root>: applied and verified`. Any other result: section 6.

## 3. Dry runs and the allow inputs

A dry run plans and summarises and never applies, uploads or asks for approval. Use it before a risky merge, after a
break-glass apply, or to see what a root would do now.

🔍 Starts a run that only reads the cloud.

```bash
unset GH_REPO
gh workflow run apply.yml -R "${LODESTAR_REPO}" -f root=apps -f mode=plan
sleep 10
gh run watch "$(gh run list --workflow apply.yml -R "${LODESTAR_REPO}" --limit 1 --json databaseId --jq '.[0].databaseId')" -R "${LODESTAR_REPO}"
```

Expect: the job `Plan envs/apps` succeeds and its summary starts `Mode: plan`; with nothing pending it reads
`Plan: 0 to add, 0 to change, 0 to destroy, 0 to replace.` and `No changes.`. No apply job starts. Use `root=prod` for
production.

**The guards** fail the plan job, before any approval, when the plan contains (`scripts/ci-plan-policy.sh`):

| Guard | Fires on | Passes only with |
| --- | --- | --- |
| `destroy` | any delete, including the delete half of a replace | `allow_destroy` |
| `deletion-protection` | `deletion_protection` going from true to false (or to unknown) | `allow_destroy` |
| `privileged-iam` | a grant of a role in `scripts/ci-privileged-roles.txt`, an unconditioned project-level `roles/secretmanager.secretAccessor`, and any change to the types IAM can't limit (service-account IAM and keys, billing-account IAM, audit config, IAM policies, custom roles, Principal Access Boundary) | `allow_privileged_iam` |
| `identity` | any change under `modules/gcp-github-wif` (the deployers and the drift readers), and any workload identity pool or provider anywhere | `allow_identity_change` |

A merge always runs with the three inputs false, so a merge whose plan hits a guard ends red with
`the plan hits a policy guard that no allow_* input allows; see the summary`, and nothing waits for approval. The
merged PR gets `### envs/<root>: blocked by a policy guard, nothing to approve` with the hit lines and
`Read each hit, then dispatch with the matching allow_* input to proceed`. Read the summary's hit lines. If the change is intended, run the plan again by hand with the matching input and
`mode=apply`; it then waits for your approval like a merge:

✏️ (after approval, this applies; the inputs only let the plan reach the approval step)

```bash
unset GH_REPO
gh workflow run apply.yml -R "${LODESTAR_REPO}" -f root=apps -f mode=apply -f allow_identity_change=true
```

Expect: a new run whose summary lists `` - `allow_identity_change` used `` above the hits, then the approval request
of section 2. An input lets every hit of its guard through, so pass only the ones the hits need. Removing a drift reader, for example, is a destroy of an identity and
of its service-account IAM, so it needs `allow_destroy=true`, `allow_identity_change=true` and
`allow_privileged_iam=true`.

## 4. The three APPLY_ENABLED states

`APPLY_ENABLED` is a repository variable. It switches the whole workflow, for both roots:

| Value | What a merge or a manual run does |
| --- | --- |
| unset (or any other value) | only the job `Apply disabled` runs, with the notice `apply.yml is off: set the repository variable APPLY_ENABLED to plan or true (docs/operations/ci-applies.md)` |
| `plan` | the plan jobs plan, check and summarise; nothing is uploaded and no apply job runs, even with `mode=apply` |
| `true` | the full flow of section 1 |

✏️ Set it (`plan` or `true`), or remove it:

```bash
unset GH_REPO
gh variable set APPLY_ENABLED --body plan -R "${LODESTAR_REPO}"
gh variable list -R "${LODESTAR_REPO}" | cut -f1,2 | grep '^APPLY_ENABLED'
```

Expect: `Created variable APPLY_ENABLED` (or `Updated`), then `APPLY_ENABLED` and `plan`. To stop CI applies while
keeping dry runs, for example while you apply by hand (README, "Break-glass"), set it to `plan` as above: merges then
only plan. Deleting it (`gh variable delete APPLY_ENABLED -R "${LODESTAR_REPO}"`) stops dry runs too. A run that is
already waiting for approval keeps waiting: reject it as well.

## 5. Superseded and stale runs

There are no concurrency groups: every merge gets its own run, and several can wait for approval at once. What keeps
them safe:

- **Superseded:** after you approve, and before it downloads anything, the apply job checks whether a later commit
  on `main` would plan the same root. If one did, it skips with
  `superseded by <short sha>, a later change to envs/<root>; its run plans this root (check that run's status)`:
  that later run's plan contains this change too. The PR comment says
  `### envs/<root>: superseded by a later change to this root`. The check runs the approved commit's own scripts:
  the job detaches to that commit first (and fails if `HEAD` isn't it), then compares it with `origin/main`.
- **The state lock** serialises two applies of the same root (the second waits up to 5 minutes).
- **A stale plan is refused:** if the state changed after the plan was made (another apply, a break-glass apply),
  OpenTofu refuses the saved plan and nothing is applied. The job fails (exit code 5) with
  `stale: re-run the workflow (the state changed after the plan; nothing was applied)`.

What you do:

- **Several runs waiting for the same root:** approve the newest and reject the older ones. Approving an older one
  is harmless (it skips as superseded), but rejecting keeps the record clear.
- **A run that waited long:** reject it if anything was applied to that root since its plan, or if you are unsure,
  and start a new run (`mode=apply`, section 3). A waiting run doesn't block others, but its plan goes stale, and
  after 2 days its artifact is gone (6.4).
- **Apps superseded, prod waiting in the same run:** `apply-prod` still runs after approval, with the notice
  `apps was superseded by <short sha>; approve prod after that run has applied apps`. Approve prod only once the
  newer run has applied apps: a shared module change must reach apps first. If in doubt, reject prod; the newer run
  plans prod too when the change touched it.
- **A stale plan:** start a new run for that root (`gh workflow run apply.yml -R "${LODESTAR_REPO}" -f root=<root> -f mode=apply`),
  review its plan and approve it.

## 6. Failures

A failed apply leaves a consistent but partial state: OpenTofu records each resource as it goes. The verify plan
shows what is left. Fix forward with a PR (it goes through the same flow), or start a new run. A rollback is a
revert PR, through the same flow too.

### 6.1 The ci-apply exit codes

`scripts/ci-apply.sh` runs in the step `Init, apply and verify (summary only)`; its exit code is the step's.

| Code | Meaning | What to do |
| --- | --- | --- |
| 0 | applied, and the verify plan reported `No changes` | nothing |
| 1 | a usage error, or invalid JSON in a masked input (`TF_PROD_SERVICES`) | a workflow or secret problem: fix it, then start a new run |
| 4 | nothing ran: no plan (`no plan: re-run the workflow`), a symlinked plan, a malformed or wrong digest, or a plan that isn't encrypted; `tofu` never started | start a new run; a wrong digest or an unencrypted plan twice in a row is a security event: stop and investigate |
| 5 | the apply or the verify plan failed, including a stale plan (`stale: re-run the workflow ...`) and a failed `tofu init` | read the error headlines in the summary; for stale, start a new run; otherwise fix forward |
| 6 | the apply finished, but the verify plan shows changes (`apply left changes`) | the summary lists the addresses still changing; a dry run (section 3) shows them again; fix the code (a perpetual diff) or start a new run |

Only the headline of each error reaches the summary (the text before its first `: `, redacted). For the full
message, reproduce it with a local plan (README, "Break-glass"), never by printing the log in CI.

### 6.2 The "Apply failed in envs/<root>" issue

A failed apply (codes 1, 4, 5 or 6) opens one issue `Apply failed in envs/<root>`, or updates it if it is already open.
Its body is the redacted summary and the run's link. The next run that applies and verifies that root closes it
with `Applied and verified in the latest run: <run url>`. A run that didn't reach the apply (rejected, superseded,
not configured, or a failed download or setup) opens no issue; the PR comment says which. Don't close the issue by
hand while the root is still failing: it is the record that the cloud and `main` differ.

### 6.3 A re-run after a successful apply

Re-running the apply job of a run that already applied does nothing harmful: the artifact was deleted after the
apply, so `Download the encrypted plan` fails, nothing is applied, and the PR comment says
`the apply did not run (configuration, download or setup failed)`. Re-running all jobs of an old run plans that old
commit again and asks for approval again; its apply skips as superseded if `main` has moved on. Neither is needed:
to apply something, merge it or start a new run (section 3).

### 6.4 A missing artifact

The encrypted plan is kept for 2 days. An approval after that, or a re-run as above, fails at
`Download the encrypted plan` with nothing applied. Start a new run with `mode=apply`: a plan that old is likely
stale anyway. If the apply job says `not configured: ... (APPLY_* are secrets of the environment infra-apply-<root>)`,
the environment secrets are missing: set them (rollout step 2d, or 5 for prod), then start a new run.

## 7. Force-unlock (break-glass)

A job that timed out or was cancelled mid-apply can leave the state lock held. Every later plan and apply of that
root then fails with `Error acquiring the state lock`. Unlock it by hand, and only when no run is applying.

🔍 No apply run is in progress:

```bash
source ~/gke-setup.env
unset GH_REPO
gh run list --workflow apply.yml -R "${LODESTAR_REPO}" --status in_progress
```

Expect: no runs listed. If one is listed, wait for it or cancel it first.

🔍 Read the lock id. The CI log never shows it (only error headlines are published), so take it from a local plan
with your own login:

```bash
export PATH="${PWD}/.tools/bin:${PATH}"
tofu -chdir=envs/apps init
tofu -chdir=envs/apps plan
```

Expect: `Error: Error acquiring the state lock`, then a `Lock Info:` block: its `ID:` line is the lock id,
`Operation:` is `OperationTypeApply` (the apply was interrupted) or `OperationTypePlan` (the verify plan was), and
`Who:` names a GitHub runner. A plan that runs instead means the lock is
already free: stop here.

✏️ Release it (it asks for `yes`):

```bash
LOCK_ID="paste-the-ID-line-value-here"
tofu -chdir=envs/apps force-unlock "${LOCK_ID}"
```

Expect: `OpenTofu state has been successfully unlocked!`. Then run a dry run (section 3) to see what the interrupted
apply left, and fix forward. For production use `envs/prod` from the production terminal. Never unlock a lock whose
`Who:` is not a runner unless you know that apply is dead.

## 8. The bootstrap reminder

`bootstrap/` and `bootstrap/prod/` are never applied from CI. A merge that touches `bootstrap/**` plans no env root
for that reason. A merge that touches a module the bootstrap roots call (`modules/gcp-ci-applier/`, its
`roles/*.json` included, `modules/gcp-ci-planner/`, `modules/gcp-state-backend/`, `modules/gcp-gke-connect-role/`)
plans the env roots (`No changes` there) but changes bootstrap. In both cases the run's summary and the merged PR get
`bootstrap changed: apply by hand (docs/operations/ci-applies.md)`, so the change can't sit unapplied silently.

What you do: apply it by hand, with a saved plan you have read, as in [`bootstrap/README.md`](../../bootstrap/README.md)
or [`bootstrap/prod/README.md`](../../bootstrap/prod/README.md):

✏️ (the saved plan changes nothing; the apply does)

```bash
export PATH="${PWD}/.tools/bin:${PATH}"
tofu -chdir=bootstrap init
tofu -chdir=bootstrap plan -out=bootstrap-change.tfplan
```

Expect: a plan with exactly the change the PR meant, and `0 to destroy`. Anything else: stop, and
`rm -f bootstrap/bootstrap-change.tfplan`.

✏️ Applies the reviewed plan.

```bash
tofu -chdir=bootstrap apply bootstrap-change.tfplan
rm -f bootstrap/bootstrap-change.tfplan
tofu -chdir=bootstrap plan
```

Expect: `Apply complete!` with the plan's counts, then `No changes.` For `bootstrap/prod`, the same with
`-chdir=bootstrap/prod`, in the production terminal.

When one change needs both, the bootstrap part goes first, in its own PR: for example a new role on the applier's
allowed list (`modules/gcp-ci-applier/roles/<root>.json`) before the env change that grants it. If they came in one
merge, apply bootstrap by hand before you approve the env run, or the apply fails on a permission.

## 9. The rollout

Run once, in order. Each step has its exact expected `Plan:` line and a stop condition; a stop means: delete the
saved plan, apply nothing, and paste the output. Until step 4 is done, the by-hand apply commands in the other
runbooks stay valid; after it, an env root changes through merge and approval only. Tick each step in the plan
(task L5.9) as you finish it.

### Step 1: merge, with APPLY_ENABLED unset

The Phase 5 pull request merges with `APPLY_ENABLED` unset, so `apply.yml` runs only `Apply disabled`.

🔍 Before merging, read the PR's `Plan envs/apps` summary (the `Plan` workflow). Expect:
`Plan: 0 to add, 0 to change, 0 to destroy, 0 to replace.` and 12 lines `- module.ci_planner.<...>: forget` (the
`removed` block in `envs/apps/main.tf`; nothing is applied yet). Stop if a count isn't 0 or any other address is
listed.

After the merge, the weekly drift run may open "Drift detected in envs/apps" for those 12 forgets; step 2b clears it
(the next drift run closes the issue).

### Step 2: the apps project, by hand

A normal runbook step, not break-glass: each part is its own reviewed plan and apply, in the `apps` terminal. No env
apply may run between 2a and 2b (`APPLY_ENABLED` stays unset).

**2a. `bootstrap/`, the move.** The planner is imported into `bootstrap/` as it is (`bootstrap/imports.tf`). The
bootstrap needs the planner's inputs, copied once from `envs/apps/terraform.tfvars`; `ci_github_owner_id` is the
`github_owner_id` the planner was built with.

✏️ Local files only; nothing is printed.

```bash
source ~/gke-setup.env
unset GH_REPO
export PATH="${PWD}/.tools/bin:${PATH}"
copy_var() {
  grep -q "^${1} " bootstrap/terraform.tfvars || sed -n "s/^${2} *= *\"\(.*\)\"\$/${1} = \"\1\"/p" envs/apps/terraform.tfvars | head -n 1 >> bootstrap/terraform.tfvars
}
copy_var project_number project_number
copy_var billing_account billing_account
copy_var ci_github_repository ci_github_repository
copy_var ci_github_owner_id github_owner_id
copy_var ci_github_repo_id ci_github_repo_id
copy_var ci_sub_claim_prefix ci_sub_claim_prefix
tofu fmt bootstrap/terraform.tfvars
grep -cE '^(project_number|billing_account|ci_github_repository|ci_github_owner_id|ci_github_repo_id|ci_sub_claim_prefix) ' bootstrap/terraform.tfvars
```

Expect: `6`. Fewer: a key is missing in `envs/apps/terraform.tfvars`; add it by hand. `import_ci_planner` must stay
at its default `true` here (`false` would plan creates that conflict with the live planner).

✏️ (writes a saved plan; nothing changes in the cloud)

```bash
tofu -chdir=bootstrap init
tofu -chdir=bootstrap plan -out=ci-move.tfplan
tofu -chdir=bootstrap show -no-color ci-move.tfplan | grep -cE 'will be created|will be destroyed|must be replaced'
tofu -chdir=bootstrap show -no-color ci-move.tfplan | grep -E 'will be updated in-place'
```

Expect: `Plan: 12 to import, 0 to add, 1 to change, 0 to destroy.`, then `0`, then exactly one line,
`# module.ci_planner.google_project_service.cloudbilling will be updated in-place` (it gains
`disable_on_destroy` and `disable_dependent_services`, which the importer leaves unset: state only, no API call).
With the pinned google provider (8.12.0) the importer already reads both, so the plan may instead show
`0 to change` and no in-place line (as it did on 2026-12-05); either is fine.
Stop on any create (any address under `module.ci_planner` created means an import id is wrong), any other change, or
any destroy.

✏️ State only.

```bash
tofu -chdir=bootstrap apply ci-move.tfplan
rm -f bootstrap/ci-move.tfplan
tofu -chdir=bootstrap plan
```

Expect: `Apply complete! Resources: 12 imported, 0 added, 1 changed, 0 destroyed.` (`0 changed` when the plan showed
`0 to change`), then `No changes.`

**2b. `envs/apps`, the release.** `envs/apps` forgets the planner without destroying it (the `removed` block). Its
three `ci_*` tfvars lines are now bootstrap's; remove them first, or every plan warns about undeclared variables.

✏️ Local files only.

```bash
grep -vE '^(ci_github_repository|ci_github_repo_id|ci_sub_claim_prefix) ' envs/apps/terraform.tfvars > envs/apps/terraform.tfvars.new
mv envs/apps/terraform.tfvars.new envs/apps/terraform.tfvars
grep -c '^ci_' envs/apps/terraform.tfvars
```

Expect: `0`.

✏️ (writes a saved plan; nothing changes in the cloud)

```bash
tofu -chdir=envs/apps init
tofu -chdir=envs/apps plan -out=ci-release.tfplan
tofu -chdir=envs/apps show -no-color ci-release.tfplan | grep -c 'will be removed from the OpenTofu state but will not be destroyed'
tofu -chdir=envs/apps show -no-color ci-release.tfplan | grep -cE 'will be (created|destroyed|updated in-place)|must be replaced'
```

Expect: `Plan: 0 to add, 0 to change, 0 to destroy, 12 to forget.`, then `12`, then `0`. Stop on any destroy, or on
any address outside `module.ci_planner`.

✏️ State only.

```bash
tofu -chdir=envs/apps apply ci-release.tfplan
rm -f envs/apps/ci-release.tfplan
tofu -chdir=envs/apps plan
```

Expect: `Apply complete! Resources: 0 added, 0 changed, 0 destroyed, 12 forgotten.`, then `No changes.`

Removed secrets: `TF_CI_GITHUB_REPOSITORY`, `TF_CI_GITHUB_REPO_ID`, `TF_CI_SUB_CLAIM_PREFIX`, `TF_PROD_CI_GITHUB_REPOSITORY`, `TF_PROD_CI_GITHUB_OWNER_ID`, `TF_PROD_CI_GITHUB_REPO_ID` and `TF_PROD_CI_SUB_CLAIM_PREFIX` are no longer read by any gate or root. The three `TF_CI_*` still mask the planner's addresses (`REDACT_CI_*` in the apps jobs) while `envs/apps` state holds them; delete them after rollout step 2b, once no state address holds the prefix (`gh secret delete <name> -R "${LODESTAR_REPO}"`).

**2c. `bootstrap/`, the new parts.** The applier (its own pool `github-infra-apply`, the service account
`tofu-applier`, and its conditioned grants) and the planner's provider condition extended to admit `apply.yml` on
`main`. If either flag is already in `bootstrap/terraform.tfvars` as `false`, set it to `true` by hand first: the
block below only appends a missing key.

🔍 The applier's KMS condition is filled from bootstrap's `region`, while the GKE key ring is built in `TF_REGION`
(the variable `apply.yml` passes to `envs/apps`). They must be the same; no value is printed:

```bash
unset GH_REPO
b_region="$(sed -n 's/^region *= *"\(.*\)"$/\1/p' bootstrap/terraform.tfvars | head -n 1)"
[ -n "${b_region}" ] || b_region="$(sed -n '/^variable "region"/,/^}/s/^ *default *= *"\(.*\)"$/\1/p' bootstrap/variables.tf)"
e_region="$(gh variable get TF_REGION -R "${LODESTAR_REPO}")"
if [ -n "${b_region}" ] && [ "${b_region}" = "${e_region}" ]; then printf 'region: same\n'; else printf 'region: DIFFERENT\n'; fi
unset b_region e_region
```

Expect: `region: same`. `region: DIFFERENT` (or an error from `gh`): stop. Set `region` in
`bootstrap/terraform.tfvars` to the region `envs/apps` is built in, then run the check again.

✏️ Local file, then a saved plan.

```bash
grep -q '^enable_applier ' bootstrap/terraform.tfvars || printf 'enable_applier = true\n' >> bootstrap/terraform.tfvars
grep -q '^planner_admits_apply ' bootstrap/terraform.tfvars || printf 'planner_admits_apply = true\n' >> bootstrap/terraform.tfvars
tofu fmt bootstrap/terraform.tfvars
tofu -chdir=bootstrap plan -out=ci-applier.tfplan
tofu -chdir=bootstrap show -no-color ci-applier.tfplan | grep -E 'will be created' | grep -vc 'module.applier\[0\]'
tofu -chdir=bootstrap show -no-color ci-applier.tfplan | grep -E 'will be (updated in-place|destroyed)|must be replaced'
```

Expect: `Plan: 16 to add, 1 to change, 0 to destroy.`, then `0` (every create is under `module.applier[0]`: the pool,
the provider, the service account, 1 Workload Identity binding, 3 project roles, 6 conditioned IAM-admin roles, the
state bucket grant, the state key grant and 1 billing role), then exactly one line,
`# module.ci_planner.google_iam_workload_identity_pool_provider.ci will be updated in-place`. Stop on anything else.

🔍 Lint each applier condition in the saved plan with Google's linter, `gcloud alpha iam policies lint-condition`
([Lint conditions in allow policies](https://cloud.google.com/iam/docs/linting-policies); it needs the `alpha`
component: `gcloud components install alpha`). Only the resource address and the number of findings are printed,
never the condition:

```bash
PJ="$(mktemp)"
C="$(mktemp)"
tofu -chdir=bootstrap show -json ci-applier.tfplan > "${PJ}"
jq -r '.resource_changes[] | select(.address | startswith("module.applier[0].")) | select((.change.after.condition // []) | length > 0) | .address' "${PJ}" | while IFS= read -r addr; do
  jq --arg a "${addr}" '.resource_changes[] | select(.address == $a) | .change.after.condition[0] | {title, description, expression}' "${PJ}" > "${C}"
  n="$(gcloud alpha iam policies lint-condition --condition-from-file="${C}" --format=json 2>/dev/null | jq '[.lintResults[]? | select(.severity == "ERROR" or .severity == "WARNING")] | length')"
  printf '%s: %s\n' "${addr}" "${n:-lint failed}"
done
rm -f "${PJ}" "${C}"
```

Expect: 6 lines, one per `module.applier[0].google_project_iam_member.applier_iam_admin["roles/..."]`, each ending
in `: 0`. Stop on any other count or `lint failed`: `rm -f bootstrap/ci-applier.tfplan`, and lint that condition
by hand without `2>/dev/null` (its output names the failing check, `validationUnitName`, but also echoes the
expression, which holds the project ID: don't paste it anywhere public).

✏️ Creates the applier and changes the planner's condition.

```bash
tofu -chdir=bootstrap apply ci-applier.tfplan
rm -f bootstrap/ci-applier.tfplan
tofu -chdir=bootstrap plan
```

Expect: `Apply complete! Resources: 16 added, 1 changed, 0 destroyed.`, then `No changes.` A `SERVICE_DISABLED` or a
permission error right after: wait 2 to 3 minutes, plan into a new file and apply that.

**2d. The environments and their secrets.** `scripts/github-settings.sh` creates `infra-apply-apps` and
`infra-apply-prod` (you as the required reviewer, self-review allowed, administrators can't bypass the rules
(`can_admins_bypass: false`), `main` only, a 5-minute wait on prod). Dry run
first (ops 13.4 has the full settings flow); it changes nothing:

🔍

```bash
unset GH_REPO
bash scripts/github-settings.sh
```

Expect: `DRY-RUN PUT /repos/<owner>/<repo>/environments/infra-apply-apps` and `.../infra-apply-prod` with their JSON
bodies, then the `gh secret set` lines to run by hand. The same run also shows the ruleset and repository
settings it keeps as they are. `the repository owner is an organization: set a team reviewer
by hand` means `--apply` will stop: create both environments in the browser instead (Settings, Environments: a team
as required reviewer, "Allow administrators to bypass" off, deployment branches `main` only, a 5-minute wait timer
on `infra-apply-prod`).

✏️

```bash
unset GH_REPO
bash scripts/github-settings.sh --apply
```

Expect: `APPLY PUT .../environments/infra-apply-apps`, `APPLY PUT .../environments/infra-apply-prod`, a `POST` of
the `main` branch policy for each on the first run, and `# done (apply)`.

🔐 The applier's two outputs go into the environment's secrets without being printed:

```bash
unset GH_REPO
printf '%s' "$(tofu -chdir=bootstrap output -raw applier_workload_identity_provider)" | gh secret set APPLY_WIF_PROVIDER --env infra-apply-apps -R "${LODESTAR_REPO}"
printf '%s' "$(tofu -chdir=bootstrap output -raw applier_service_account)" | gh secret set APPLY_SA --env infra-apply-apps -R "${LODESTAR_REPO}"
gh secret list --env infra-apply-apps -R "${LODESTAR_REPO}" | cut -f1
```

Expect: two `Set Actions secret` lines, then `APPLY_SA` and `APPLY_WIF_PROVIDER`. An error from `tofu output`
(the output is null) means 2c wasn't applied: apply it, then run the block again.

### Step 3: the dry run

✏️ Sets the variable, then starts a read-only run.

```bash
unset GH_REPO
gh variable set APPLY_ENABLED --body plan -R "${LODESTAR_REPO}"
gh workflow run apply.yml -R "${LODESTAR_REPO}" -f root=apps -f mode=plan
sleep 10
gh run watch "$(gh run list --workflow apply.yml -R "${LODESTAR_REPO}" --limit 1 --json databaseId --jq '.[0].databaseId')" -R "${LODESTAR_REPO}"
```

Expect: the job `Plan envs/apps` succeeds, its summary says `Mode: plan; APPLY_ENABLED: plan.`,
`Plan: 0 to add, 0 to change, 0 to destroy, 0 to replace.` and `No changes.`, and no approval is requested. Stop on
any change (something is pending in `envs/apps`: find out why before going on). A login error
(`The given credential is rejected by the attribute condition` or `getAccessToken denied`) means 2c's condition
hasn't propagated or wasn't applied: wait a few minutes and run again.

🔍 The run's log is public: count every identifier in it, this repository's own IDs from `bootstrap/terraform.tfvars`
included (the values are never printed), and check that neither tfvars file is tracked by Git.

```bash
LOG="$(mktemp)"
gh run view "$(gh run list --workflow apply.yml -R "${LODESTAR_REPO}" --limit 1 --json databaseId --jq '.[0].databaseId')" --log -R "${LODESTAR_REPO}" > "${LOG}"
scan() {
  value="$(sed -n "s/^${2} *= *\"\(.*\)\"\$/\1/p" "${1}" | head -n 1)"
  [ -n "${value}" ] && printf '%s %s: %s\n' "${1}" "${2}" "$(grep -cF -- "${value}" "${LOG}")"
}
for key in project_id project_number billing_account budget_id state_bucket state_kms_key_id github_owner_id github_repo_id; do
  scan envs/apps/terraform.tfvars "${key}"
done
for key in ci_github_owner_id ci_github_repo_id ci_sub_claim_prefix; do
  scan bootstrap/terraform.tfvars "${key}"
done
rm -f "${LOG}"
git ls-files bootstrap/terraform.tfvars envs/apps/terraform.tfvars | wc -l
```

Expect: `0` for every key, then `0` tracked tfvars files. Any other count in the log is a leak: delete the run
(`gh run delete`), and stop. A tracked tfvars file must never be committed: remove it from the index
(`git rm --cached <file>`) before anything is pushed.

### Step 4: the first real run

✏️ Switch the full flow on:

```bash
unset GH_REPO
gh variable set APPLY_ENABLED --body true -R "${LODESTAR_REPO}"
```

Expect: `Updated variable APPLY_ENABLED`. Then open a PR with a small, harmless change to `envs/apps` or a module it
uses: one resource changed in place, for example a description or a label. Its PR plan must read
`Plan: 0 to add, 1 to change, 0 to destroy, 0 to replace.` and name that one resource. Merge it.

Expect, in the `Apply` run of the merge: the job `Plan envs/apps` with the same `Plan:` line and a
`Plan digest (SHA-256)`, the PR comment `### envs/apps: plan, waiting for approval`, then (after your approval,
section 2) `Apply: 0 added, 1 changed, 0 destroyed.` and `Verify: No changes.`, and the PR comment
`### envs/apps: applied and verified`. Stop (reject the run) if the plan differs from the PR's. Run the log scan of
step 3 on this run too. From now on, every change to `envs/apps` goes through merge and approval.

### Step 5: production

When production is built ([production runbook](../production-runbook.md)): the same steps, on `bootstrap/prod` and
`infra-apply-prod`. Production is new, so nothing is imported or released: `bootstrap/prod` creates its planner and
its applier from the start.

**Prerequisite:** the owner follow-up 1 of section 10, a detection control for the CI identities' IAM, has landed
before production gets an applier. Don't start step 5 without it.

1. **`bootstrap/prod`** (production runbook step 2.1, with `enable_applier` and `planner_admits_apply` already `true`
   in its tfvars): first the region check of step 2c, in the production terminal, with `bootstrap/prod` in place of
   `bootstrap` and `TF_PROD_REGION` in place of `TF_REGION` (expect `region: same`; stop otherwise). Then
   `Plan: 41 to add, 0 to change, 0 to destroy.`, all creates (computed from the config, not yet observed in a real plan; if your plan differs, stop and compare the resource list with `tofu state list`/the plan's resource addresses). Stop on anything else.
   Before the apply, lint its applier conditions as in step 2c (`-chdir=bootstrap/prod`, the saved plan's name);
   expect 6 lines, each ending in `: 0`, and stop otherwise.
2. **`envs/prod`**, the first build, by hand (production runbook step 3): `Plan: N to add, 0 to change, 0 to destroy.`
   with N from its step 3.3 (N = 23 + 12 * S + K, computed from the config, not yet observed in a real plan; if your plan differs, stop and compare the resource list with `tofu state list`/the plan's resource addresses), then `No changes.` Stop on any destroy or replace.
3. **The secrets:** the planner's `TF_PROD_*` secrets (production runbook step 4), and the applier's, in the
   production terminal:

🔐

```bash
unset GH_REPO
printf '%s' "$(tofu -chdir=bootstrap/prod output -raw applier_workload_identity_provider)" | gh secret set APPLY_WIF_PROVIDER --env infra-apply-prod -R "${LODESTAR_REPO}"
printf '%s' "$(tofu -chdir=bootstrap/prod output -raw applier_service_account)" | gh secret set APPLY_SA --env infra-apply-prod -R "${LODESTAR_REPO}"
gh secret list --env infra-apply-prod -R "${LODESTAR_REPO}" | cut -f1
```

Expect: `APPLY_SA` and `APPLY_WIF_PROVIDER`. Set them in the same sitting as the `TF_PROD_*` secrets: with
`APPLY_ENABLED=true`, the next merge that touches prod waits for approval and needs them.

4. **The dry run:** `gh workflow run apply.yml -R "${LODESTAR_REPO}" -f root=prod -f mode=plan`. Expect the job
   `Plan envs/prod` with `Plan: 0 to add, 0 to change, 0 to destroy, 0 to replace.` and `No changes.` Stop on any
   change. Scan its log as in production runbook step 4 (with `apply.yml` in place of `drift.yml`).
5. **The first real run:** a harmless change to `envs/prod`, as in step 4: its plan
   `Plan: 0 to add, 1 to change, 0 to destroy, 0 to replace.`; after the approval the 5-minute timer runs, then
   `Apply: 0 added, 1 changed, 0 destroyed.` and `Verify: No changes.`

## 10. Risks not enforced by IAM, and the owner follow-ups

The applier holds no Owner or Editor, and its IAM-admin roles can grant only the roots' own roles
(`modifiedGrantsByRole`, one allowed list per binding). It can't reach the state backend except through its two
state grants. Some reach can't be limited by IAM at all; [ci-applier-roles.md, "Not enforced by
IAM"](ci-applier-roles.md#not-enforced-by-iam) lists each item with its source. In short:

- service-account-level IAM, and the CI pools and providers (an IAM-admin role can grant `workloadIdentityUser` on
  any service account, `tofu-planner` and `tofu-applier` included);
- Service Usage (disabling an API) and Billing (every budget on the account);
- audit config, IAM policies, custom roles and Principal Access Boundary bindings;
- an unconditioned project-wide `secretAccessor` grant;
- Autokey key handles, and the KMS location-name format (it fails closed).

What still controls them, per item (the guards of section 3):

| Risk | Guard that fires | Otherwise |
| --- | --- | --- |
| service-account IAM and service-account keys | `privileged-iam` | |
| the CI pools and providers, and everything under `gcp-github-wif` | `identity` | |
| a service account itself (create, change) | none | the approval and the audit logs |
| `iam.serviceAccountUser`: a node pool (or another resource) running as any service account, `tofu-applier` included | none | the approval and the audit logs |
| disabling an API | `destroy` (it deletes a `google_project_service`) | |
| enabling an API | none | the approval and the audit logs |
| billing-account IAM | `privileged-iam` | |
| budgets | none | the approval and the audit logs |
| audit config, IAM policies, custom roles, Principal Access Boundary | `privileged-iam` | |
| an unconditioned project-level `secretAccessor` grant | `privileged-iam` | |
| Autokey key handles | none | the approval and the audit logs |
| the KMS location-name format | none | it fails closed: only `keyRings.create` is blocked |

So the approval and the audit logs are the only control for the rows without a guard. So: read every guard hit before you pass an
`allow_*` input, and never pass one on a run whose plan you haven't read.

Also outside IAM: anyone with write access to this repository can change the workflow or the scripts in a PR, and
the planner then runs that code (read-only) on the PR. The applier only runs `apply.yml` from `main`, behind your
approval, and `main` takes reviewed PRs only.

**Owner follow-ups** (open):

1. **A detection control for the CI identities' IAM** (a prerequisite of rollout step 5): for example a scheduled, read-only check that `bootstrap/` and
   `bootstrap/prod/` plan `No changes`, so a grant made outside the code is noticed.
2. **Per-secret grants** (`google_secret_manager_secret_iam_member`) instead of the project-level, conditioned
   `roles/secretmanager.secretAccessor` grants, so a compromised applier can't widen them unnoticed.
