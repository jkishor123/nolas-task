variable "project" {
  description = "Project name, the first part of every resource name."
  type        = string
  default     = "nolas"
}

variable "environment" {
  description = "Environment name. It becomes part of every name and the state key prefix."
  type        = string

  validation {
    condition     = contains(["dev", "prod"], var.environment)
    error_message = "environment must be dev or prod."
  }
}

variable "region" {
  description = "AWS region."
  type        = string
  default     = "eu-central-1"
}

variable "azs" {
  description = "Exactly two availability zones."
  type        = list(string)
}

variable "vpc_cidr" {
  description = "VPC CIDR. Use a different range per environment."
  type        = string
}

variable "public_subnet_cidrs" {
  description = "One public subnet CIDR per AZ."
  type        = list(string)
}

variable "private_subnet_cidrs" {
  description = "One private subnet CIDR per AZ."
  type        = list(string)
}

variable "operator_principal_arns" {
  description = "IAM roles or users (for example an SSO role) that may assume the operator role, with MFA."
  type        = list(string)
}

variable "github_repository" {
  description = "GitHub repository (owner/name) whose workflows may assume the CI role."
  type        = string
}

variable "ci_subjects" {
  description = "OIDC subject suffixes allowed for CI, for example ref:refs/heads/main."
  type        = list(string)
  default     = ["ref:refs/heads/main"]
}

variable "state_bucket_name" {
  description = "Globally unique name of the state bucket for this environment."
  type        = string
}

variable "runner_instance_type" {
  description = "Instance type of the CI runner host."
  type        = string
  default     = "t3.small"
}

variable "runner_detailed_monitoring" {
  description = "Detailed monitoring for the runner host. Leave on; the local emulator run turns it off because Moto cannot do it."
  type        = bool
  default     = true
}

variable "runner_user_data" {
  description = "Overrides the runner host cloud-init. Empty means use host/cloud-init.yaml."
  type        = string
  default     = ""
}
