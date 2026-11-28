#!/usr/bin/env bats
# The applier's role lists (modules/gcp-ci-applier/roles/<root>.json) against each root's module tree. Offline.
# Why each role is there: docs/operations/ci-applier-roles.md.

bats_require_minimum_version 1.5.0

# Every IAM grant resource type that may appear in a tree, and the iam_admin_roles entry whose binding grants
# through it. "-" means no applier role administers it (the type is switched off in the root that calls it).
declare -gA IAM_TYPE=(
  ["google_project_iam_member"]="roles/resourcemanager.projectIamAdmin"
  ["google_service_account_iam_member"]="roles/iam.serviceAccountAdmin"
  ["google_kms_crypto_key_iam_member"]="roles/cloudkms.admin"
  ["google_secret_manager_secret_iam_member"]="roles/secretmanager.admin"
  # gcp-registry is called only by envs/apps, with enabled = false, and Artifact Registry does not honour
  # modifiedGrantsByRole; the applier holds no role for it
  ["google_artifact_registry_repository_iam_member"]="-"
)

# Every role reference in the trees that is not a "roles/..." literal, keyed "<file>|<enclosing resource type, or
# - outside a resource>|<expression>", so moving a reference to another resource type leaves it unmapped. The value
# is "-" (it grants nothing by itself) or the roles it grants:
# - "@locals": the "roles/..." literals of that file's locals block;
# - "@default:<variable>": the literal default of that variable in the same module;
# - "<type>|<role>": for a module argument (no enclosing resource), the grant type it flows into, and the role.
declare -gA NONLITERAL=(
  # the list that each.value below iterates
  ["modules/gcp-node-sa/main.tf|-|var.use_default_node_role ? [\"roles/container.defaultNodeServiceAccount\"] : ["]="-"
  ["modules/gcp-node-sa/main.tf|google_project_iam_member|each.value"]="@locals"
  # the proxy-only subnet's role (ACTIVE), not an IAM role
  ["modules/gcp-network/main.tf|google_compute_subnetwork|\"ACTIVE\""]="-"
  # the custom branch is off in both roots (create_custom_connect_role = false)
  ["modules/gcp-github-wif/main.tf|-|var.create_custom_connect_role ? \"projects/\${var.project_id}/roles/\${google_project_iam_custom_role.connect[0].role_id}\" : var.deployer_cluster_role"]="-"
  # the deployer, preview and drift grants: var.deployer_cluster_role
  ["modules/gcp-github-wif/main.tf|google_project_iam_member|local.cluster_role"]="@default:deployer_cluster_role"
  # prod passes the custom connect role (defined in bootstrap/prod) into those same gcp-github-wif grants
  ["envs/prod/main.tf|-|\"projects/\${var.project_id}/roles/\${local.dns_connect_role_id}\""]='google_project_iam_member|projects/${project_id}/roles/gkeDnsConnect'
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

# usage: rolelines <root>: "<file>\t<enclosing resource type or ->\t<expression>" for every *role(s) = line
rolelines() {
  cd "$ROOT"
  tree "$1" | xargs awk '
    FNR == 1 { t = "-" }
    /^resource "/ { t = $2; gsub(/"/, "", t) }
    /^}/ { t = "-" }
    /^[[:space:]]*[a-z_]*roles?[[:space:]]*=/ {
      e = $0; sub(/^[^=]*=[[:space:]]*/, "", e); sub(/[[:space:]]+$/, "", e)
      if (e != "true" && e != "false") print FILENAME "\t" t "\t" e
    }'
}

# usage: resolve <file> <token>: the roles a NONLITERAL token stands for, one per line
resolve() {
  case "$2" in
    @locals)
      awk '/^locals \{/ { on = 1 } on && /^}/ { on = 0 } on' "$ROOT/$1" | grep -oE '"roles/[A-Za-z0-9_.]+"' | tr -d '"' ;;
    @default:*)
      awk -v v="variable \"${2#@default:}\"" 'index($0, v) == 1 { on = 1 } on && /^}/ { on = 0 } on' "$ROOT/$(dirname "$1")/variables.tf" |
        sed -nE 's/^[[:space:]]*default[[:space:]]*=[[:space:]]*"(roles\/[A-Za-z0-9_.]+)".*/\1/p' ;;
    *) printf '%s\n' "$2" ;;
  esac
}

