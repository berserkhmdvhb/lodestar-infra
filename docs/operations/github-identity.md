# Operations: GitHub identity and Workload Identity Federation

Part of the [operations runbook](README.md). Section numbers are the runbook's original ones, so references such as "section 5.1" keep working; the index maps each to its file.

## 6. GitHub identity and Workload Identity Federation

Run from: anywhere, `gh` logged in (1.3), env file sourced. Goal: GitHub Actions logs in to Google with no
key, and each GitHub environment acts as its own service account.

Concepts: GitHub signs a short-lived **OIDC** token for each workflow run. **Workload Identity Federation**
(WIF) lets Google accept it: a **pool** holds **providers**; a provider trusts GitHub's issuer, maps token
claims to attributes, and has an **attribute condition** that must be true or the login is refused. The token
can then impersonate a service account that has granted `roles/iam.workloadIdentityUser` to the token's
**subject**.

### 6.1 Numeric IDs

An owner or repository name can be renamed or reused; its numeric ID cannot. The condition below pins both.

✏️ (appends to the env file)

```bash
source ~/gke-setup.env

export GH_OWNER_ID="$(gh api "users/${GH_OWNER}" --jq .id)"
printf 'export GH_OWNER_ID="%s"\n' "${GH_OWNER_ID}" >> ~/gke-setup.env
printf '%s\n' "${GH_OWNER_ID}"

export GH_REPO_ID="$(gh api "repos/${GH_REPO}" --jq .id)"
[[ "${GH_REPO_ID}" =~ ^[0-9]+$ ]] || printf 'GH_REPO_ID is empty or not a number: do not continue\n'
printf '%s\n' "${GH_REPO_ID}"
```

Expect: two numbers. Only then save the second:

✏️

```bash
printf 'export GH_REPO_ID="%s"\n' "${GH_REPO_ID}" >> ~/gke-setup.env
```

The guide used `curl https://api.github.com/...` and a `python3` one-liner. That fails for a private repository
and gives an empty ID on a rate limit; `gh api` works for both, so this page uses it. The repository must exist
first.

### 6.2 The immutable OIDC subject prefix

A rename or a transfer changes the subject, so a member written on it stops matching. The by-ID members (keyed on the repository ID, which a rename and a transfer keep) survive both: see [moving-repositories.md](moving-repositories.md).

The owner-transfer transition was removed after the December 2026 move: OpenTofu manages only the by-ID members now, and the
conditions name the owner ID alone. The subject members below are the hand-built ones of the first setup; they are not
managed, so once section 11 has created the by-ID members, remove them. A future transfer to a new owner needs the
transition back temporarily; [moving-repositories.md](moving-repositories.md) says how to restore it.

