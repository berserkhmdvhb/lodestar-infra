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

# No condition uses the name any more (L6.1); kept until L6.2 removes the roots' plumbing.
# tflint-ignore: terraform_unused_declarations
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

variable "github_transfer_owner_id" {
  type        = string
  description = "Second numeric GitHub owner ID admitted during a transfer to another owner (digits only). Empty means only github_owner_id."
  default     = ""

  validation {
    condition     = var.github_transfer_owner_id == "" || can(regex("^[0-9]+$", var.github_transfer_owner_id))
    error_message = "github_transfer_owner_id must be empty or digits only."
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
    condition     = can(regex("^[A-Za-z0-9@:/._-]+$", var.sub_claim_prefix)) && startswith(var.sub_claim_prefix, "repo:") && !endswith(var.sub_claim_prefix, ":") && !strcontains(var.sub_claim_prefix, ":environment")
    error_message = "sub_claim_prefix must start with \"repo:\", use only letters, digits and @ : / . _ -, not end with \":\" and not contain \":environment\"."
  }
}

variable "pool_id" {
  type        = string
  description = "ID of the applier's own workload identity pool (never the planner's)."
  default     = "github-infra-apply"

  validation {
    condition     = can(regex("^[a-z0-9-]{4,32}$", var.pool_id))
    error_message = "pool_id must be 4 to 32 characters: lowercase letters, digits and hyphens."
  }
}

variable "pool_display_name" {
  type        = string
  description = "Display name of the applier's workload identity pool."
  default     = "GitHub Actions (infra apply)"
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

  validation {
    condition     = !contains(var.project_roles, "roles/owner") && !contains(var.project_roles, "roles/editor")
    error_message = "project_roles must not contain roles/owner or roles/editor."
  }

  validation {
    condition     = length(setintersection(toset(var.project_roles), toset(var.iam_admin_roles))) == 0
    error_message = "A role in iam_admin_roles must not also be in project_roles (the unconditioned binding would win)."
  }
}

variable "iam_admin_roles" {
  type        = list(string)
  description = "Project roles that can change IAM; each binding is limited by a condition to grantable_roles."

  validation {
    condition     = !contains(var.iam_admin_roles, "roles/owner") && !contains(var.iam_admin_roles, "roles/editor")
    error_message = "iam_admin_roles must not contain roles/owner or roles/editor."
  }
}

variable "grantable_roles" {
  type        = map(list(string))
  description = "Per iam_admin_roles entry, the only roles that binding may grant or revoke (at most 10, Google's hasOnly limit)."

  validation {
    condition     = alltrue([for r in flatten(values(var.grantable_roles)) : can(regex("^[A-Za-z0-9_./-]+$", r))])
    error_message = "grantable_roles may only contain letters, digits and _ . / -."
  }

  validation {
    condition     = !contains(flatten(values(var.grantable_roles)), "roles/owner") && !contains(flatten(values(var.grantable_roles)), "roles/editor")
    error_message = "grantable_roles must not contain roles/owner or roles/editor."
  }

  validation {
    condition     = toset(keys(var.grantable_roles)) == toset(var.iam_admin_roles)
    error_message = "grantable_roles must have exactly one list per iam_admin_roles entry."
  }

  validation {
    condition     = alltrue([for l in values(var.grantable_roles) : length(l) <= 10])
    error_message = "Each grantable_roles list may hold at most 10 roles (Google's hasOnly limit)."
  }

  validation {
    condition     = length(setintersection(toset(flatten(values(var.grantable_roles))), toset(var.iam_admin_roles))) == 0
    error_message = "grantable_roles must not contain a role in iam_admin_roles."
  }

  validation {
    condition     = !anytrue([for r in flatten(values(var.grantable_roles)) : can(regex("^roles/(iam|resourcemanager)\\..*[Aa]dmin$", r))])
    error_message = "grantable_roles must not contain an IAM or resource manager admin role."
  }

  # Project-wide, these would reach every service account, the state key or bucket, or every secret.
  validation {
    condition = !anytrue([for r in lookup(var.grantable_roles, "roles/resourcemanager.projectIamAdmin", []) : (
      contains(["roles/iam.workloadIdentityUser", "roles/iam.serviceAccountUser", "roles/iam.serviceAccountTokenCreator", "roles/iam.serviceAccountKeyAdmin"], r)
      || can(regex("^roles/(cloudkms|storage)\\.", r))
      || (can(regex("^roles/secretmanager\\.", r)) && r != "roles/secretmanager.secretAccessor")
    )])
    error_message = "The projectIamAdmin list must not hold an impersonation, Cloud KMS, Cloud Storage or Secret Manager role (only the conditioned secretAccessor)."
  }
}

variable "resource_conditions" {
  type        = map(string)
  description = "Per role, a CEL expression on resource.type/resource.name that limits the binding to this root's resources."
  default     = {}

  validation {
    condition     = length(setsubtract(toset(keys(var.resource_conditions)), setunion(toset(var.project_roles), toset(var.iam_admin_roles)))) == 0
    error_message = "Every resource_conditions key must be a role in project_roles or iam_admin_roles."
  }

  # The module wraps each value as (<value>) and, for an IAM admin role, appends && <the grant limit>. An allowlist
  # keeps a value inside its parentheses: strings hold only name characters; outside them only names, spaces,
  # parentheses and | & = ! (no comment, comma, newline or other control character). String literals are dropped
  # before parentheses are counted, so a parenthesis in a string does not count.
  validation {
    condition     = alltrue([for v in values(var.resource_conditions) : !strcontains(replace(v, "/'[A-Za-z0-9_./}{$-]*'/", ""), "'")])
    error_message = "resource_conditions strings may only contain letters, digits and _ . / $ { } -."
  }

  validation {
    condition     = alltrue([for v in values(var.resource_conditions) : can(regex("^[A-Za-z0-9_. ()|&=!]*$", replace(v, "/'[^']*'/", "")))])
    error_message = "resource_conditions may only contain names, spaces, parentheses and | & = ! outside strings."
  }

  validation {
    condition     = alltrue([for v in values(var.resource_conditions) : !strcontains(replace(v, "/'[^']*'/", ""), "'")])
    error_message = "resource_conditions must not hold an unterminated string."
  }

  validation {
    condition = alltrue([for v in values(var.resource_conditions) : (
      length(regexall("[(]", replace(v, "/'[^']*'/", ""))) == length(regexall("[)]", replace(v, "/'[^']*'/", "")))
      && alltrue([for i in range(length(replace(v, "/'[^']*'/", ""))) : length(regexall("[(]", substr(replace(v, "/'[^']*'/", ""), 0, i + 1))) >= length(regexall("[)]", substr(replace(v, "/'[^']*'/", ""), 0, i + 1)))])
    )])
    error_message = "resource_conditions must have balanced parentheses that never close the module's own."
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

  validation {
    condition     = !contains(var.billing_roles, "roles/owner") && !contains(var.billing_roles, "roles/editor")
    error_message = "billing_roles must not contain roles/owner or roles/editor."
  }
}

variable "provider_id" {
  type        = string
  description = "ID of the applier OIDC provider (default lodestar-infra-apply-<root>)."
  default     = null

  validation {
    condition     = var.provider_id == null || can(regex("^[a-z0-9-]{4,32}$", var.provider_id))
    error_message = "provider_id must be 4 to 32 characters: lowercase letters, digits and hyphens."
  }
}
