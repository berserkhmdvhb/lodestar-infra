# shellcheck shell=bash
# Sourced by scripts/ci-plan.sh and scripts/ci-plan-policy.sh.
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
