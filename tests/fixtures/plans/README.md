# Plan fixtures (test-only)

- `*.json`: hand-written `tofu show -json` plans for `tests/ci-plan-policy.bats`. Every attribute value is
  `SENTINEL-VALUE-DO-NOT-PRINT`, which no output may contain. `invalid.json` is broken on purpose.
- `encrypted.tfplan` and `plain.tfplan`: real plans made offline by OpenTofu 1.13.9 for
  `tests/ci-plan-encrypted.bats`, from a config with one `terraform_data` resource and no provider. The encrypted one
  used the block below; its passphrase is a **test-only dummy**, not a secret. The plain one had no `encryption` block.

```hcl
terraform {
  encryption {
    key_provider "pbkdf2" "fixture" {
      passphrase = "test-only-dummy-passphrase-not-a-secret"
    }
    method "aes_gcm" "fixture" {
      keys = key_provider.pbkdf2.fixture
    }
    plan {
      method   = method.aes_gcm.fixture
      enforced = true
    }
  }
}
```

The shapes: the encrypted plan is one JSON object with exactly the keys `encrypted_data`, `encryption_version`
(`"v0"`) and `meta`; the plain plan is a zip (it starts with `PK\x03\x04`).
