# shellcheck shell=bash
# Sourced by scripts/ci-plan.sh, scripts/ci-plan-policy.sh and scripts/ci-apply.sh.
#
# SAFE_ADDR_JQ: a jq def both scripts prepend to their program. `safe_addr` makes an address safe for the public
# summary: every TF_VAR_* value (except region and zone) and every REDACT_* value becomes ***, longest first, and
# every other character outside [A-Za-z0-9_.:/"[]=@+-] becomes ?, so no `#`, backtick, `<`, `>`, `&` or newline can
# survive to start a workflow command or markdown. Addresses go only to the summary file, in a fenced text block.
# shellcheck disable=SC2016,SC2034
SAFE_ADDR_JQ='
  def safe_addr:
    def clean: gsub("[^A-Za-z0-9_.:/\"\\[\\]=@+-]"; "?");
    def red($v): if ($v | length) == 0 then clean else split($v[0]) | map(red($v[1:])) | join("***") end;
    red([$ENV | to_entries[]
      | select(((.key | test("^TF_VAR_")) and .key != "TF_VAR_region" and .key != "TF_VAR_zone") or (.key | test("^REDACT_")))
      | .value | select(length > 0)] | sort_by(-length));
'
#
# redact: stdin to stdout, replacing every TF_VAR_* value (except region and zone) and every REDACT_* value with
# *** by literal match, longest first.
redact() {
  awk '
    BEGIN {
      for (k in ENVIRON) {
        if (((k ~ /^TF_VAR_/ && k != "TF_VAR_region" && k != "TF_VAR_zone") || k ~ /^REDACT_/) && ENVIRON[k] != "") v[++n] = ENVIRON[k]
      }
      for (i = 2; i <= n; i++) { x = v[i]; for (j = i - 1; j >= 1 && length(v[j]) < length(x); j--) v[j + 1] = v[j]; v[j + 1] = x }
    }
    {
      line = $0
      for (i = 1; i <= n; i++) {
        out = ""
        while ((p = index(line, v[i])) > 0) { out = out substr(line, 1, p - 1) "***"; line = substr(line, p + length(v[i])) }
        line = out line
      }
      print line
    }'
}
#
# mask_json: CI_MASK_JSON names environment variables (space-separated) that hold JSON, such as TF_VAR_services.
# Every string and number leaf in them, and the owner and the repo of every leaf shaped <owner>/<repo> (and the
# escaped forms of a dotted one), is registered with ::add-mask:: and exported as REDACT_LEAF_<n> for redact() and
# safe_addr. ::add-mask:: lasts only for its job, so every job that prints anything calls this before tofu runs.
# The value is read from the environment and never echoed; a parse failure prints no value and exits 1.
mask_json() {
  local name leaf out n=0
  for name in ${CI_MASK_JSON:-}; do
    out="$(printenv "$name" | jq -r '
      [.. | scalars | select(type == "string" or type == "number") | tostring | split("\n")[] | select(length > 0)] as $l
      | ($l + [$l[] | select(test("^[^/]+/[^/]+$")) | split("/")[]]) as $m
      | ($m + [$m[] | select(contains(".")) | (gsub("\\."; "\\."), gsub("\\."; "\\\\."))]) | unique | .[]' 2>/dev/null)" ||
      { echo "::error::${name} is not valid JSON"; exit 1; }
    while IFS= read -r leaf; do
      [[ -n "$leaf" ]] || continue
      echo "::add-mask::${leaf}"
      n=$((n + 1))
      export "REDACT_LEAF_${n}=${leaf}"
    done <<<"$out"
  done
}
#
# error_clauses: a tofu log on stdin; prints at most 20 lines "Error: <clause>[ (Error NNN)]", one per line that
# starts with "Error: " (or "│ Error: "). The clause is the headline up to its first ": ", so the API detail after it
# (resource paths, numeric ids, IPs, emails) never prints; an "Error NNN" code anywhere in the line is kept. The line
# goes through redact() first, and every character outside safe_addr's set plus space, comma, parentheses, * and '
# becomes ?, so no backtick, `#`, `<`, `>` or `&` survives into a fenced block.
error_clauses() {
  redact | sed -nE 's/^(│ )?Error: //p' | head -n 20 | jq -Rr '
    ([capture("Error (?<c>[0-9]{3})").c][0]) as $c
    | "Error: " + (split(": ")[0] | gsub("[^A-Za-z0-9_.:/\"\\[\\]=@+, ()*'"'"'-]"; "?"))
      + (if $c then " (Error \($c))" else "" end)'
}
