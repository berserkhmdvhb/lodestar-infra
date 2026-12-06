#!/usr/bin/env bats
# Proves that the split of the old operations runbook into docs/operations/ lost nothing: every fenced block, Expect
# line, table row and heading of the pre-split file (tests/fixtures/operations-runbook.pre-split.md, a committed
# copy so a shallow clone needs no git history) is in the new set. Also: links resolve, blocks parse, no new style
# violations.

bats_require_minimum_version 1.5.0

setup() {
  ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  OLD="$BATS_TEST_DIRNAME/fixtures/operations-runbook.pre-split.md"
  NEWDIR="$ROOT/docs/operations"
  NEW=("$NEWDIR"/*.md)
}

# usage: blocks <file>...: one line per fenced block, newlines replaced by a form feed
blocks() {
  awk '
    /^```/ { if (on) { print buf; on = 0 } else { on = 1; buf = "" } next }
    on { buf = buf $0 "\f" }
  ' "$@"
}

# usage: outside <file>...: the lines that are not inside a fenced block
outside() {
  awk 'FNR == 1 { on = 0 } /^```/ { on = !on; next } !on' "$@"
}

# usage: bashfiles <dir>: writes every ```bash block of the new set to <dir>/<file>-NNN.sh
bashfiles() {
  mkdir -p "$1"
  for doc in "${NEW[@]}"; do
    awk -v d="$1" -v p="$(basename "$doc" .md)" '
      /^```bash$/ { n++; f = sprintf("%s/%s-%03d.sh", d, p, n); on = 1; next }
      /^```/ && on { on = 0; close(f); next }
      on { print > f }
    ' "$doc"
  done
}

# GitHub heading slug
slug() { tr 'A-Z' 'a-z' | sed -E 's/[`]//g; s/[^a-z0-9 _-]//g; s/ /-/g'; }

# usage: headings <file>...: heading text without its number
headings() { outside "$@" | grep -E '^#{1,6} ' | sed -E 's/^#+ +//; s/^[0-9]+(\.[0-9]+)*\.? +//' | LC_ALL=C sort -u; }

@test "the new set exists, the old file is a short stub, cloudflare.md is not written yet" {
  for f in README workstation gcp-foundation gke github-identity secrets github-settings opentofu troubleshooting glossary; do
    [ -f "$NEWDIR/$f.md" ] || { echo "missing: $f.md"; return 1; }
  done
  [ ! -e "$NEWDIR/cloudflare.md" ]
  [ "$(wc -l < "$ROOT/docs/operations-runbook.md")" -lt 20 ]
  grep -qF '](operations/README.md)' "$ROOT/docs/operations-runbook.md"
}

# The only intended edits to code blocks (zsh does not treat # as a comment by default, echo is against the rules, and a
# bare <placeholder> is a redirect in zsh, so four placeholders became quoted variables set on the line before):
# the three comment lines of the 9.1 vars-file block moved to prose before it, and `echo "exit=$?"` became printf.
# Phase 5 (final review): the 12.4 secrets block reads the planner's outputs from bootstrap/, where it moved, since
# envs/apps no longer has CI_WIF_PROVIDER or CI_SERVICE_ACCOUNT.
# Removing the owner-transfer transition dropped the repository-name and subject-prefix inputs from the old runbook's
# blocks (the secrets, the tfvars lines and the prefix export): the sed lines below delete or rewrite exactly those.
# The old prose, Expect and table lines it rewrote are listed verbatim in operations-docs.edited.txt.
# Applied to the old blocks before comparing, so any OTHER block change still fails.
oldblocks() {
  blocks "$OLD" | sed \
    -e "s/grep -q '^ci_github_repository ' [^[:cntrl:]]*\f//" \
    -e "s/grep -q '^ci_sub_claim_prefix ' [^[:cntrl:]]*\f//" \
    -e 's/set_secret TF_GITHUB_REPOSITORY github_repository\f//' \
    -e 's/set_secret TF_SUB_CLAIM_PREFIX sub_claim_prefix\f//' \
    -e 's/set_secret TF_CI_GITHUB_REPOSITORY ci_github_repository\f//' \
    -e 's/set_secret TF_CI_SUB_CLAIM_PREFIX ci_sub_claim_prefix\f//' \
    -e 's/github_repository   = "${GH_REPO}"\f//' \
    -e 's/sub_claim_prefix    = "${SUB_PREFIX}"\f//' \
    -e "s/export LODESTAR_SUB_PREFIX=[^[:cntrl:]]*\f//" \
    -e 's/printf '"'"'%s\\n'"'"' "${LODESTAR_REPO_ID}" "${LODESTAR_SUB_PREFIX}"/printf '"'"'%s\\n'"'"' "${LODESTAR_REPO_ID}"/' \
    -e "s/tofu -chdir=envs\/apps import 'module.github_wif.google_service_account_iam_member.drift[^[:cntrl:]]*\f//" \
    -e 's/# Repository variables\f//' \
    -e 's/# Environment variables (the same provider, a different deployer each)\f//' \
    -e 's/# Script input, never sent as a variable: the production reviewer (you)\f//' \
    -e 's/tofu -chdir=envs\/apps output -raw CI_WIF_PROVIDER/tofu -chdir=bootstrap output -raw ci_workload_identity_provider/' \
    -e 's/tofu -chdir=envs\/apps output -raw CI_SERVICE_ACCOUNT/tofu -chdir=bootstrap output -raw ci_service_account/' \
    -e 's/echo "exit=\$?"/printf '"'"'exit=%s\\n'"'"' "$?"/g' \
    -e 's|gh run rerun <run-id> --repo "${GH_REPO}"|RUN_ID="paste-the-run-id-here"\fgh run rerun "${RUN_ID}" --repo "${GH_REPO}"|' \
    -e 's|gh run view <run-id> --repo "${GH_REPO}"|RUN_ID="paste-a-run-id-here"\fgh run view "${RUN_ID}" --repo "${GH_REPO}"|' \
    -e 's|git push origin <commit>:refs/heads/main|COMMIT="paste-the-commit-sha-here"\fgit push origin "${COMMIT}:refs/heads/main"|' \
    -e 's|gh secret set RELEASE_APP_PRIVATE_KEY --env release --repo "${GH_REPO}" < ~/Downloads/<the-file>.private-key.pem \\\f  \&\& rm -f ~/Downloads/<the-file>.private-key.pem|KEY_FILE="${HOME}/Downloads/paste-the-file-name.private-key.pem"\fgh secret set RELEASE_APP_PRIVATE_KEY --env release --repo "${GH_REPO}" < "${KEY_FILE}" \\\f  \&\& rm -f "${KEY_FILE}"|'
}

@test "every fenced block of the old file (with the 7 documented edits) is still in the new set, verbatim, once" {
  oldblocks | LC_ALL=C sort > "$BATS_TEST_TMPDIR/old"
  blocks "${NEW[@]}" | LC_ALL=C sort > "$BATS_TEST_TMPDIR/new"
  [ "$(wc -l < "$BATS_TEST_TMPDIR/old")" -gt 100 ]
  run env LC_ALL=C comm -23 "$BATS_TEST_TMPDIR/old" "$BATS_TEST_TMPDIR/new"
  echo "$output" | tr '\f' '~' | head -20
  [ -z "$output" ]
  run env LC_ALL=C comm -12 "$BATS_TEST_TMPDIR/old" <(uniq -d "$BATS_TEST_TMPDIR/new")
  echo "$output" | tr '\f' '~' | head -20
  [ -z "$output" ]
}

@test "every prose line of the old file is in the new set, except the listed intended edits" {
  # Allowlist of old lines that were intentionally rewritten: the intro and the hardening and CI-identity pointers
  # (relative links gained ../), the production pointer (its "below" is gone and its link gained ../), and the
  # numbered Contents list (now the section map table).
  # Phase 5: the "CI never applies" line of section 11, corrected to the CI-applies model.
  # Also two lines that name the echo line of the 5.4 probe, which became a printf line (the second is a table row;
  # the table test has its own substitution for it).
  allow=(
    "| \`wget: bad port '8080;'\` in the NetworkPolicy probe | the \`;\` of \`...:8080; echo \"exit=\$?\"\` reached \`wget\` as part of the URL | put \`echo \"exit=\$?\"\` on its own line (5.4) |"
    'backslash from another paste route gives the same result. Keep `echo "exit=$?"` on its own line, as above. The result of probe B is only valid if the failure'
    '[`import-runbook.md`](import-runbook.md), [`hardening-runbook.md`](hardening-runbook.md) and'
    '[`production-runbook.md`](production-runbook.md) (the separate production project and cluster). It collects the'
    'The production project and its regional cluster are built by [`production-runbook.md`](production-runbook.md),'
    "which reuses the commands of sections 5, 7, 8 and 12 below with production's names."
    'API. The detail and the acceptance rules are in [`hardening-runbook.md`](hardening-runbook.md); this is the'
    'the identity and the rollback are in [`ci-identity-runbook.md`](ci-identity-runbook.md); this is the command'
    '(section 10). Every command here is run by hand; CI never holds credentials and never applies.'
  )
  outside "$OLD" | grep -v '^[[:space:]]*$' > "$BATS_TEST_TMPDIR/oldp"
  outside "${NEW[@]}" > "$BATS_TEST_TMPDIR/newp"
  [ "$(wc -l < "$BATS_TEST_TMPDIR/oldp")" -gt 800 ]
  bad=0
  while IFS= read -r line; do
    grep -qxF -- "$line" "$BATS_TEST_TMPDIR/newp" && continue
    [[ "$line" =~ ^[0-9]+\.\ \[.*\]\(#[a-z0-9-]+\)$ ]] && continue
    skip=0
    for a in "${allow[@]}"; do [ "$line" = "$a" ] && skip=1; done
    grep -qxF -- "$line" "$BATS_TEST_DIRNAME/operations-docs.edited.txt" && skip=1
    [ "$skip" = 1 ] && continue
    echo "dropped or edited: $line"
    bad=1
  done < "$BATS_TEST_TMPDIR/oldp"
  [ "$bad" -eq 0 ]
}

@test "every Expect line of the old file is in the new set" {
  outside "$OLD" | grep -E '^Expect' | grep -vxFf "$BATS_TEST_DIRNAME/operations-docs.edited.txt" | LC_ALL=C sort > "$BATS_TEST_TMPDIR/old"
  outside "${NEW[@]}" | grep -E '^Expect' | LC_ALL=C sort > "$BATS_TEST_TMPDIR/new"
  [ "$(wc -l < "$BATS_TEST_TMPDIR/old")" -gt 60 ]
  run env LC_ALL=C comm -23 "$BATS_TEST_TMPDIR/old" "$BATS_TEST_TMPDIR/new"
  echo "$output"
  [ -z "$output" ]
}

@test "every table row of the old file is in the new set" {
  # One intended edit: the fix column of the bad-port row names the printf line that replaced the echo line.
  outside "$OLD" | grep -E '^\|' | sed -e 's/put `echo "exit=\$?"` on its own line (5.4)/put `printf '"'"'exit=%s\\n'"'"' "$?"` on its own line (5.4)/' | grep -vxFf "$BATS_TEST_DIRNAME/operations-docs.edited.txt" | LC_ALL=C sort > "$BATS_TEST_TMPDIR/old"
  outside "${NEW[@]}" | grep -E '^\|' | LC_ALL=C sort > "$BATS_TEST_TMPDIR/new"
  [ "$(wc -l < "$BATS_TEST_TMPDIR/old")" -gt 50 ]
  run env LC_ALL=C comm -23 "$BATS_TEST_TMPDIR/old" "$BATS_TEST_TMPDIR/new"
  echo "$output"
  [ -z "$output" ]
}

@test "every heading of the old file is a heading in the new set" {
  headings "$OLD" > "$BATS_TEST_TMPDIR/old"
  headings "${NEW[@]}" > "$BATS_TEST_TMPDIR/new"
  [ "$(wc -l < "$BATS_TEST_TMPDIR/old")" -gt 60 ]
  run env LC_ALL=C comm -23 "$BATS_TEST_TMPDIR/old" "$BATS_TEST_TMPDIR/new"
  echo "$output"
  [ -z "$output" ]
}

@test "every relative link resolves, anchors included" {
  for doc in "${NEW[@]}" "$ROOT/docs/production-runbook.md" "$ROOT/README.md" "$ROOT/docs/operations-runbook.md"; do
    while IFS= read -r link; do
      path="${link%%#*}"
      anchor=""
      [[ "$link" == *"#"* ]] && anchor="${link#*#}"
      target="$(dirname "$doc")/$path"
      [ -z "$path" ] && target="$doc"
      [ -e "$target" ] || { echo "broken link in $doc: $link"; return 1; }
      if [ -n "$anchor" ] && [[ "$target" == *.md ]]; then
        outside "$target" | grep -E '^#{1,6} ' | sed -E 's/^#+ +//' | while IFS= read -r h; do printf '%s\n' "$h" | slug; done | grep -qxF -- "$anchor" \
          || { echo "missing anchor in $doc: $link"; return 1; }
      fi
    done < <(outside "$doc" | grep -oE '\]\([^)]+\)' | sed -E 's/^\]\(//; s/\)$//' | grep -vE '^(https?:|mailto:)')
  done
}

@test "every bash block passes bash -n" {
  bashfiles "$BATS_TEST_TMPDIR/b"
  [ "$(ls "$BATS_TEST_TMPDIR/b" | wc -l)" -gt 100 ]
  for f in "$BATS_TEST_TMPDIR"/b/*.sh; do bash -n "$f" || { echo "bash -n failed: $f"; return 1; }; done
}

@test "every bash block passes zsh -n" {
  command -v zsh >/dev/null || skip "zsh not installed"
  bashfiles "$BATS_TEST_TMPDIR/b"
  for f in "$BATS_TEST_TMPDIR"/b/*.sh; do zsh -n "$f" || { echo "zsh -n failed: $f"; return 1; }; done
}

@test "no code block has a comment line (a #! line aside) or an echo" {
  blocks "${NEW[@]}" | tr '\f' '\n' > "$BATS_TEST_TMPDIR/all"
  [ "$(wc -l < "$BATS_TEST_TMPDIR/all")" -gt 500 ]
  run grep -nE '^[[:space:]]*#([^!]|$)|(^|[|;&(]|[[:space:]])echo[[:space:]]' "$BATS_TEST_TMPDIR/all"
  echo "$output"
  [ "$status" -eq 1 ]
}

# usage: section <file> <heading-regex>: the lines from the matching heading to the next heading of the same or a
# higher level, outside fenced blocks included
section() {
  awk -v re="$2" '
    /^```/ { fence = !fence }
    !fence && /^#+ / { lvl = length($1); if (on && lvl <= start) on = 0; if ($0 ~ re) { on = 1; start = lvl } }
    on
  ' "$1"
}

# usage: links_resolve <file>...: every relative link of each file exists, and every anchor is a heading there
links_resolve() {
  for doc in "$@"; do
    while IFS= read -r link; do
      path="${link%%#*}"
      anchor=""
      [[ "$link" == *"#"* ]] && anchor="${link#*#}"
      target="$(dirname "$doc")/$path"
      [ -z "$path" ] && target="$doc"
      [ -e "$target" ] || { echo "broken link in $doc: $link"; return 1; }
      if [ -n "$anchor" ] && [[ "$target" == *.md ]]; then
        outside "$target" | grep -E '^#{1,6} ' | sed -E 's/^#+ +//' | while IFS= read -r h; do printf '%s\n' "$h" | slug; done | grep -qxF -- "$anchor" \
          || { echo "missing anchor in $doc: $link"; return 1; }
      fi
    done < <(outside "$doc" | grep -oE '\]\([^)]+\)' | sed -E 's/^\]\(//; s/\)$//' | grep -vE '^(https?:|mailto:)')
  done
}

@test "ci-applies.md: its ten sections exist, and its links and anchors resolve, the design file included" {
  doc="$NEWDIR/ci-applies.md"
  for n in 1 2 3 4 5 6 7 8 9 10; do
    outside "$doc" | grep -qE "^## ${n}\. " || { echo "missing section ${n}"; return 1; }
  done
  [ "$(outside "$doc" | grep -cE '^## [0-9]+\. ')" -eq 10 ]
  grep -qF '](../designs/2026-11-28-ci-applies.md)' "$doc"
  links_resolve "$doc" "$ROOT/docs/ci-identity-runbook.md" "$ROOT/docs/hardening-runbook.md" \
    "$ROOT/bootstrap/README.md" "$ROOT/bootstrap/prod/README.md"
}

@test "ci-applies.md: every rollout step names its expected Plan: line, and the exact counts are there" {
  doc="$NEWDIR/ci-applies.md"
  for n in 1 2 3 4 5; do
    s="$(section "$doc" "^### Step ${n}: ")"
    [ -n "$s" ] || { echo "missing rollout step ${n}"; return 1; }
    grep -qE '`Plan: [0-9]+ to ' <<<"$s" || { echo "step ${n} names no Plan: line"; return 1; }
  done
  r="$(section "$doc" '^## 9\. ')"
  for line in \
    'Plan: 0 to add, 0 to change, 0 to destroy, 0 to replace.' \
    'Plan: 10 to import, 0 to add, 1 to change, 0 to destroy.' \
    'Plan: 0 to add, 0 to change, 0 to destroy, 10 to forget.' \
    'Plan: 16 to add, 1 to change, 0 to destroy.' \
    'Plan: 0 to add, 1 to change, 0 to destroy, 0 to replace.' \
    'Plan: 38 to add, 0 to change, 0 to destroy.'; do
    grep -qF -- "$line" <<<"$r" || { echo "missing: $line"; return 1; }
  done
  grep -qF 'Plan: 38 to add, 0 to change, 0 to destroy.' "$ROOT/docs/production-runbook.md"
}

@test "ci-applies.md: the exit codes, the issue, the superseded rule, force-unlock and the risks are covered" {
  doc="$NEWDIR/ci-applies.md"
  for code in 0 1 4 5 6; do grep -qE "^\| ${code} \| " "$doc" || { echo "exit code ${code} missing"; return 1; }; done
  grep -qF 'Apply failed in envs/<root>' "$doc"
  grep -qF 'stale: re-run the workflow' "$doc"
  grep -qF 'no plan: re-run the workflow' "$doc"
  grep -qF 'approve prod after that run has applied apps' "$doc"
  grep -qF 'force-unlock "${LOCK_ID}"' "$doc"
  grep -qF 'bootstrap changed: apply by hand (docs/operations/ci-applies.md)' "$doc"
  grep -qF 'set a team reviewer' "$doc"
  grep -qF '](ci-applier-roles.md#not-enforced-by-iam)' "$doc"
  grep -qF 'A detection control for the CI identities' "$doc"
  grep -qF 'Per-secret grants' "$doc"
}

@test "README: CI applies after approval, a Break-glass section, and no \"never from CI\"" {
  run ! grep -qiF 'never from CI' "$ROOT/README.md"
  run ! grep -qF 'never runs' "$ROOT/README.md"
  grep -qx '## Applying' "$ROOT/README.md"
  grep -qx '### Break-glass' "$ROOT/README.md"
  grep -qF '](docs/operations/ci-applies.md)' "$ROOT/README.md"
}

@test "github-identity.md 6.8 covers the five gaps of L4.8" {
  s="$(section "$NEWDIR/github-identity.md" '^### 6\.8 ')"
  for phrase in 'Why the plan file is deleted' 'Check the variable names afterwards' 'How to undo' \
    "The env file's variables" 'The `remove_default_node_pool` warning'; do
    grep -qF -- "**${phrase}" <<<"$s" || { echo "6.8 lacks: ${phrase}"; return 1; }
  done
  grep -qF '](README.md#the-env-file-and-the-private-folder)' <<<"$s"
  grep -qF '](ci-applies.md#' <<<"$s"
}

@test "the by-hand env-root applies point at the CI flow, and the bootstrap READMEs name their CI identities" {
  for f in "$NEWDIR/opentofu.md" "$NEWDIR/github-identity.md" "$ROOT/docs/hardening-runbook.md" "$ROOT/docs/production-runbook.md"; do
    grep -qF 'ci-applies.md#step-' "$f" || { echo "no pointer to the CI flow in $f"; return 1; }
    grep -qF 'stay valid' "$f" || { echo "no 'stay valid' line in $f"; return 1; }
  done
  run ! grep -qF 'grants its own planner' "$ROOT/bootstrap/README.md" "$ROOT/bootstrap/prod/README.md"
  grep -qF 'tofu-applier' "$ROOT/bootstrap/README.md"
  grep -qF 'tofu-applier' "$ROOT/bootstrap/prod/README.md"
  grep -qF '`bootstrap` output `applier_service_account`' "$ROOT/docs/ci-identity-runbook.md"
  run ! grep -qF 'envs/apps output -raw CI_' "$ROOT/docs/ci-identity-runbook.md"
}

@test "the secrets nothing reads are listed for deletion, and the computed prod counts are marked" {
  for f in "$NEWDIR/ci-applies.md" "$ROOT/docs/ci-identity-runbook.md"; do
    grep -qF 'delete them after rollout step 2b, once no state address holds' "$f" || { echo "no removal line in $f"; return 1; }
  done
  [ "$(grep -cF 'computed from the config, not yet observed in a real plan' "$ROOT/docs/production-runbook.md")" -ge 2 ]
  [ "$(grep -cF 'computed from the config, not yet observed in a real plan' "$NEWDIR/ci-applies.md")" -ge 2 ]
}

# usage: list_len <file> <local name>: the number of quoted items in that one-line list local
list_len() { grep -E "^ +${2} += \[" "$1" | grep -oE '"[^"]*"' | wc -l; }

# usage: imports <imports.tf>: the number of resource instances its import blocks import
imports() {
  local f="$1" n=0 fe
  while IFS= read -r fe; do
    case "$fe" in
      *local.planner_import*) n=$((n + 1)) ;;
      *local.planner_project_roles*) n=$((n + $(list_len "$f" planner_project_roles))) ;;
      *) echo "unknown for_each: $fe" >&2; return 1 ;;
    esac
  done < <(awk '/^import \{/ {on = 1} on && /for_each/ {print; on = 0}' "$f")
  printf '%s\n' "$n"
}

# usage: applier_adds <roles json>: the gcp-ci-applier resources for that root (single resources plus one per role)
applier_adds() {
  local single per
  single="$(awk '/^resource "/ {r = 1; fe = 0; next} r && /^  for_each/ {fe = 1} r && /^}/ {if (!fe) n++; r = 0} END {print n}' "$ROOT/modules/gcp-ci-applier/main.tf")"
  per="$(jq '(.project_roles | length) + (.iam_admin_roles | length) + (.billing_roles | length)' "$1")"
  printf '%s\n' "$((single + per))"
}

# usage: para <file> <start> <end>: the lines from the one starting with <start> up to (not including) <end>
para() { awk -v a="$2" -v b="$3" 'index($0, b) == 1 && on {exit} index($0, a) == 1 {on = 1} on' "$1"; }

@test "the rollout counts are derived from the code: 2a imports, 2b forgets, 2c and prod adds" {
  doc="$NEWDIR/ci-applies.md"
  imp="$(imports "$ROOT/bootstrap/imports.tf")"
  [ "$imp" -gt 0 ]
  adds="$(applier_adds "$ROOT/modules/gcp-ci-applier/roles/apps.json")"
  s2a="$(para "$doc" '**2a.' '**2b.')"
  s2b="$(para "$doc" '**2b.' '**2c.')"
  s2c="$(para "$doc" '**2c.' '**2d.')"
  grep -qF "Plan: ${imp} to import, 0 to add, 1 to change, 0 to destroy." <<<"$s2a" || { echo "2a: not ${imp} to import"; return 1; }
  grep -qF "Resources: ${imp} imported, 0 added, 1 changed, 0 destroyed." <<<"$s2a"
  grep -qF "Plan: 0 to add, 0 to change, 0 to destroy, ${imp} to forget." <<<"$s2b" || { echo "2b: not ${imp} to forget"; return 1; }
  grep -qF "Resources: 0 added, 0 changed, 0 destroyed, ${imp} forgotten." <<<"$s2b"
  grep -qF "Plan: ${adds} to add, 1 to change, 0 to destroy." <<<"$s2c" || { echo "2c: not ${adds} to add"; return 1; }
  grep -qF "Resources: ${adds} added, 1 changed, 0 destroyed." <<<"$s2c"
  apis="$(grep -E '^  for_each = toset\(\[' "$ROOT/bootstrap/prod/main.tf" | grep -oE '"[^"]*"' | wc -l)"
  prod="$((apis + 3 + imp + 1 + 1 + $(applier_adds "$ROOT/modules/gcp-ci-applier/roles/prod.json")))"
  grep -qF "Plan: ${prod} to add, 0 to change, 0 to destroy." <<<"$(section "$doc" '^### Step 5: ')" || { echo "step 5: not ${prod}"; return 1; }
  grep -qF "Plan: ${prod} to add, 0 to change, 0 to destroy." "$ROOT/docs/production-runbook.md"
  grep -qF "Resources: ${prod} added, 0 changed, 0 destroyed." "$ROOT/docs/production-runbook.md"
}
