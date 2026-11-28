# Plan fixtures (test-only)

- `*.json`: hand-written `tofu show -json` plans for `tests/ci-plan-policy.bats`. Every attribute value is
  `SENTINEL-VALUE-DO-NOT-PRINT`, which no output may contain. `invalid.json` is broken on purpose.
- `plain/main.tf` and `encrypted/main.tf`: configs with one builtin `terraform_data` resource, a local backend and no
  provider. `tests/ci-plan-encrypted.bats` copies them to a bats temp dir and plans them there with the pinned `tofu`
  (`.tools/bin` first on PATH; a missing `tofu` fails the tests). No plan file is ever committed (`.gitignore`).
  The pbkdf2 passphrase in `encrypted/main.tf` is a **test-only dummy**, not a secret.

The shapes, as made by OpenTofu 1.13.9: the encrypted plan is one JSON object with exactly the keys
`encrypted_data`, `encryption_version` (`"v0"`) and `meta`; the plain plan is a zip (it starts with `PK\x03\x04`).
