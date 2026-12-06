# Operations: moving the repositories into the GitHub organization

Part of the [operations runbook](README.md). The CI logins no longer depend on a repository's name: their IAM members
are keyed on the repository ID and the workflow pin accepts any owner and name. This page is the owner's procedure for
a move: it was run for this repository to the organization `lodestar-platform`, renamed `infra`.

**The transition was removed after the December 2026 move.** The temporary second owner ID (`github_transfer_owner_id`
and its secret `TF_GITHUB_TRANSFER_OWNER_ID`), the subject members, the `sub_claim_prefix` inputs and the
repository-name inputs no longer exist; the conditions accept the owner ID alone. A future transfer to a new owner needs
the transition back, temporarily. Restore its inputs, members and workflow lines from the parent of the commit that
removed them (the commit titled `refactor(identity): remove the owner-transfer transition`: find it with
`git log --format=%H -n 1 --grep='remove the owner-transfer transition'`, then read `git show <hash>` and apply the
reverse on a branch, for example with `git revert --no-commit <hash>`), merge that, run the procedure below, and remove
the transition again afterwards. The steps below describe the procedure with the transition restored. The reasons are in the plan, phase 6
([`docs/plans/2026-11-20-lodestar-infra-plan.md`](../plans/2026-11-20-lodestar-infra-plan.md)).

Conventions, as in [ci-applies.md](ci-applies.md): 🔍 read-only, ✏️ changes something, every block is followed by an
`Expect` line, and commands are written for zsh (braced variables, `printf`, no comments in blocks). Run them from this
repository's root, in the terminal that loads `~/gke-setup.env` (`LODESTAR_REPO`). `gh` must not see the template's
`GH_REPO`, so each block that calls `gh` unsets it or passes `-R`. Nothing is destroyed at any step: a destroy in any
plan is a stop.

## 0. Preconditions

- L5.9 steps 2a to 2c and L4.8's acceptance are applied ([ci-applies.md, section 9](ci-applies.md#9-the-rollout)).
- The change that restores these inputs and members is merged to `main`, and only after L5.9 steps 2a to 2c are applied (a
  merge gate; check it below). If it was merged first, run 2a to 2c from the last commit before the merge
  (`git switch --detach <that commit>`, then `git switch main` again), where their expected counts hold. Run 2d and
  everything here from `main`.
- Until your approved applies of step 2, the merge's own push run of `apply.yml` ends red on the `identity` and
  `privileged-iam` guards for `envs/apps` (and `envs/prod` when built), and `drift.yml` reports changes. Both are
  expected: the code is ahead of the live identities.
- `APPLY_ENABLED` is as you left it, and the two values decide how `envs/apps` and `envs/prod` are applied below. With
  `true`, by the CI dispatches of 2c, 2d and 8b (a normal approved apply). With `plan` or unset, `apply.yml` uploads no
  plan to approve, so apply those roots locally, the way 2a does `bootstrap/` (the local block is in 2c). The note above
  about the red push run applies with `true` or `plan`.
- Run everything from this repository's root with the pinned tools first on the path, so `tofu` is the pinned version:

```bash
export PATH="${PWD}/.tools/bin:${PATH}"
tofu version | head -n 1
```

Expect: the pinned OpenTofu version (as in [ci-applies.md](ci-applies.md)).

🔍 The restored transition is in the checkout:

```bash
grep -c 'github_transfer_owner_id' bootstrap/variables.tf envs/apps/variables.tf envs/prod/variables.tf
```

Expect: three lines, each ending in a number above `0`.

🔍 The merge gate, from the states: the applier is in bootstrap's state and the planner has left `envs/apps`'s:

```bash
tofu -chdir=bootstrap init
tofu -chdir=bootstrap state list | grep -c '^module\.applier\[0\]'
tofu -chdir=envs/apps init
tofu -chdir=envs/apps state list | grep -c '^module\.ci_planner'
```

Expect: a number above `0`, then `0`. Anything else: L5.9 2a to 2c is not done; stop.

## 1. The organization's ID

The ID goes into each root's untracked tfvars and into the repository secret `TF_GITHUB_TRANSFER_OWNER_ID`. It never goes
into git.

🔍 Read the ID (a public number):

```bash
unset GH_REPO
ORG="lodestar-platform"
ORG_ID="$(gh api "orgs/${ORG}" --jq .id)"
printf '%s\n' "${ORG_ID}"
```

Expect: one number.

✏️ Local files and one secret. `bootstrap/prod` and `envs/prod` only when production is built:

