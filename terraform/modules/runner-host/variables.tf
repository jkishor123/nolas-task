variable "name" {
  description = "Name prefix, e.g. nolas-dev."
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{1,20}$", var.name))
    error_message = "name must be 2-21 chars: lowercase letters, digits, hyphens, starting with a letter."
  }
}

variable "vpc_id" {
  description = "VPC the host lives in."
  type        = string
}

variable "subnet_id" {
  description = "PRIVATE subnet for the host. It reaches the internet only through the NAT gateway."
  type        = string
}

variable "instance_type" {
  description = "EC2 instance type."
  type        = string
  default     = "t3.small"
}

variable "root_volume_gb" {
  description = "Size of the encrypted root volume."
  type        = number
  default     = 30

  validation {
    condition     = var.root_volume_gb >= 20 && var.root_volume_gb <= 200
    error_message = "root_volume_gb must be between 20 and 200."
  }
}

variable "user_data" {
  description = "cloud-init user data (from host/cloud-init.yaml). A change replaces the instance."
  type        = string
  default     = ""
}

variable "detailed_monitoring" {
  description = "Enable EC2 detailed (1-minute) monitoring."
  type        = bool
  default     = true
}

variable "kms_key_arn" {
  description = "Optional customer-managed KMS key for the root volume. Null uses the AWS-managed EBS key."
  type        = string
  default     = null
}

variable "tags" {
  description = "Extra tags for every resource."
  type        = map(string)
  default     = {}
}