# usage: granted <root>: "<admin role>\t<role>" for every role the tree grants, "KEY <key>" for every NONLITERAL
# key used, and "ERROR ..." lines
granted() {
  local f t e key v r
  while IFS=$'\t' read -r f t e; do
    if [[ "$e" =~ ^\"(roles/[A-Za-z0-9_.]+)\"$ ]]; then
      r="${BASH_REMATCH[1]}"
      [[ "$t" == google_*_iam_* ]] || { printf 'ERROR %s: %s outside an IAM grant\n' "$f" "$r"; continue; }
      [ -n "${IAM_TYPE[$t]+x}" ] || { printf 'ERROR unmapped IAM type %s (%s)\n' "$t" "$f"; continue; }
      [ "${IAM_TYPE[$t]}" = "-" ] || printf '%s\t%s\n' "${IAM_TYPE[$t]}" "$r"
      continue
    fi
    key="$f|$t|$e"
    [ -n "${NONLITERAL[$key]+x}" ] || { printf 'ERROR unmapped reference %s\n' "$key"; continue; }
    printf 'KEY %s\n' "$key"
    v="${NONLITERAL[$key]}"
    [ "$v" = "-" ] && continue
    if [ "$t" = "-" ]; then
      t="${v%%|*}"
      v="${v#*|}"
    fi
    [ -n "${IAM_TYPE[$t]+x}" ] || { printf 'ERROR unmapped IAM type %s (%s)\n' "$t" "$key"; continue; }
    [ "${IAM_TYPE[$t]}" = "-" ] && continue
    r="$(resolve "$f" "$v")"
    [ -n "$r" ] || { printf 'ERROR %s resolves to no role\n' "$key"; continue; }
    while read -r v; do printf '%s\t%s\n' "${IAM_TYPE[$t]}" "$v"; done <<<"$r"
  done < <(rolelines "$1")
  # an IAM grant type the tree uses but no role line reaches (for example role = var.x) is unmapped too
  while read -r t; do
    [ -n "${IAM_TYPE[$t]+x}" ] || printf 'ERROR unmapped IAM type %s\n' "$t"
  done < <(cd "$ROOT" && tree "$1" | xargs sed -nE 's/^resource "(google_[a-z_]*_iam_(member|binding|policy))".*/\1/p' | sort -u)
}

@test "each JSON parses and has exactly the five keys" {
  for r in apps prod; do
    run jq -e 'keys == ["billing_roles", "grantable_roles", "iam_admin_roles", "project_roles", "resource_conditions"]' "$ROLES/$r.json"
    [ "$status" -eq 0 ] || { echo "$r.json: bad JSON or keys"; return 1; }
  done
}

@test "the tree walk finds the modules and never the planner" {
  run tree prod
  [[ "$output" == *modules/gcp-github-wif/main.tf* ]]
  [[ "$output" != *gcp-gke-connect-role* ]]
  [[ "$output" == *modules/gcp-node-sa/variables.tf* ]]
  [[ "$output" != *gcp-ci-planner* ]]
}

@test "grantable_roles has one list per IAM admin role" {
  for r in apps prod; do
    run jq -e '(.grantable_roles | keys) == (.iam_admin_roles | sort)' "$ROLES/$r.json"
    [ "$status" -eq 0 ] || { echo "$r: grantable_roles keys differ from iam_admin_roles"; return 1; }
  done
}

@test "each binding's list equals the roles the tree grants through its resource types" {
  for r in apps prod; do
    got="$(granted "$r" | grep -v '^KEY ')"
    if grep -q '^ERROR ' <<<"$got"; then
      echo "$r:"; grep '^ERROR ' <<<"$got"
      return 1
    fi
    for admin in $(jq -r '.iam_admin_roles[]' "$ROLES/$r.json"); do
      want="$(awk -F'\t' -v a="$admin" '$1 == a { print $2 }' <<<"$got" | LC_ALL=C sort -u)"
      have="$(jq -r --arg a "$admin" '.grantable_roles[$a][]' "$ROLES/$r.json" | LC_ALL=C sort -u)"
      missing="$(LC_ALL=C comm -23 <(printf '%s\n' "$want" | sed '/^$/d') <(printf '%s\n' "$have" | sed '/^$/d'))"
      extra="$(LC_ALL=C comm -13 <(printf '%s\n' "$want" | sed '/^$/d') <(printf '%s\n' "$have" | sed '/^$/d'))"
      [ -z "$missing" ] || { echo "$r $admin: missing: $missing"; bad=1; }
      [ -z "$extra" ] || { echo "$r $admin: extra (stale): $extra"; bad=1; }
    done
    [ -z "${bad:-}" ] || return 1
    orphan="$(cut -f1 <<<"$got" | sort -u | while read -r a; do jq -e --arg a "$a" '.iam_admin_roles | index($a)' "$ROLES/$r.json" >/dev/null || printf '%s\n' "$a"; done)"
    [ -z "$orphan" ] || { echo "$r: grants through an admin role the applier lacks: $orphan"; return 1; }
  done
}

@test "every roles/ literal in a tree is counted by a grant" {
  for r in apps prod; do
    lits="$(cd "$ROOT" && tree "$r" | xargs grep -ohE '"roles/[A-Za-z0-9_.]+"' | tr -d '"' | LC_ALL=C sort -u)"
    seen="$( { granted "$r" | grep -v '^KEY ' | cut -f2; rolelines "$r" | awk -F'\t' '{ print $3 }' | tr -d '"'; } | LC_ALL=C sort -u)"
    left="$(LC_ALL=C comm -23 <(printf '%s\n' "$lits") <(printf '%s\n' "$seen"))"
    [ -z "$left" ] || { echo "$r: role literal(s) no grant accounts for: $left"; return 1; }
  done
}

@test "every NONLITERAL key is still in a tree" {
  used="$( { granted apps; granted prod; } | sed -n 's/^KEY //p' | LC_ALL=C sort -u)"
  for k in "${!NONLITERAL[@]}"; do
    grep -qxF -- "$k" <<<"$used" || { echo "stale NONLITERAL key: $k"; return 1; }
  done
}

@test "no list holds roles/owner or roles/editor" {
  for r in apps prod; do
    run jq -r '(.project_roles + .iam_admin_roles + ([.grantable_roles[]] | add // []) + .billing_roles + (.resource_conditions | keys))[]' "$ROLES/$r.json"
    [ "$status" -eq 0 ]
    ! grep -qxE 'roles/(owner|editor)' <<<"$output" || { echo "$r: owner or editor"; return 1; }
  done
}

@test "no list grants a state-bucket, KMS-admin or IAM-admin role, and the project list no impersonation, KMS, Storage or Secret Manager role" {
  for r in apps prod; do
    bad="$(jq -r '[.grantable_roles[]] | add // [] | .[]' "$ROLES/$r.json" |
      grep -xE 'roles/storage\.(admin|objectAdmin)|roles/cloudkms\.admin|roles/iam\..*Admin' || true)"
    [ -z "$bad" ] || { echo "$r: not grantable: $bad"; return 1; }
    bad="$(jq -r '.grantable_roles["roles/resourcemanager.projectIamAdmin"] // [] | .[]' "$ROLES/$r.json" |
      grep -xE 'roles/iam\.(workloadIdentityUser|serviceAccountUser|serviceAccountTokenCreator|serviceAccountKeyAdmin)|roles/(cloudkms|storage)\..*|roles/secretmanager\..*' |
      grep -vx 'roles/secretmanager.secretAccessor' || true)"
    [ -z "$bad" ] || { echo "$r: not grantable project-wide: $bad"; return 1; }
  done
}

