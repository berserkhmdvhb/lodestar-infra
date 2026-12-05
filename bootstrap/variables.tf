variable "project_id" {
  type        = string
  description = "GCP project that holds the state bucket and the KMS key."
}

variable "region" {
  type        = string
  description = "Location of the bucket and the key ring."
  default     = "europe-west1"
}

variable "state_bucket_name" {
  type        = string
  description = "Globally unique name of the state bucket."

  validation {
    condition     = can(regex("^[a-z0-9][a-z0-9._-]{1,61}[a-z0-9]$", var.state_bucket_name))
    error_message = "state_bucket_name must be 3-63 characters: lowercase letters, digits, '-', '_' or '.', starting and ending with a letter or digit."
  }

  validation {
    condition     = !strcontains(var.state_bucket_name, "..")
    error_message = "state_bucket_name must not contain two consecutive dots."
  }
}

variable "kms_key_ring_name" {
  type        = string
  description = "Name of the KMS key ring."
  default     = "tofu-state"
}

variable "kms_key_name" {
  type        = string
  description = "Name of the KMS key used for OpenTofu state encryption."
  default     = "tofu-state"
}

variable "kms_rotation_period" {
  type        = string
  description = "Automatic key rotation period, in seconds (default 90 days)."
  default     = "7776000s"

  validation {
    condition     = can(regex("^[0-9]+s$", var.kms_rotation_period)) && tonumber(trimsuffix(var.kms_rotation_period, "s")) >= 86400
    error_message = "kms_rotation_period must be whole seconds with an 's' suffix (for example 7776000s) and at least 86400s (one day)."
  }
}

variable "bucket_cmek_enabled" {
  type        = bool
  description = "Also encrypt the bucket's objects with the KMS key (default encryption)."
  default     = false
}

variable "state_admins" {
  type        = list(string)
  description = "IAM members (for example a CI identity) allowed to use the bucket and the key."
  default     = []

  validation {
    condition     = !anytrue([for m in var.state_admins : contains(["allUsers", "allAuthenticatedUsers"], m)])
    error_message = "state_admins must not contain allUsers or allAuthenticatedUsers."
  }
}

variable "noncurrent_versions_kept" {
  type        = number
  description = "Newer versions that must exist before an old version may be deleted."
  default     = 20

  validation {
    condition     = var.noncurrent_versions_kept > 0
    error_message = "noncurrent_versions_kept must be positive."
  }
}

variable "noncurrent_days" {
  type        = number
  description = "Days a version must have been noncurrent before it may be deleted."
  default     = 90

  validation {
    condition     = var.noncurrent_days > 0
    error_message = "noncurrent_days must be positive."
  }
}

variable "project_number" {
  type        = string
  description = "Numeric project number (digits only); it appears in the CI principal member strings."
}

variable "billing_account" {
  type        = string
  description = "Billing account ID (XXXXXX-XXXXXX-XXXXXX); the planner reads it, the applier manages the budget on it."
}

variable "ci_github_repository" {
  type        = string
  description = "This infrastructure repository as owner/repo (the CI identities are limited to it)."
}

variable "ci_github_owner_id" {
  type        = string
  description = "Numeric GitHub owner ID of this infrastructure repository (digits only)."
}

variable "ci_github_transfer_owner_id" {
  type        = string
  description = "Second numeric GitHub owner ID admitted while this repository moves to another owner (digits only). Empty means only ci_github_owner_id."
  default     = ""

  validation {
    condition     = can(regex("^[0-9]*$", var.ci_github_transfer_owner_id))
    error_message = "ci_github_transfer_owner_id must be empty or digits only."
  }
}

variable "ci_github_repo_id" {
  type        = string
  description = "Numeric ID of this infrastructure repository (digits only)."
}

variable "ci_sub_claim_prefix" {
  type        = string
  description = "This repository's immutable OIDC subject prefix: repo:<owner>@<owner_id>/<repo>@<repo_id>."

  validation {
    condition = anytrue([for o in compact([var.ci_github_owner_id, var.ci_github_transfer_owner_id]) :
      var.ci_sub_claim_prefix == try("repo:${split("/", var.ci_github_repository)[0]}@${o}/${split("/", var.ci_github_repository)[1]}@${var.ci_github_repo_id}", "")
    ])
    error_message = "ci_sub_claim_prefix must be repo:<owner>@<owner_id>/<repo>@<repo_id>, built from ci_github_repository, the repository ID and ci_github_owner_id or ci_github_transfer_owner_id."
  }
}

variable "enable_applier" {
  type        = bool
  description = "Create the CI applier (its own pool, service account and conditioned grants)."
  default     = false
}

variable "planner_admits_apply" {
  type        = bool
  description = "Extend the planner's provider condition to admit apply.yml on main (an in-place update)."
  default     = false
}

variable "import_ci_planner" {
  type        = bool
  description = "Import the existing planner (true for the apps project, whose planner envs/apps created). False only for a project without a planner, and in the mock tests. False on the apps project fails closed: the creates conflict with the live objects, and any create under module.ci_planner is a stop."
  default     = true
}
