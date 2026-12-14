variable "name" {
  description = "Name prefix for all resources, e.g. nolas-dev."
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{1,20}$", var.name))
    error_message = "name must be 2-21 chars: lowercase letters, digits, hyphens, starting with a letter."
  }
}

variable "operator_principal_arns" {
  description = "IAM users or roles (for example your SSO role) allowed to assume the operator role. MFA is required. The account root is not allowed."
  type        = list(string)

  validation {
    condition     = length(var.operator_principal_arns) > 0
    error_message = "Provide at least one operator principal."
  }

  validation {
    condition     = alltrue([for a in var.operator_principal_arns : can(regex("^arn:aws:iam::[0-9]{12}:(user|role)/.+$", a))])
    error_message = "Each operator principal must be an IAM user or role ARN. The account root is not allowed."
  }
}

variable "github_repository" {
  description = "GitHub repository allowed to assume the CI role, as owner/name."
  type        = string

  validation {
    condition     = can(regex("^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$", var.github_repository))
    error_message = "github_repository must look like owner/name, with no wildcards."
  }
}

variable "ci_subjects" {
  description = "Exact OIDC subject suffixes allowed for CI, for example ref:refs/heads/main or environment:prod. No wildcards."
  type        = list(string)
  default     = ["ref:refs/heads/main"]

  validation {
    condition     = length(var.ci_subjects) > 0 && alltrue([for s in var.ci_subjects : !strcontains(s, "*")])
    error_message = "Provide at least one subject and do not use wildcards."
  }
}

variable "state_bucket_arn" {
  description = "ARN of the S3 bucket that holds Terraform state."
  type        = string

  validation {
    condition     = can(regex("^arn:aws:s3:::[a-z0-9.-]{3,63}$", var.state_bucket_arn))
    error_message = "state_bucket_arn must be an S3 bucket ARN (no object path)."
  }
}

variable "state_key_prefix" {
  description = "Prefix inside the state bucket that this environment may use, for example dev."
  type        = string

  validation {
    condition     = can(regex("^[a-z0-9][a-z0-9/_-]*$", var.state_key_prefix))
    error_message = "state_key_prefix must be a simple path such as dev or team/dev."
  }
}

variable "cluster_name" {
  description = "Name of the EKS cluster the operator may describe."
  type        = string
}

variable "app_secret_arns" {
  description = "Secrets Manager ARNs the application role may read. Nothing else is granted."
  type        = list(string)

  validation {
    condition     = length(var.app_secret_arns) > 0 && alltrue([for a in var.app_secret_arns : can(regex("^arn:aws:secretsmanager:[a-z0-9-]+:[0-9]{12}:secret:.+$", a))])
    error_message = "Provide at least one Secrets Manager secret ARN (no wildcards for the whole account)."
  }
}

variable "tags" {
  description = "Extra tags for every resource."
  type        = map(string)
  default     = {}
}