GitHub repositories created after 2026-07-15 use **immutable subjects** by default, and so do repositories
**renamed or transferred** after that date ([GitHub changelog, 2026-04-23](https://github.blog/changelog/2026-04-23-immutable-subject-claims-for-github-actions-oidc-tokens)). The prefix contains the names, so a rename changes it: read it again and rebind. The token's `sub` claim is
then `repo:<owner>@<owner-id>/<repo>@<repo-id>:environment:<env>`, not `repo:<owner>/<repo>:environment:<env>`.
A binding written in the old form never matches a new repository, and every login fails with
`iam.serviceAccounts.getAccessToken denied` (see the troubleshooting index). Derive the prefix from the API
rather than assembling it by hand:

🔍 ✏️ (read from GitHub; appends to the env file)

```bash
source ~/gke-setup.env
SUB_PREFIX="$(gh api "repos/${GH_REPO}/actions/oidc/customization/sub" --jq .sub_claim_prefix)"
printf '%s\n' "${SUB_PREFIX}"
printf 'export SUB_PREFIX="%s"\n' "${SUB_PREFIX}" >> ~/gke-setup.env
```

Expect: `repo:<owner>@<number>/<repo>@<number>` for a new repository; plain `repo:<owner>/<repo>` for one
created before that date. This guide uses `${SUB_PREFIX}` everywhere a subject is built.

### 6.3 The pool and the provider

The condition admits a token only if the owner ID, the repository ID and the running workflow file all
match: `deploy.yml` or `deploy-ops.yml`, on `main` or a `v*` tag. The regex is a CEL string, so each backslash
is doubled; the final `\$` keeps a literal `$` for the shell.

✏️ Create the pool and the provider.

```bash
source ~/gke-setup.env

CONDITION="assertion.repository_owner_id=='${GH_OWNER_ID}' && assertion.repository_id=='${GH_REPO_ID}' && assertion.job_workflow_ref.matches('^${GH_REPO}/\\\\.github/workflows/(deploy|deploy-ops)\\\\.yml@refs/(heads/main|tags/v.*)\$')"
printf '%s\n' "${CONDITION}"

gcloud iam workload-identity-pools create github \
  --location=global --display-name="GitHub Actions"

gcloud iam workload-identity-pools providers create-oidc github-oidc \
  --location=global --workload-identity-pool=github \
  --display-name="GitHub OIDC" \
  --issuer-uri="https://token.actions.githubusercontent.com" \
  --attribute-mapping="google.subject=assertion.sub,attribute.repository=assertion.repository,attribute.repository_owner_id=assertion.repository_owner_id,attribute.repository_id=assertion.repository_id,attribute.job_workflow_ref=assertion.job_workflow_ref,attribute.ref=assertion.ref" \
  --attribute-condition="${CONDITION}"
```

Why `printf` and not `echo` for the condition: in zsh `echo` turns `\\.` into `\.`, so a correct value looks
wrong. The printed condition must read `...matches('^<owner>/<repo>/\\.github/workflows/(deploy|deploy-ops)\\.yml@refs/(heads/main|tags/v.*)$')`.

The first version of this step (an earlier guide) used only `assertion.repository=='<owner>/<repo>'`. That
admits any workflow in the repository on any branch; the three-part condition is the corrected form.

🔍 Check the stored condition, by eye and by comparison.

```bash
gcloud iam workload-identity-pools providers describe github-oidc \
  --location=global --workload-identity-pool=github \
  --format='value(state,attributeCondition)'

actual="$(gcloud iam workload-identity-pools providers describe github-oidc \
  --location=global --workload-identity-pool=github --format='value(attributeCondition)')"
[[ "${actual}" == "${CONDITION}" ]] && printf 'condition matches\n' || printf 'DIFFERENT: compare by eye\n'
```

Expect: `ACTIVE` followed by the condition, then `condition matches`. (`CONDITION` is only set in the same
terminal as the create step; set it again if you opened a new one.) A deleted pool's name stays reserved for 30
days, so a typo in the pool name is expensive: check it before running the create.

Now managed by OpenTofu in `envs/apps` (module `gcp-github-wif`, imported). Do not change by hand.

### 6.4 The deployer role

The DNS-based endpoint needs the permission `container.clusters.connect`. `roles/container.clusterViewer`
has had it. Check, and fall back to a custom role if Google changes the role. Never give a deployer
`roles/container.developer` or `roles/container.viewer`: through IAM they grant Kubernetes rights in every
namespace and defeat the per-namespace RBAC.

🔍 ✏️ (appends to the env file; the `else` branch creates a custom role)

```bash
if gcloud iam roles describe roles/container.clusterViewer --format='value(includedPermissions)' \
     | tr ';' '\n' | grep -qx container.clusters.connect; then
  export DEPLOYER_CLUSTER_ROLE="roles/container.clusterViewer"
else
  gcloud iam roles create gkeDnsConnect --project="${PROJECT_ID}" --title="GKE DNS endpoint connect" \
    --permissions=container.clusters.get,container.clusters.connect --stage=GA
  export DEPLOYER_CLUSTER_ROLE="projects/${PROJECT_ID}/roles/gkeDnsConnect"
fi
printf 'export DEPLOYER_CLUSTER_ROLE="%s"\n' "${DEPLOYER_CLUSTER_ROLE}" >> ~/gke-setup.env
printf '%s\n' "${DEPLOYER_CLUSTER_ROLE}"
```

Expect: `roles/container.clusterViewer` (what the owner got) or the custom role. Rerunning the custom-role
create after it exists fails with "already exists"; skip it then.

### 6.5 One deployer service account per environment

A job of environment `dev` must never act as the production deployer, so each environment gets its own
service account, and only the subject that contains that environment's name may impersonate it. No key is
ever created for any of them.

✏️ Create the three accounts, the impersonation bindings and the cluster-connect grants. `${SUB_PREFIX}` is
from 6.2, and every variable before a colon is braced (zsh).

```bash
source ~/gke-setup.env
for env in dev qa production; do
  sa="gh-deployer-${env}"
  gcloud iam service-accounts create "${sa}" --display-name="GitHub Actions deployer (${env})"

  gcloud iam service-accounts add-iam-policy-binding "${sa}@${PROJECT_ID}.iam.gserviceaccount.com" \
    --role="roles/iam.workloadIdentityUser" \
    --member="principal://iam.googleapis.com/projects/${PROJECT_NUMBER}/locations/global/workloadIdentityPools/github/subject/${SUB_PREFIX}:environment:${env}" \
    --format=none

  gcloud projects add-iam-policy-binding "${PROJECT_ID}" --condition=None \
    --member="serviceAccount:${sa}@${PROJECT_ID}.iam.gserviceaccount.com" --role="${DEPLOYER_CLUSTER_ROLE}" \
    --format=none
done
```

The guide wrote the member as `.../subject/repo:$GH_REPO:environment:$env`. That had two problems, both found
only when the first CI check failed: in zsh `$GH_REPO:e` is a modifier, so the member became
`.../subject/repo:nvironment:<env>`; and for a repository with immutable subjects, even the correctly expanded
form never matches. See 6.7 for repairing bindings made that way.

🔍 Before the cluster bootstrap, each deployer can do nothing in the cluster (needs your admin kubeconfig).

```bash
for env in dev qa production; do
  printf '%s: %s\n' "${env}" "$(kubectl auth can-i create deployments --namespace default --as="gh-deployer-${env}@${PROJECT_ID}.iam.gserviceaccount.com")"
done
```

Expect: `no` three times. Deploy rights are Kubernetes RBAC, delivered by the bootstrap in section 7.

Now managed by OpenTofu in `envs/apps` (module `gcp-github-wif`, imported: the three accounts, the three
impersonation members, the three cluster-viewer grants). Do not change by hand.

### 6.6 IAM propagation wait

A new or changed IAM binding is not effective everywhere at once. After changing a `workloadIdentityUser`
binding, wait up to about 7 minutes before rerunning a failed job. In the owner's run, a rerun at 1 to 2
minutes was still denied and one at about 5 minutes passed. A denial right after a change is not proof the
change is wrong.

### 6.7 Repair bindings made the old way (the rebind fix)

If the first CI check fails with `getAccessToken denied` (14), list what each deployer has:

🔍

```bash
for env in dev qa production; do
  printf '%s: %s\n' "${env}" "$(gcloud iam service-accounts get-iam-policy "gh-deployer-${env}@${PROJECT_ID}.iam.gserviceaccount.com" \
    --format='value(bindings.members)')"
done
```

Expect, once correct: each line ends with `/subject/<SUB_PREFIX>:environment:<env>` for its own `<env>`, and has
no other member. Three wrong members can show up:

- the classic `.../subject/repo:<owner>/<repo>:environment:<env>` (right for an old repository, wrong for one with
  immutable subjects);
- the zsh-mangled `.../subject/repo:nvironment:<env>` (the guide's command run in zsh);
- the second mangled form `.../subject/nvironment:<env>` (a repair run in zsh without braces).

How it went on 2026-11-27, which explains the two mangled forms. The guide's command, run in zsh, created
`.../subject/repo:nvironment:<env>`. The first repair, still unbraced, added `${POOL}/${SUB_PREFIX}:environment:${env}`;
since `${SUB_PREFIX}:e` is empty here (there is no dot), zsh turned it into `.../subject/nvironment:<env>`.
That repair's remove used `repo:$GH_REPO:environment:$env`, which expands to `repo:nvironment:<env>`, so it did
remove the first mangled member (it matched only because it expanded the same way). The second repair used
braces, added the correct member and removed `${POOL}/nvironment:${env}`, the member the first repair had added.
After that, each deployer showed exactly one member: its own environment's immutable subject. The live setup is
clean.

Add the correct member, then remove each wrong member the listing showed, one line per form. A `remove` fails
with "not found" for a member that is not there, so run a remove line only if the listing shows that member.
`printf '%s\n'` shows the prefix for you to check first.

✏️ Add the correct binding.

```bash
source ~/gke-setup.env
POOL="principal://iam.googleapis.com/projects/${PROJECT_NUMBER}/locations/global/workloadIdentityPools/github/subject"
printf '%s\n' "${SUB_PREFIX}"

for env in dev qa production; do
  sa="gh-deployer-${env}@${PROJECT_ID}.iam.gserviceaccount.com"
  gcloud iam service-accounts add-iam-policy-binding "${sa}" --role=roles/iam.workloadIdentityUser \
    --member="${POOL}/${SUB_PREFIX}:environment:${env}" --format=none
done
```

✏️ Remove a wrong member (one block per form shown by the listing, for the environment `env` that has it). For
the classic form use `${POOL}/repo:${GH_REPO}:environment:${env}` as the member.

```bash
sa="gh-deployer-${env}@${PROJECT_ID}.iam.gserviceaccount.com"
gcloud iam service-accounts remove-iam-policy-binding "${sa}" \
  --role=roles/iam.workloadIdentityUser --member="${POOL}/repo:nvironment:${env}" --format=none
gcloud iam service-accounts remove-iam-policy-binding "${sa}" \
  --role=roles/iam.workloadIdentityUser --member="${POOL}/nvironment:${env}" --format=none
```

The first command removes the first mangled form and the second removes the second; run only the one the
listing showed. Set `env` to `dev`, `qa` or `production` first, or put the block in the
`for env in dev qa production` loop. After section 11 these bindings are managed by OpenTofu (module
`gcp-github-wif`, keyed on the repository ID): do not repair them by hand. Fix the value, review a plan and apply
it. A hand fix would show as drift.

Then rerun the failed workflow runs (the run IDs are on the run pages):

✏️ (starts the workflow again)

```bash
RUN_ID="paste-the-run-id-here"
gh run rerun "${RUN_ID}" --repo "${GH_REPO}"
```

Expect: green after the propagation wait (6.6).


### 6.8 Live-drift identities (apps)

The template's weekly live-drift check (`drift.yml`, template GKE guide 12.6) runs each environment in a GitHub
environment `drift-<env>` as a read-only drift reader. `envs/apps` creates that identity for `dev` and `qa`: a
provider that admits only `drift.yml` on `main` in `drift-<env>`, a service account `gh-drift-<env>` bound to the
repository ID and that environment, and the cluster-connect role the deployer holds (never a write role). Production's drift identity is
per service in `envs/prod` (production runbook, step 9).

**The env file's variables.** The blocks below read `PROJECT_ID`, `PROJECT_NUMBER` and `GH_REPO` from
`~/gke-setup.env`; [the env file table](README.md#the-env-file-and-the-private-folder) lists each one and the section
that sets it. Check them with `printf '%s\n' "${PROJECT_ID}" "${PROJECT_NUMBER}" "${GH_REPO}"` after
`source ~/gke-setup.env`: three non-empty lines.

**Applying it.** The imports below stay by hand. Once CI applies are live
([CI applies, rollout step 4](ci-applies.md#step-4-the-first-real-run)), the plan and apply of these identities are a
merge, then your approval of the run; it changes `gcp-github-wif`, so the run needs `allow_identity_change` and
`allow_privileged_iam` ([CI applies, section 3](ci-applies.md#3-dry-runs-and-the-allow-inputs)). Until then the
by-hand commands below stay valid.

🔍 First, look for drift identities made by hand (template guide 12.6, parts 1 and 2). Names only, nothing changes.
If any exists, the apply below stops partway with `409 already exists`, even though the plan says `8 to add`:

```bash
source ~/gke-setup.env
gcloud iam workload-identity-pools providers list --location=global --workload-identity-pool=github --project "${PROJECT_ID}" --show-deleted --filter='name~github-oidc-drift-' --format='value(name,state)'
gcloud iam service-accounts list --project "${PROJECT_ID}" --filter='email~^gh-drift-' --format='value(email)'
gcloud projects get-iam-policy "${PROJECT_ID}" --flatten=bindings --filter='bindings.members~gh-drift-' --format='value(bindings.role,bindings.members)'
```

Expect: nothing at all. Then go on to the plan. If something is listed, do not apply yet, and never delete it (a
deleted provider ID stays reserved for about 30 days). Import each one found into the state, one command per
resource, before the plan. A provider listed as `DELETED` is brought back first:

✏️ Only for what the listing showed; `<env>` is `dev` or `qa`. `PROJECT_ID` and `PROJECT_NUMBER` are from the env file.

```bash
gcloud iam workload-identity-pools providers undelete "github-oidc-drift-<env>" --location=global --workload-identity-pool=github --project "${PROJECT_ID}"
tofu -chdir=envs/apps import 'module.github_wif.google_iam_workload_identity_pool_provider.drift["<env>"]' "projects/${PROJECT_ID}/locations/global/workloadIdentityPools/github/providers/github-oidc-drift-<env>"
tofu -chdir=envs/apps import 'module.github_wif.google_service_account.drift["<env>"]' "projects/${PROJECT_ID}/serviceAccounts/gh-drift-<env>@${PROJECT_ID}.iam.gserviceaccount.com"
tofu -chdir=envs/apps import 'module.github_wif.google_project_iam_member.drift["<env>"]' "${PROJECT_ID} roles/container.clusterViewer serviceAccount:gh-drift-<env>@${PROJECT_ID}.iam.gserviceaccount.com"
```

Expect: `Import successful!` for each command you run (the first line only for a deleted provider). These are
`tofu import` commands, not import blocks in `imports.tf`: a block would fail the plan whenever the resource does
not exist. Run only the lines for resources the listing showed. The plan below then counts fewer adds (8 minus what
you imported). A hand-made provider may show one in-place update of its attribute condition (a hand-made condition
leaves the dots of the repository name unescaped): that is expected, and applying it is fine. Any replace or
destroy is a stop.

🔍 The plan. It must only add (an in-place condition update on an imported provider aside), and name these 8
resources (the module `github_wif`, for `dev` and `qa`; fewer if you imported some):

```bash
tofu -chdir=envs/apps plan -out=drift.tfplan
tofu -chdir=envs/apps show -no-color drift.tfplan | grep -E '# .* will be|^Plan:'
```

Expect: `Plan: 8 to add, 0 to change, 0 to destroy.` and 8 lines `will be created`: for each of `dev` and `qa`,
`module.github_wif.google_iam_workload_identity_pool_provider.drift["<env>"]`,
`module.github_wif.google_service_account.drift["<env>"]`,
`module.github_wif.google_service_account_iam_member.drift_wif_by_id["<env>"]` and
`module.github_wif.google_project_iam_member.drift["<env>"]`. Any change or destroy: stop, do not apply, and delete
the plan file (`rm -f envs/apps/drift.tfplan`).

**Why the plan file is deleted after use.** A saved plan is applied once: after its apply (or any other change to the
state) it is stale, and OpenTofu refuses it, so keeping it only invites a confusing second apply. It is also a copy
of the planned values on your disk (encrypted with the state key, but still state data), and `*.tfplan` must never
reach Git. Plan again whenever you need a new one.

✏️ Apply the reviewed plan, then check the next plan.

```bash
tofu -chdir=envs/apps apply drift.tfplan
rm -f envs/apps/drift.tfplan
tofu -chdir=envs/apps plan -detailed-exitcode
```

Expect: `Apply complete! Resources: 8 added, 0 changed, 0 destroyed.`, then `No changes.` (exit code 0).

**The `remove_default_node_pool` warning.** Every plan of `envs/apps`, this verify plan included, prints a
`Warning: Argument is deprecated` block for `remove_default_node_pool = true` in `modules/gcp-gke/main.tf`
(`with module.gke.google_container_cluster.this`, "On newer cluster versions (1.36.4-gke.1469000+) omit
initial_node_count and node_config ..."). It is expected and changes nothing: the cluster ignores that argument after
creation, and the warning stays until the module moves to the node-pool-free form
([module README](../../modules/gcp-gke/README.md)). Only a `Plan:` line or a resource change counts.

✏️ Create each `drift-<env>` GitHub environment (no required reviewers, so the weekly run never waits; deployments
limited to `main`, the one ref the providers admit), then set its variables from the outputs. Only these two creation
commands are taken from the template's guide 12.6 (part 4); its other part-4 commands are not run here, and in
particular `DRIFT_ENABLED` is set later (below). The in-cluster read-only RBAC is the template's namespace bootstrap
(part 3, `drift.name` in the bootstrap values, set to `gh-drift-<env>@<PROJECT_ID>.iam.gserviceaccount.com`). The
repository is the template copy named by `GH_REPO` in the env file, saved before the `unset`. The cluster variables
(`GCP_PROJECT_ID`, `GKE_CLUSTER`, `GKE_LOCATION`) come from the repository, because `apps` is one project and one
cluster, so only three variables are set per environment. An empty output stops the loop.

```bash
source ~/gke-setup.env
APP_REPO="${GH_REPO}"
unset GH_REPO
OUT_WIF="$(tofu -chdir=envs/apps output -json DRIFT_WIF_PROVIDER)"
OUT_SA="$(tofu -chdir=envs/apps output -json DRIFT_SA)"
if [ -z "${APP_REPO}" ] || [ -z "${OUT_WIF}" ] || [ -z "${OUT_SA}" ]; then
  printf 'a value is empty: stop\n'
else
  for env in dev qa; do
    WIF="$(printf '%s' "${OUT_WIF}" | jq -r --arg e "${env}" '.[$e] // empty')"
    SA="$(printf '%s' "${OUT_SA}" | jq -r --arg e "${env}" '.[$e] // empty')"
    EDGE="$(gh variable get EDGE_DOMAIN --env "${env}" -R "${APP_REPO}")"
    if [ -z "${WIF}" ] || [ -z "${SA}" ] || [ -z "${EDGE}" ]; then
      printf 'nothing for %s: skipped\n' "${env}"
      continue
    fi
    gh api -X PUT "repos/${APP_REPO}/environments/drift-${env}" -F 'deployment_branch_policy[protected_branches]=false' -F 'deployment_branch_policy[custom_branch_policies]=true' >/dev/null
    gh api -X POST "repos/${APP_REPO}/environments/drift-${env}/deployment-branch-policies" -f name=main -f type=branch >/dev/null
    gh variable set DRIFT_WIF_PROVIDER --env "drift-${env}" --body "${WIF}" -R "${APP_REPO}"
    gh variable set DRIFT_SA --env "drift-${env}" --body "${SA}" -R "${APP_REPO}"
    gh variable set EDGE_DOMAIN --env "drift-${env}" --body "${EDGE}" -R "${APP_REPO}"
  done
fi
```

Expect: three `Created variable ...` (or `Updated variable ...`) lines per environment. A rerun prints a `422` for the branch rule that already exists: harmless. `a value is empty: stop` means
the apply did not finish; `nothing for <env>: skipped` means that environment has no output, or its own
`EDGE_DOMAIN` is not set yet (set it first, then rerun). Nothing is set in either case. `EDGE_DOMAIN` is copied
from the deploy environment of the same name, so a drift render sees the host names the deploy rendered.

🔍 **Check the variable names afterwards** (names only; nothing changes). Same terminal as the block above, so
`APP_REPO` is still set:

```bash
for env in dev qa; do
  printf 'drift-%s: %s\n' "${env}" "$(gh variable list --env "drift-${env}" -R "${APP_REPO}" | cut -f1 | sort | tr '\n' ' ')"
done
```

Expect: `drift-dev: DRIFT_SA DRIFT_WIF_PROVIDER EDGE_DOMAIN ` and the same line for `drift-qa`. A missing name: run the
block above again for that environment. An empty line: the environment doesn't exist yet.

Turn the check on only after the first deploy of each environment, as the template's guide says: set the repository
variable `DRIFT_ENABLED` to `true` then (template guide 12.6, part 4). Until it is set, the weekly run skips each
environment and stays green. Production is not part of this step: its readers come from `envs/prod`.

**How to undo.** First unset `DRIFT_ENABLED` in the template repository, so no run uses the identities. Then remove
them in code: `enable_drift = false` (or drop an environment from `drift_environments`) in `envs/apps/main.tf`. Its
plan must show only the 4 destroys per environment listed above (`Plan: 0 to add, 0 to change, 8 to destroy.` for
both), the one destroy this step allows; it goes by hand like the apply above, or, once CI applies are live, by a
manual run with `allow_destroy`, `allow_identity_change` and `allow_privileged_iam`
([CI applies, section 3](ci-applies.md#3-dry-runs-and-the-allow-inputs)). A destroyed provider ID stays reserved for
about 30 days, so a later re-create needs an undelete and an import (above). Last, delete the GitHub environments:

✏️ Deletes `drift-dev` and `drift-qa` in the template repository, with their variables.

```bash
source ~/gke-setup.env
APP_REPO="${GH_REPO}"
unset GH_REPO
for env in dev qa; do
  gh api -X DELETE "repos/${APP_REPO}/environments/drift-${env}" && printf 'deleted drift-%s\n' "${env}"
done
```

Expect: `deleted drift-dev` and `deleted drift-qa`. A `404` means that environment was never created.
