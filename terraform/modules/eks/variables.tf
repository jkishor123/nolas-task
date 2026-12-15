variable "name" {
  description = "Name prefix and EKS cluster name, e.g. nolas-dev. The iam-access module is given the same name for its operator policy."
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{1,20}$", var.name))
    error_message = "name must be 2-21 chars: lowercase letters, digits, hyphens, starting with a letter."
  }
}

variable "kubernetes_version" {
  description = "Kubernetes minor version, for example 1.36. Check it against the versions EKS currently supports before applying; this module cannot know."
  type        = string

  validation {
    condition     = can(regex("^1\\.[0-9]{2}$", var.kubernetes_version))
    error_message = "kubernetes_version must look like 1.36."
  }
}

variable "vpc_id" {
  description = "VPC the cluster lives in (from the network module)."
  type        = string
}

variable "vpc_cidr" {
  description = "CIDR of that VPC. Nodes may reach DNS inside it."
  type        = string

  validation {
    condition     = can(cidrhost(var.vpc_cidr, 0))
    error_message = "vpc_cidr must be a valid CIDR block."
  }
}

variable "private_subnet_ids" {
  description = "Private subnets for the control plane network interfaces and the nodes: exactly one per availability zone, two zones."
  type        = list(string)

  validation {
    condition     = length(var.private_subnet_ids) == 2
    error_message = "Provide exactly 2 private subnets (one per availability zone)."
  }
}

variable "public_access_cidrs" {
  description = "Source ranges allowed to reach the PUBLIC Kubernetes API endpoint. Empty (the default) keeps the endpoint private only. A range that would open it to everyone is rejected."
  type        = list(string)
  default     = []

  validation {
    condition     = alltrue([for c in var.public_access_cidrs : can(cidrhost(c, 0)) && tonumber(split("/", c)[1]) >= 8])
    error_message = "Each entry must be a valid CIDR with a prefix of /8 or longer. 0.0.0.0/0 is not allowed."
  }
}

variable "node_instance_types" {
  description = "Instance types of the managed node group."
  type        = list(string)
  default     = ["t3.medium"]
}

variable "node_min_size" {
  description = "Minimum number of nodes."
  type        = number
  default     = 2
}

variable "node_max_size" {
  description = "Maximum number of nodes."
  type        = number
  default     = 4
}

variable "node_desired_size" {
  description = "Initial number of nodes. Terraform ignores later changes to it so an autoscaler can own the value."
  type        = number
  default     = 2
}

variable "node_disk_size_gb" {
  description = "Size of each node's encrypted root volume."
  type        = number
  default     = 30
}

variable "log_retention_days" {
  description = "Retention of the control-plane logs in CloudWatch Logs."
  type        = number
  default     = 14
}

variable "operator_role_arn" {
  description = "Role humans assume (iam-access output). Becomes a cluster administrator of THIS cluster."
  type        = string

  validation {
    condition     = can(regex("^arn:aws:iam::[0-9]{12}:role/.+$", var.operator_role_arn))
    error_message = "operator_role_arn must be an IAM role ARN."
  }
}

variable "ci_role_arn" {
  description = "Role the CI pipeline assumes (iam-access output). May edit workloads only in ci_namespaces."
  type        = string

  validation {
    condition     = can(regex("^arn:aws:iam::[0-9]{12}:role/.+$", var.ci_role_arn))
    error_message = "ci_role_arn must be an IAM role ARN."
  }
}

variable "ci_namespaces" {
  description = "Namespaces the CI role may deploy into. Never the whole cluster."
  type        = list(string)
  default     = ["mailer"]

  validation {
    condition     = length(var.ci_namespaces) > 0 && alltrue([for n in var.ci_namespaces : can(regex("^[a-z0-9]([-a-z0-9]*[a-z0-9])?$", n))])
    error_message = "Provide at least one valid namespace name; wildcards are not allowed."
  }
}

variable "app_role_arn" {
  description = "Role for the application (iam-access output), bound to a service account by a Pod Identity association."
  type        = string

  validation {
    condition     = can(regex("^arn:aws:iam::[0-9]{12}:role/.+$", var.app_role_arn))
    error_message = "app_role_arn must be an IAM role ARN."
  }
}

variable "app_namespace" {
  description = "Namespace of the application's service account."
  type        = string
  default     = "mailer"
}

variable "app_service_account" {
  description = "Service account the application pods run as. Only this account receives the app role's credentials."
  type        = string
  default     = "mailer"
}

variable "tags" {
  description = "Extra tags for every resource."
  type        = map(string)
  default     = {}
}