@test "every KMS or Storage role is resource-scoped to named key rings, never the state backend" {
  for r in apps prod; do
    for role in $(jq -r '(.project_roles + .iam_admin_roles)[] | select(test("^roles/(cloudkms|storage)\\."))' "$ROLES/$r.json"); do
      cel="$(jq -r --arg k "$role" '.resource_conditions[$k] // empty' "$ROLES/$r.json")"
      [ -n "$cel" ] || { echo "$r: $role has no resource condition"; return 1; }
      ! grep -qiE 'state' <<<"$cel" || { echo "$r: $role names the state backend"; return 1; }
      # every key ring is named: == '<...>/keyRings/<ring>' or startsWith('<...>/keyRings/<ring>/cryptoKeys/')
      all="$(grep -oE '/keyRings/' <<<"$cel" | wc -l)"
      named="$(grep -oE "== '[^']*/keyRings/[a-z0-9_-]+'|startsWith\('[^']*/keyRings/[a-z0-9_-]+/cryptoKeys/'" <<<"$cel" | wc -l)"
      [ "$all" -eq "$named" ] || { echo "$r: $role has a key ring prefix that is not one named ring"; return 1; }
    done
  done
}

@test "only the known placeholders appear" {
  for r in apps prod; do
    bad="$(grep -oE '\$\{[^}]*\}' "$ROLES/$r.json" | grep -vxE '\$\{(project_id|region)\}' || true)"
    [ -z "$bad" ] || { echo "$r: unknown placeholder(s): $bad"; return 1; }
  done
}
