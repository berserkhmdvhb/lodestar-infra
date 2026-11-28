variable "project_id" {
  type        = string
  description = "Project that holds the applier service account."
}

variable "project_number" {
  type        = string
  description = "Numeric project number (digits only); it appears in the principal member strings."

  validation {
    condition     = can(regex("^[0-9]+$", var.project_number))
    error_message = "project_number must be digits only."
  }
}

variable "github_repository" {
  type        = string
  description = "This repository as owner/repo."

  validation {
    condition     = can(regex("^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$", var.github_repository))
    error_message = "github_repository must look like owner/repo and use only letters, digits, dot, underscore and hyphen."
  }
}

variable "github_owner_id" {
  type        = string
  description = "Numeric GitHub owner ID (digits only)."

  validation {
    condition     = can(regex("^[0-9]+$", var.github_owner_id))
    error_message = "github_owner_id must be digits only."
  }
}

variable "github_repo_id" {
  type        = string
  description = "Numeric ID of this repository (digits only)."

  validation {
    condition     = can(regex("^[0-9]+$", var.github_repo_id))
    error_message = "github_repo_id must be digits only."
  }
}

variable "sub_claim_prefix" {
  type        = string
  description = "This repository's immutable OIDC subject prefix: repo:<owner>@<owner_id>/<repo>@<repo_id>. Never include a suffix."

  validation {
    condition     = startswith(var.sub_claim_prefix, "repo:") && !endswith(var.sub_claim_prefix, ":") && !strcontains(var.sub_claim_prefix, ":environment")
    error_message = "sub_claim_prefix must start with \"repo:\", not end with \":\" and not contain \":environment\"."
  }
}

variable "pool_id" {
  type        = string
  description = "ID of the workload identity pool created by gcp-ci-planner."
  default     = "github-infra"
}

variable "root" {
  type        = string
  description = "The root this applier serves; the GitHub environment is infra-apply-<root>."

  validation {
    condition     = contains(["apps", "prod"], var.root)
    error_message = "root must be \"apps\" or \"prod\"."
  }
}

variable "project_roles" {
  type        = list(string)
  description = "Project roles without IAM-granting power, derived from the resource types the root manages."
}

variable "iam_admin_roles" {
  type        = list(string)
  description = "Project roles that can change IAM; each binding is limited by a condition to grantable_roles."
}

variable "grantable_roles" {
  type        = list(string)
  description = "The only roles the applier may grant or revoke through its iam_admin_roles bindings."

  validation {
    condition     = alltrue([for r in var.grantable_roles : can(regex("^[A-Za-z0-9_./-]+$", r))])
    error_message = "grantable_roles may only contain letters, digits and _ . / -."
  }
}

variable "state_bucket" {
  type        = string
  description = "State bucket; the applier gets object admin on it (for the lock)."
}

variable "state_kms_key_id" {
  type        = string
  description = "Full id of the Cloud KMS key that encrypts state and plans."
}

variable "billing_account" {
  type        = string
  description = "Billing account ID (XXXXXX-XXXXXX-XXXXXX); used only when billing_roles is not empty."
}

variable "billing_roles" {
  type        = list(string)
  description = "Roles on the billing account (may be empty)."
}

variable "provider_id" {
  type        = string
  description = "ID of the applier OIDC provider (default lodestar-infra-apply-<root>)."
  default     = null
}
