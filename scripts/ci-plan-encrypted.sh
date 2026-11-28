#!/usr/bin/env bash
# Exits 0 only when <plan-file> is an OpenTofu encrypted plan; 1 for a plain plan zip, an empty file or anything else.
#
# Usage: scripts/ci-plan-encrypted.sh <plan-file>
#
# The OpenTofu 1.13.9 shape (tests/fixtures/plans/encrypted.tfplan): a JSON object with exactly the keys
# "encrypted_data" (a non-empty string), "encryption_version" (a string) and "meta" (an object). A plain plan is a
# zip (it starts with "PK\x03\x04"). Nothing of the file is printed.
set -Eeuo pipefail

f="${1:?usage: ci-plan-encrypted.sh <plan-file>}"
if [[ -s "$f" ]] && jq -se '
    length == 1 and (.[0] | type == "object" and (keys == ["encrypted_data", "encryption_version", "meta"])
    and (.encrypted_data | type == "string" and length > 0)
    and (.encryption_version | type == "string") and (.meta | type == "object"))' "$f" >/dev/null 2>&1; then
  exit 0
fi
echo "::error::the plan file is not an OpenTofu encrypted plan"
exit 1
