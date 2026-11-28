# Test-only: tests/ci-plan-encrypted.bats plans this offline into a plain plan (a zip). No provider.
terraform {
  backend "local" {}
}

resource "terraform_data" "fixture" {
  input = "fixture"
}
