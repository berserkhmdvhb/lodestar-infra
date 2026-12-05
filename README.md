<img src="https://raw.githubusercontent.com/lodestar-platform/.github/main/brand/icons/infra-256.png" alt="" width="112" align="right">

# lodestar-infra

The shared platform for Kynosura and the fullstack template, as code: a GKE cluster and the
Cloudflare edge in front of it, written in OpenTofu.

CI validates, lints and runs mock-provider tests without cloud credentials. After a merge to `main`, `apply.yml`
plans the changed env root, and applies exactly that plan only once the owner approves it in GitHub (see
[Applying](#applying)). The agent that wrote this code never applies it. The bootstrap roots and imports stay by hand:
see [`docs/import-runbook.md`](docs/import-runbook.md).

## Layout

| Path | Contents |
| --- | --- |
| `bootstrap/` | The remote-state bucket and key and every CI identity (planner and applier) of the non-production project, with `bootstrap/prod/` for the production project; applied by hand only |
| `modules/` | Reusable modules, each with a `tofu test` file using mock providers |
| `modules/gcp-platform-secret` | Secret containers for non-app namespaces (the Cloudflare tunnel token) with one conditional access grant each; see [operations runbook 8.6](docs/operations/secrets.md#86-the-cloudflare-tunnel-token-cloudflared-namespace) |
| `modules/gcp-state-backend` | The state bucket and its KMS key, used by `bootstrap/` and `bootstrap/prod/` |
| `modules/gcp-gke-connect-role` | The custom role that lets a deployer reach the cluster's DNS endpoint, created once per project |
| `envs/apps/` | The root for the apps cluster, composed from the modules |
| `envs/prod/` | The root for the production project and its regional cluster; built by the [production runbook](docs/production-runbook.md) |
| `docs/` | Plans, decisions, the import runbook, the hardening runbook, the [CI identity runbook](docs/ci-identity-runbook.md) and the [operations runbook](docs/operations/README.md) of every manual step |
| `tools/` | `pins.tsv` (pinned, checksum-verified toolchain) and hash-pinned Python requirements |
| `scripts/` | `tools.sh` installer and its safe archive extractor; `github-settings.sh` (repository settings and the `infra-apply-*` environments as code); `ci-plan.sh` (the CI plan summary); `ci-changed.sh` (which roots a change touches); `ci-plan-encrypted.sh`, `ci-plan-policy.sh`, `ci-apply.sh` and `ci-superseded.sh` (the apply flow's checks) |
| `tests/` | Bats tests for the installer, the settings script and the CI plan script |
| `.github/` | Workflows (CI, PR title, Scorecard, Plan, Drift, Apply), Dependabot and the pull request template |

## Prerequisite

[`uv`](https://docs.astral.sh/uv/) on your PATH (the installer uses it for Python tools), plus `curl`,
`make` and `bash`. Everything else is installed into `./.tools`, never system-wide.

## Commands

| Command | What it does |
| --- | --- |
| `make` / `make help` | List these commands; this is the default, it runs no gate |
| `make tools` | Install the pinned toolchain into `./.tools` (each download checked against its sha256) |
| `make tools-dry-run` | Show what `make tools` would do, install nothing |
| `make fmt` | `tofu fmt -check` |
| `make validate` | `tofu init -backend=false` and `tofu validate` per root |
| `make lint` | tflint per root, then checkov |
| `make test` | `tofu test` per root with a `tests/` directory, then `bats tests/` |
| `make actions` | actionlint and zizmor (offline) over `.github/` |
| `make check` | Run all the gates: all of the above, plus shellcheck and gitleaks over the git history |

With no OpenTofu roots yet, each target prints `no OpenTofu roots yet` and succeeds.

## CI

`.github/workflows/ci.yml` runs on pull requests, on pushes to `main` and on demand. It installs the same
pinned tools with `make tools`, then runs the `make check` gates: fmt, validate, tflint, checkov,
`tofu test`, bats, shellcheck, gitleaks, actionlint and zizmor. It has no cloud credentials and never
applies anything. Its last job, **`CI OK`**, fails unless every other job passed: it is the required check,
together with **`PR title (Conventional Commits)`** from `pr-title.yml`. `scorecard.yml` publishes an OpenSSF
Scorecard weekly.

The IaC security scan is its own step (`IaC security scan (checkov)`, `make checkov`): test files are excluded, and a failed check or a file checkov cannot parse fails the build.

zizmor runs offline, so its online audits (impostor-commit, known-vulnerable-actions) are skipped: the
action SHA pins are not network-verified in CI. zizmor also exits 0 on a workflow it cannot parse; actionlint, which
`make check` and CI run too, catches that.

To protect `main`, the owner runs this once, logged in with their own `gh auth login` as a repository admin:

```sh
bash scripts/github-settings.sh            # dry run: prints every call and the ruleset JSON
bash scripts/github-settings.sh --apply    # applies it; safe to repeat (the ruleset is updated in place)
```

Run it from this checkout: it reads the repository from `origin` and ignores `GH_REPO`.

Run `--apply` only after the first push or pull request has produced both checks (`CI OK` and
`PR title (Conventional Commits)`) once, so the first pull request can merge.

After that, `main` takes pull requests only: squash merges, both checks green and up to date, no force
push, no deletion, no bypass. Secret scanning with push protection, Dependabot alerts and security updates,
and private vulnerability reporting are switched on.

### Plans and drift (read-only, keyless)

`plan.yml` posts a plan summary (counts and resource addresses, never values) to the job summary of pull
requests from this repository; `drift.yml` plans `main` every Monday and opens or closes one issue
"Drift detected in envs/apps". Both use a read-only Workload Identity identity (`modules/gcp-ci-planner`),
plan with `-lock=false`, never print or upload the plan, and succeed without planning until the owner
has applied the identity and set the repository secrets: see [`docs/ci-identity-runbook.md`](docs/ci-identity-runbook.md).
They never apply anything; `apply.yml` (below) does, after the owner's approval.

### Provider updates

Dependabot's `opentofu` ecosystem opens a weekly grouped pull request for each root and module, bumping the
exact `google` pin and its `.terraform.lock.hcl`. Review it like any change: CI runs validate and the
mock-provider tests. If it ever fails to keep the lock files right, bump by hand about monthly:
change the pin, then run `tofu providers lock -platform=linux_amd64 -platform=darwin_arm64` in each
root and module.

## Applying

`envs/apps` and `envs/prod` change through CI, once the rollout is done
([`docs/operations/ci-applies.md`](docs/operations/ci-applies.md), section 9):

1. A pull request shows its plan summary (`plan.yml`). Review it and merge.
2. On `main`, `apply.yml` plans the changed root again as the read-only planner, checks the plan against the policy
   guards (no destroy, privileged IAM or identity change without an explicit input on a manual run), and uploads the
   encrypted plan.
3. The owner reviews the summary and approves the run in the GitHub environment `infra-apply-<root>`.
4. The applier applies exactly that plan, and a verify plan must report `No changes`. The run comments on the merged
   PR; a failure opens the issue "Apply failed in envs/<root>".

Dry runs (`mode=plan`), the `allow_*` inputs, `APPLY_ENABLED`, failures and the rollout are in
[`docs/operations/ci-applies.md`](docs/operations/ci-applies.md).

By hand, always: the `bootstrap/` and `bootstrap/prod/` roots (the state backend and every CI identity), imports and
other one-off steps. [`docs/import-runbook.md`](docs/import-runbook.md) bootstraps the state bucket once, then plans,
reviews and applies the import of `envs/apps` (variables go in git-ignored `*.tfvars` files). Its later changes,
such as the security baseline of [`docs/hardening-runbook.md`](docs/hardening-runbook.md), were applied by hand
before CI applies existed; those runbooks' by-hand commands stay valid until the rollout's step 4.

### Break-glass

When CI can't apply (GitHub Actions or the applier is down, or a lock needs clearing), the owner applies by hand, with
their own login, following the same runbooks: plan into a file, review it with the runbook's checks, apply that
file, delete it, then plan again for `No changes`. First set `APPLY_ENABLED` to `plan` (merges then only plan, and
dry runs still work), reject any waiting run, and open an issue that says why break-glass was used. Afterwards, a dry
run must report `No changes` before `APPLY_ENABLED` goes back to `true` (`root=prod` for production):

```sh
unset GH_REPO
LODESTAR_REPO="$(git remote get-url origin | sed -E 's#^.*github\.com[:/]##; s#\.git$##')"
gh variable set APPLY_ENABLED --body plan -R "${LODESTAR_REPO}"
gh workflow run apply.yml -R "${LODESTAR_REPO}" -f root=apps -f mode=plan
```

A lock left by an interrupted CI apply: [`docs/operations/ci-applies.md`](docs/operations/ci-applies.md),
section 7.

The step-by-step guides live in the fullstack template repository: `wiki/gke-cluster-setup.md` and
`wiki/cloudflare-setup.md`.

## Licence

Apache-2.0, see `LICENSE`.