```bash
grep -q '^ci_github_transfer_owner_id ' bootstrap/terraform.tfvars || printf '\nci_github_transfer_owner_id = "%s"\n' "${ORG_ID}" >> bootstrap/terraform.tfvars
[[ -f bootstrap/prod/terraform.tfvars ]] && { grep -q '^ci_github_transfer_owner_id ' bootstrap/prod/terraform.tfvars || printf '\nci_github_transfer_owner_id = "%s"\n' "${ORG_ID}" >> bootstrap/prod/terraform.tfvars; }
grep -q '^github_transfer_owner_id ' envs/apps/terraform.tfvars || printf '\ngithub_transfer_owner_id = "%s"\n' "${ORG_ID}" >> envs/apps/terraform.tfvars
printf '%s' "${ORG_ID}" | gh secret set TF_GITHUB_TRANSFER_OWNER_ID -R "${LODESTAR_REPO}"
gh secret list -R "${LODESTAR_REPO}" | cut -f1 | grep -c '^TF_GITHUB_TRANSFER_OWNER_ID$'
```

Expect: `1`.

The apps secret `TF_GITHUB_REPOSITORY` and its tfvars line `github_repository` are not read any more (the transition
that is restored here does not bring the repository-name input back). Remove the tfvars line of `envs/apps` if it is
still there, or every plan warns about an undeclared variable:

✏️ Local file:

```bash
grep -v '^github_repository ' envs/apps/terraform.tfvars > envs/apps/terraform.tfvars.new
mv envs/apps/terraform.tfvars.new envs/apps/terraform.tfvars
grep -c '^github_repository ' envs/apps/terraform.tfvars
```

Expect: `0`.

For `envs/prod`, each entry of `services` gets an optional field `github_transfer_owner_id` (default empty). Add it to
every service entry of `envs/prod/terraform.tfvars` with an editor, set to the same organization ID, then re-set the
`TF_PROD_SERVICES` secret with the command of the [CI identity runbook](../ci-identity-runbook.md) that sets it
(`jsonencode(var.services)` through `jq -c` into `gh secret set`). The field is an optional string: empty or digits.

🔍 The field reached the secret's source:

```bash
printf 'jsonencode(var.services)' | tofu -chdir=envs/prod console | jq -r . | jq -r 'to_entries[] | .key + " " + (.value.github_transfer_owner_id | length | tostring)'
```

Expect: one line per service, each ending in a number above `0`.

## 2. The applies, before the transfer

Order: `bootstrap/`, `bootstrap/prod/` (only when production is built), `envs/apps`, `envs/prod` (when built). Every root
shows only **in-place provider updates** and **added members**. The counts, derived from the code:

| Root | Changes (in place) | Adds | Plan line |
| --- | --- | --- | --- |
| `bootstrap/` | the planner's provider, and the applier's provider when `enable_applier` is `true` | the planner's member, and the applier's | `Plan: 2 to add, 2 to change, 0 to destroy.` (applier on; `1` and `1` with it off) |
| `bootstrap/prod/` | the same | the same | `Plan: 2 to add, 2 to change, 0 to destroy.` (applier on) |
| `envs/apps` | the main provider and the two drift providers (dev, qa) | one member per environment (dev, qa, production) and one per drift environment (dev, qa) | `Plan: 5 to add, 3 to change, 0 to destroy.` |
| `envs/prod` | per service: the main provider and the drift provider | per service: the production member and the drift member | `Plan: 2 * S to add, 2 * S to change, 0 to destroy.` with S services (4 and 4 for two) |

Any destroy, any replace, or any count other than the table's is a stop: do not apply, and compare the resource list
with the plan.

This first apply is also the first real check that Google accepts `+` and `startsWith` in an attribute condition. If the
API refuses the update, the apply fails, the old condition stays and nothing breaks. Stop and use the fallback in the
plan's phase 6 decisions: map `attribute.workflow_home` with the same `startsWith` and check it in the condition.

**2a. `bootstrap/`, by hand.**

✏️ (writes a saved plan; nothing changes in the cloud)

```bash
tofu -chdir=bootstrap init
tofu -chdir=bootstrap plan -out=moving.tfplan
tofu -chdir=bootstrap show -no-color moving.tfplan | grep -cE 'will be (destroyed|replaced)|must be replaced'
tofu -chdir=bootstrap show -no-color moving.tfplan | grep -E 'will be (created|updated in-place)' | sed -E 's/^ *# //'
```

