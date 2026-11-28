# Test-only: tests/ci-plan-encrypted.bats plans this offline into an encrypted plan. No provider.
# The passphrase is a TEST-ONLY DUMMY, not a secret.
terraform {
  backend "local" {}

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

resource "terraform_data" "fixture" {
  input = "fixture"
}
