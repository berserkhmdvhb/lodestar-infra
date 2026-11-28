# shellcheck shell=bash
# Sourced by scripts/ci-plan.sh and scripts/ci-plan-policy.sh.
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