Expect: `Plan: 2 to add, 2 to change, 0 to destroy.`, then `0`, then four lines: the applier's and the planner's `wif_by_id`
members `will be created`, and the two providers `will be updated in-place`.

✏️ The apply:

```bash
tofu -chdir=bootstrap apply moving.tfplan
rm -f bootstrap/moving.tfplan
tofu -chdir=bootstrap plan -detailed-exitcode
```

Expect: `Apply complete! Resources: 2 added, 2 changed, 0 destroyed.`, then `No changes.` (exit code `0`).

🔍 **Check:** every later CI step depends on the planner's new condition, so dispatch `drift.yml` now:

```bash
unset GH_REPO
gh workflow run drift.yml -R "${LODESTAR_REPO}"
sleep 20
RUN_ID="$(gh run list --workflow drift.yml -R "${LODESTAR_REPO}" --limit 1 --json databaseId --jq '.[0].databaseId')"
gh run watch "${RUN_ID}" -R "${LODESTAR_REPO}" --exit-status
```

Expect: the login step passes (the run may report drift in `envs/apps` until 2c; that is not a login failure). A login
failure is a stop.

**2b. `bootstrap/prod/`, by hand,** when production is built: the same blocks with `-chdir=bootstrap/prod` and
`rm -f bootstrap/prod/moving.tfplan`; the same expect lines.

