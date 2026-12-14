variable "name" {
  description = "Name prefix for all resources, e.g. nolas-dev."
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{1,20}$", var.name))
    error_message = "name must be 2-21 chars: lowercase letters, digits, hyphens, starting with a letter."
  }
}

variable "vpc_cidr" {
  description = "CIDR block of the VPC."
  type        = string

  validation {
    condition     = can(cidrhost(var.vpc_cidr, 0))
    error_message = "vpc_cidr must be a valid CIDR block."
  }
}

variable "azs" {
  description = "Exactly two availability zones to spread subnets over, e.g. [\"eu-central-1a\", \"eu-central-1b\"]."
  type        = list(string)

  validation {
    condition     = length(var.azs) == 2 && length(distinct(var.azs)) == 2
    error_message = "Use exactly 2 distinct availability zones."
  }
}

variable "public_subnet_cidrs" {
  description = "One CIDR per AZ for public subnets (load balancers, NAT gateway)."
  type        = list(string)
}

variable "private_subnet_cidrs" {
  description = "One CIDR per AZ for private subnets (nodes, runner host)."
  type        = list(string)
}

variable "flow_log_retention_days" {
  description = "Retention for VPC flow logs in CloudWatch Logs."
  type        = number
  default     = 14
}

variable "tags" {
  description = "Extra tags for every resource."
  type        = map(string)
  default     = {}
}

check "subnet_counts_match_azs" {
  assert {
    condition = (
      length(var.public_subnet_cidrs) == length(var.azs) &&
      length(var.private_subnet_cidrs) == length(var.azs)
    )
    error_message = "Provide exactly one public and one private subnet CIDR per AZ."
  }
}
