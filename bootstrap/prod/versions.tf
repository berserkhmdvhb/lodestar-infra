terraform {
  required_version = "1.13.9"

  required_providers {
    google = {
      source  = "hashicorp/google"
      version = "8.12.0"
    }
  }
}

# user_project_override and billing_project, as in envs/*: billing APIs refuse user credentials without a quota
# project (here, the CI identities' billing grants). The project must have serviceusage.googleapis.com enabled
# (see the README's prerequisites).
provider "google" {
  project               = var.project_id
  region                = var.region
  user_project_override = true
  billing_project       = var.project_id
}