**2c. `envs/apps`, by CI.** Its secrets were set in step 1. Every change here is under `gcp-github-wif`, so the plan
trips the `identity` and `privileged-iam` guards ([ci-applies.md, section 3](ci-applies.md#3-dry-runs-and-the-allow-inputs)).
The dry run is therefore expected to end red, listing those hits and nothing else; read them, then dispatch the real run
with both inputs. Without them a `mode=apply` run uploads no plan.

✏️

```bash
unset GH_REPO
gh workflow run apply.yml -R "${LODESTAR_REPO}" -f root=apps -f mode=plan
gh workflow run apply.yml -R "${LODESTAR_REPO}" -f root=apps -f mode=apply -f allow_identity_change=true -f allow_privileged_iam=true
```

With `APPLY_ENABLED` at `plan` or unset, skip the second dispatch and apply by hand, as in 2a (the same `rm -f` after):

```bash
tofu -chdir=envs/apps init
tofu -chdir=envs/apps plan -out=moving.tfplan
tofu -chdir=envs/apps apply moving.tfplan
rm -f envs/apps/moving.tfplan
```

Expect: `Plan: 5 to add, 3 to change, 0 to destroy.`, then `Apply complete! Resources: 5 added, 3 changed, 0 destroyed.`
The expectations below are for the CI path.

Expect: the first run's job `Plan envs/apps` shows `Plan: 5 to add, 3 to change, 0 to destroy.` and red guard hits for
`identity` and `privileged-iam` only (no `destroy`). The second run lists `allow_identity_change` and
`allow_privileged_iam` as used, then waits for your approval as in
[ci-applies.md, section 2](ci-applies.md#2-approving-a-run-and-reading-the-summary); it ends with `Verify: No changes.`

**2d. `envs/prod`, by CI,** when production is built: the same two dispatches with `root=prod`; expect the plan line of
the table, the same guard hits (dry run red), and the approval after the real run. With `APPLY_ENABLED` at `plan` or
unset: the 2c local block with `-chdir=envs/prod`.

🔍 **Check after each:** each root's drift check is quiet (step 3).

## 3. Checks before the transfer

🔍 A `drift.yml` dispatch logs in as the planner:

```bash
unset GH_REPO
gh workflow run drift.yml -R "${LODESTAR_REPO}"
sleep 20
RUN_ID="$(gh run list --workflow drift.yml -R "${LODESTAR_REPO}" --limit 1 --json databaseId --jq '.[0].databaseId')"
gh run watch "${RUN_ID}" -R "${LODESTAR_REPO}" --exit-status
```

Expect: the run ends green; the login step passes. A failure at the login step is a stop.

🔍 A pull request whose plan job logs in: open a pull request that touches a file under `envs/` (a blank line in a
comment), and read the check:

```bash
unset GH_REPO
PR="paste-the-pull-request-number-here"
gh pr checks "${PR}" -R "${LODESTAR_REPO}"
```

Expect: `Plan envs/apps` is `pass`. Close the pull request unmerged.

🔍 For the service repository, its own drift check (the template's `drift.yml`), with its repository in `SERVICE_REPO`:

```bash
unset GH_REPO
SERVICE_REPO="paste-the-service-repository-as-owner-slash-name-here"
gh workflow run drift.yml -R "${SERVICE_REPO}"
sleep 20
RUN_ID="$(gh run list --workflow drift.yml -R "${SERVICE_REPO}" --limit 1 --json databaseId --jq '.[0].databaseId')"
gh run watch "${RUN_ID}" -R "${SERVICE_REPO}" --exit-status
```

Expect: the run ends green.

## 4. The organization's Actions allow-list

After the move, the organization's policy decides which actions run. An action missing from its allow-list fails the
workflow. The external actions this repository uses, by `owner/repo` (and sub-path), as allow-list patterns:

🔍

```bash
grep -h 'uses:' .github/workflows/*.yml | sed -E 's/^[[:space:]-]*uses:[[:space:]]*//; s/[[:space:]]*#.*//; s/@.*//' | grep -v '^\./' | sort -u | sed 's/$/@*/'
```

Expect: these seven lines (re-run the command when a workflow changes):

```text
actions/checkout@*
actions/download-artifact@*
actions/upload-artifact@*
astral-sh/setup-uv@*
github/codeql-action/upload-sarif@*
google-github-actions/auth@*
ossf/scorecard-action@*
```

Open the organization's Settings, Actions, General, and add every missing line to the allowed actions before the
transfer. The service repository's actions are listed the same way from its own workflows.

## 5. A rename test, before the transfer

Until now every login still matched its old subject member, so the step 3 checks pass even if a by-ID mapping or member
is wrong. A rename changes the immutable subject (it carries the repository name), so after it **only the by-ID members
can match**: this step is the real test of `attribute.planner_repo` and `attribute.repo_env`.

🔍 No custom OIDC subject template anywhere (see the notes): neither the organization nor any repository. Run it here and
again after the transfer, for each repository (`SERVICE_REPO` as in step 3):

```bash
unset GH_REPO
ORG="lodestar-platform"
for r in "${LODESTAR_REPO}" "${SERVICE_REPO}"; do gh api "repos/${r}/actions/oidc/customization/sub" --jq .use_default; done
gh api "orgs/${ORG}/actions/oidc/customization/sub" > /dev/null 2>&1 && printf 'org template: SET\n' || printf 'org template: none\n'
```

Expect: `true` for each repository, then `org template: none` (the organization endpoint answers 404). A `false`, or
`org template: SET`: stop, and reset the template to the default.

✏️ In Settings, General, rename the repository to a scratch name (`OWNER` is its current owner's login), then:

```bash
unset GH_REPO
OWNER="paste-the-current-owner-login-here"
SCRATCH_REPO="${OWNER}/scratch-rename-test"
gh workflow run drift.yml -R "${SCRATCH_REPO}"
sleep 20
RUN_ID="$(gh run list --workflow drift.yml -R "${SCRATCH_REPO}" --limit 1 --json databaseId --jq '.[0].databaseId')"
gh run watch "${RUN_ID}" -R "${SCRATCH_REPO}" --exit-status
```

Expect: the run ends green (the planner's login by repository ID).

🔍 A pull request whose plan job logs in, as in step 3, with `SCRATCH_REPO` in place of `LODESTAR_REPO`. Expect: `Plan
envs/apps` is `pass`. If `APPLY_ENABLED` is on by now, also an approved `apply.yml` run, for the applier's by-ID member:
the harmless change of [ci-applies.md, step 4](ci-applies.md#step-4-the-first-real-run), approved as there. Expect: it
ends with `Verify: No changes.`

✏️ Rename the repository back to its name in Settings, General. A login failure above is a stop: do not transfer.

## 6. The transfer

✏️ In the repository's Settings, General, Danger Zone, Transfer: choose the organization `lodestar-platform` and the new
name `infra`. GitHub redirects the old address, and the repository ID does not change.

Then update every local clone:

```bash
git remote set-url origin "git@github.com:lodestar-platform/infra.git"
git remote -v | head -n 1
```

Expect: the new address.

Set `LODESTAR_REPO` in `~/gke-setup.env` to `lodestar-platform/infra`. A service repository (the template first) follows
after infra, with the extra steps of 6a. Until it has moved, its identities (`envs/apps` and its `envs/prod` entry) keep
their owner IDs: step 8b.

### 6a. A service repository: what else its transfer touches

Learned in the template's move (2026-12-05). The same applies to any service repository with a release App, Renovate or
a Pages site. `SERVICE_REPO` is its new `lodestar-platform/<name>`.

- **The rename test of step 5** proves the service's by-ID members only if something in the repository logs in to
  Google: a deploy (`DEPLOY_ENABLED`) or its drift check (`DRIFT_ENABLED`). With both off, as for the template, a rename
  has nothing to test, so skip it. The members get their first real test the day deploys or drift are turned on.
- **Before the transfer,** save the names of its secrets, variables, environments, the `release` environment's secrets
  and its rulesets, and compare them after the transfer (`gh secret list`, `gh variable list`, `gh secret list --env
  release`, and `gh api` for `environments` and `rulesets`, each piped through `diff`). Expect no difference.
- **The release App** belongs to the old account and can be installed only there, so the transfer cuts the repository
  off from it: merge nothing to `main` until it is back. Right after the transfer, ✏️ in the App's settings, Advanced,
  Transfer ownership, move it to `lodestar-platform`, then install it on the organization for this repository only. It
  keeps its App ID, so `RELEASE_APP_ID` stays valid.
- **The transfer empties the App's entry in the `release-tags` ruleset's bypass list,** because the App is not in the
  organization yet. Without it the App cannot create the `v*` tags. Once the App is installed, check:

```bash
unset GH_REPO
SERVICE_REPO="paste-the-service-repository-as-owner-slash-name-here"
APP_SLUG="paste-the-release-app-slug-here"
export APP_ID_NOW="$(gh api "apps/${APP_SLUG}" --jq .id)"
RS="$(gh api "repos/${SERVICE_REPO}/rulesets" --jq '.[] | select(.name == "release-tags") | .id')"
gh api "repos/${SERVICE_REPO}/rulesets/${RS}" --jq '[.bypass_actors[] | select(.actor_type == "Integration") | .actor_id | tostring] | index(env.APP_ID_NOW) != null'
```

Expect: `true`. On `false`, put the App back. This sets the bypass list to the App alone, as the template's repository
settings script does:

```bash
gh api -X PUT "repos/${SERVICE_REPO}/rulesets/${RS}" --input - --jq '[.bypass_actors[] | "\(.actor_type)/\(.bypass_mode)"] | join(",")' <<EOF
{"bypass_actors":[{"actor_id":${APP_ID_NOW},"actor_type":"Integration","bypass_mode":"always"}]}
EOF
unset APP_ID_NOW
```

Expect: `Integration/always`. The check above then prints `true`.

- **Renovate:** ✏️ install the Renovate App on the organization, for selected repositories only. Mend's portal then asks
  the organization to sign up: choose Renovate Only (free), then Scan and Alert (shown afterwards as Interactive). Scan
  Only is silent and opens no pull requests. The portal keeps settings per account, so set any of them again for the
  organization (a GitHub token for the mise manager, for one).
- **Pages:** the project site's address becomes `https://lodestar-platform.github.io/<name>/`, and the old address is not
  redirected. Run the docs workflow by hand (`gh workflow run docs-site.yml -R "${SERVICE_REPO}"`), and set the
  repository's Website field to the new address (`gh repo edit "${SERVICE_REPO}" --homepage <address>`).
- **Badges:** the README's badges name the repository. Change them in a pull request after the transfer. Its merge runs
  `release-please.yml` on `main`, the release App's first test in the organization: expect it green.
- **Runners:** on the Free plan the organization runs at most 20 jobs at a time across all its repositories, so an
  `apply.yml` run can wait for a runner while a service's CI runs.

## 7. Checks after the transfer

🔍 What came along:

```bash
unset GH_REPO
LODESTAR_REPO="lodestar-platform/infra"
gh secret list -R "${LODESTAR_REPO}" | cut -f1
gh variable list -R "${LODESTAR_REPO}" | cut -f1
gh api "repos/${LODESTAR_REPO}/environments" --jq '.environments[].name'
```

Expect: the same secrets (including `TF_GITHUB_TRANSFER_OWNER_ID`), variables and environments (`infra-apply-apps`,
`infra-apply-prod` when built) as before. A missing one: stop and set it again.

🔍 The template check of step 5 again, for each repository, with the new names. Expect: the same output.

🔍 The step 3 checks again, with the new name: the `drift.yml` dispatch and a pull request plan, and the service
repository's drift check. Expect: all green.

🔍 A short rename check: rename the repository to the scratch name, run the `drift.yml` dispatch of step 5 with
`lodestar-platform/scratch-rename-test`, and rename it back. Expect: green.

## 8. The swap

While the old owner's ID is the main owner ID, both owners are admitted. The organization's ID becomes the main one
for each identity only after the repository that identity serves has moved and passed its own checks.

**8a. The bootstrap roots, after infra's step 7 checks.** They serve this repository only. Local applies, no CI.

✏️ The tfvars (`OLD_OWNER` is the login you transferred from):

```bash
unset GH_REPO
OLD_OWNER="paste-the-old-owner-login-here"
ORG_ID="$(gh api orgs/lodestar-platform --jq .id)"
OLD_ID="$(gh api "users/${OLD_OWNER}" --jq .id)"
for f in bootstrap/terraform.tfvars bootstrap/prod/terraform.tfvars; do
  [[ -f "${f}" ]] && sed -i.bak -e "s/^ci_github_owner_id .*/ci_github_owner_id = \"${ORG_ID}\"/" -e "s/^ci_github_transfer_owner_id .*/ci_github_transfer_owner_id = \"${OLD_ID}\"/" "${f}"
  rm -f "${f}.bak"
done
grep -c "^ci_github_owner_id = \"${ORG_ID}\"" bootstrap/terraform.tfvars
```

Expect: `1`. The `ci_sub_claim_prefix` line keeps the old owner until the transition is removed again; the validation accepts a prefix built from
either owner ID. Then plan and apply `bootstrap/` (and `bootstrap/prod/` when built) as in step 2a: each shows only
in-place condition updates (the owner term's two IDs change places), no member change:

| Root | Plan line |
| --- | --- |
| `bootstrap/` | `Plan: 0 to add, 2 to change, 0 to destroy.` (applier on; `1` with it off) |
| `bootstrap/prod/` | `Plan: 0 to add, 2 to change, 0 to destroy.` (applier on) |

Any add, destroy or replace is a stop. Then the step 3 checks once more.

**8b. Each service's identities, after that service's repository has moved.** Repeat per service repository, in this
order. First, before its move, a rename test as in step 5: rename the service repository to a scratch name, run its own
drift check (its `drift.yml` dispatch, which logs in through the drift `repo_env` members) and a deploy login if its
deploys are on (a deploy run that reaches the cluster), then rename it back. A rename leaves only the by-ID members able
to match, so its deploy and drift members are proven before the real move. Then move it (step 6 for that repository),
then its own checks again: its drift check as in step 3, and the deploy login. Only when they pass, swap its identities:

- `envs/apps` (the template): in `envs/apps/terraform.tfvars` set `github_owner_id` to the organization's ID and
  `github_transfer_owner_id` to the old owner's; set the secrets `TF_GITHUB_OWNER_ID` and `TF_GITHUB_TRANSFER_OWNER_ID` to
  the same two values (`gh secret set`, as in step 1). Dispatch `apply.yml` for `root=apps` as in step 2c, with both
  allow inputs. Expect `Plan: 0 to add, 3 to change, 0 to destroy.`
- `envs/prod`: in that service's entry of `envs/prod/terraform.tfvars` swap the two fields, keep its `sub_claim_prefix`
  as is, and re-set `TF_PROD_SERVICES` as in step 1. Dispatch as in step 2d. Expect `Plan: 0 to add, 2 to change, 0 to
  destroy.` per swapped service (`2 * S` when every service is swapped at once).

Any add, destroy or replace is a stop.

The transition is removed only when every repository whose identity lives here has moved and been swapped. Removing it
destroys the subject members and updates the conditions in place to the owner ID alone; its apply prints the old
subjects, which is why the workflows keep masking the secrets that held the old values until the owner deletes them.

## 9. Notes

- Neither the organization nor any repository may set a custom OIDC subject template, a repository-level
  `use_default: false` included. The planner's term (`assertion.sub.matches('^repo:[^:]+:(pull_request|ref:refs/heads/main)$')`)
  assumes GitHub's default or immutable format, `repo:<...>:<context>`. A template changes that format: depending on its
  keys it could refuse every plan, and one with `repo` and `ref` keys gives `repo:o/r:ref:refs/heads/main`, which could
  admit an environment-bound job on main. The check is in steps 5 and 7.
- `TF_GITHUB_REPOSITORY` is not read by any workflow, and `TF_SUB_CLAIM_PREFIX` is read only while the transition is
  restored. After the transition is removed, the owner deletes both secrets and `TF_GITHUB_TRANSFER_OWNER_ID`; nothing
  here deletes a secret.
