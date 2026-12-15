# The only file that differs from envs/cloud. It points the AWS provider at a local Moto
# emulator with fake credentials, so this environment can never reach a real AWS account.
# main.tf, variables.tf, outputs.tf and versions.tf are symlinks to ../cloud, so the
# emulator always applies exactly the same modules and wiring as the cloud environment.

variable "emulator_url" {
  description = "URL of the local Moto server."
  type        = string
  default     = "http://127.0.0.1:5555"

  validation {
    condition     = can(regex("^http://(127\\.0\\.0\\.1|localhost):[0-9]+$", var.emulator_url))
    error_message = "emulator_url must be a local address (127.0.0.1 or localhost)."
  }
}

provider "aws" {
  region = var.region

  # Fixed fake credentials: if an endpoint were ever missed, a real AWS call would be rejected.
  access_key = "test"
  secret_key = "test"

  # Fail fast: the emulator does not implement every call, and the default retries look like a hang.
  max_retries = 2

  skip_credentials_validation = true
  skip_metadata_api_check     = true
  s3_use_path_style           = true

  endpoints {
    ec2            = var.emulator_url
    eks            = var.emulator_url # unused (enable_eks=false), pinned so no EKS call can ever leave the machine
    iam            = var.emulator_url
    kms            = var.emulator_url
    logs           = var.emulator_url
    s3             = var.emulator_url
    secretsmanager = var.emulator_url
    ssm            = var.emulator_url
    sts            = var.emulator_url
  }

  default_tags {
    tags = {
      Project     = var.project
      Environment = var.environment
      ManagedBy   = "terraform"
      Target      = "moto-emulator"
    }
  }
}
