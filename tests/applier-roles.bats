#!/usr/bin/env bats
# The applier's role lists (modules/gcp-ci-applier/roles/<root>.json) against each root's module tree. Offline.
# Why each role is there: docs/operations/ci-applier-roles.md.

bats_require_minimum_version 1.5.0

# Every role reference in the trees that is not a "roles/..." literal, as "<file>: <expression>", with what it
# grants in the JSON form. "-" means nothing beyond the literals the test already extracts.
declare -gA NONLITERAL=(
  # iterates local.roles, whose literals are extracted
  ["modules/gcp-node-sa/main.tf: var.use_default_node_role ? [\"roles/container.defaultNodeServiceAccount\"] : ["]="-"
  ["modules/gcp-node-sa/main.tf: each.value"]="-"
  # the proxy-only subnet's role (ACTIVE), not an IAM role
  ["modules/gcp-network/main.tf: \"ACTIVE\""]="-"
  # the custom branch is off in both roots (create_custom_connect_role = false); the default is a literal
  ["modules/gcp-github-wif/main.tf: var.create_custom_connect_role ? \"projects/\${var.project_id}/roles/\${google_project_iam_custom_role.connect[0].role_id}\" : var.deployer_cluster_role"]="-"
  ["modules/gcp-github-wif/main.tf: local.cluster_role"]="-"
  # prod's deployers and drift readers hold the custom connect role
  ["envs/prod/main.tf: module.connect_role.role_name"]='projects/${project_id}/roles/gkeDnsConnect'
)

setup() {
  ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  ROLES="$ROOT/modules/gcp-ci-applier/roles"
}

# usage: tree <root>: the .tf files of envs/<root> and every module it calls, transitively, planner excluded
tree() {
  local -a todo=("envs/$1") seen=()
  local d s
  while [ "${#todo[@]}" -gt 0 ]; do
    d="${todo[0]}"
    todo=("${todo[@]:1}")
    [[ " ${seen[*]} " == *" $d "* ]] && continue
    seen+=("$d")
    ls "$ROOT/$d"/*.tf | sed "s|^$ROOT/||"
    while read -r s; do
      s="$(realpath -m --relative-to="$ROOT" "$ROOT/$d/$s")"
      [ "$s" = modules/gcp-ci-planner ] || todo+=("$s")
    done < <(sed -nE 's|^[[:space:]]*source[[:space:]]*=[[:space:]]*"(\.\.?/[^"]+)".*|\1|p' "$ROOT/$d"/*.tf)
  done
}

# usage: found <root>: every role the tree grants, one per line, sorted
found() {
  local f line key
  cd "$ROOT"
  {
    tree "$1" | xargs grep -ohE '"roles/[A-Za-z0-9_.]+"' | tr -d '"'
    while IFS= read -r line; do
      f="${line%%:*}"
      key="$f: $(sed -E 's/^[^=]*=[[:space:]]*//; s/[[:space:]]+$//' <<<"${line#*:}")"
      if [ -z "${NONLITERAL[$key]+x}" ]; then
        printf 'UNMAPPED %s\n' "$key"
      elif [ "${NONLITERAL[$key]}" != "-" ]; then
        printf '%s\n' "${NONLITERAL[$key]}"
      fi
    done < <(tree "$1" | xargs grep -HE '^[[:space:]]*[a-z_]*roles?[[:space:]]*=' |
      grep -vE '=[[:space:]]*("roles/[A-Za-z0-9_.]+"|true|false)[[:space:]]*$')
  } | LC_ALL=C sort -u
}

@test "each JSON parses and has exactly the five keys" {
  for r in apps prod; do
    run jq -e 'keys == ["billing_roles", "grantable_roles", "iam_admin_roles", "project_roles", "resource_conditions"]' "$ROLES/$r.json"
    [ "$status" -eq 0 ] || { echo "$r.json: bad JSON or keys"; return 1; }
  done
}

@test "the tree walk finds the modules and never the planner" {
  run tree prod
  [[ "$output" == *modules/gcp-gke-connect-role/main.tf* ]]
  [[ "$output" == *modules/gcp-node-sa/variables.tf* ]]
  [[ "$output" != *gcp-ci-planner* ]]
}

@test "grantable_roles equals the roles granted under each root's tree" {
  for r in apps prod; do
    want="$(found "$r")"
    if grep -q '^UNMAPPED ' <<<"$want"; then
      echo "$r: unmapped non-literal role reference(s), add them to NONLITERAL:"
      grep '^UNMAPPED ' <<<"$want"
      return 1
    fi
    have="$(jq -r '.grantable_roles[]' "$ROLES/$r.json" | LC_ALL=C sort -u)"
    missing="$(LC_ALL=C comm -23 <(printf '%s\n' "$want") <(printf '%s\n' "$have"))"
    extra="$(LC_ALL=C comm -13 <(printf '%s\n' "$want") <(printf '%s\n' "$have"))"
    [ -z "$missing" ] || { echo "$r: missing from grantable_roles: $missing"; return 1; }
    [ -z "$extra" ] || { echo "$r: extra in grantable_roles: $extra"; return 1; }
  done
}

@test "no list holds roles/owner or roles/editor" {
  for r in apps prod; do
    run jq -r '(.project_roles + .iam_admin_roles + .grantable_roles + .billing_roles + (.resource_conditions | keys))[]' "$ROLES/$r.json"
    ! grep -qxE 'roles/(owner|editor)' <<<"$output" || { echo "$r: owner or editor"; return 1; }
  done
}

@test "grantable_roles holds no state-bucket, KMS-admin or IAM-admin role" {
  for r in apps prod; do
    bad="$(jq -r '.grantable_roles[]' "$ROLES/$r.json" |
      grep -xE 'roles/storage\.(admin|objectAdmin)|roles/cloudkms\.admin|roles/iam\..*Admin' || true)"
    [ -z "$bad" ] || { echo "$r: not grantable: $bad"; return 1; }
  done
}

@test "every KMS or Storage admin role is resource-scoped, never to the state backend" {
  for r in apps prod; do
    for role in $(jq -r '(.project_roles + .iam_admin_roles)[] | select(test("^roles/(cloudkms|storage)\\..*[Aa]dmin"))' "$ROLES/$r.json"); do
      cel="$(jq -r --arg k "$role" '.resource_conditions[$k] // empty' "$ROLES/$r.json")"
      [ -n "$cel" ] || { echo "$r: $role has no resource condition"; return 1; }
      ! grep -qiE 'state|tofu-state' <<<"$cel" || { echo "$r: $role names the state backend"; return 1; }
    done
  done
}

@test "only the known placeholders appear" {
  for r in apps prod; do
    bad="$(grep -oE '\$\{[^}]*\}' "$ROLES/$r.json" | grep -vxE '\$\{(project_id|region)\}' || true)"
    [ -z "$bad" ] || { echo "$r: unknown placeholder(s): $bad"; return 1; }
  done
}
