# Synthetic example values. Replace them before any real use.
environment = "dev"
azs         = ["eu-central-1a", "eu-central-1b"]

vpc_cidr             = "10.20.0.0/16"
public_subnet_cidrs  = ["10.20.0.0/24", "10.20.1.0/24"]
private_subnet_cidrs = ["10.20.10.0/24", "10.20.11.0/24"]

operator_principal_arns = ["arn:aws:iam::000000000000:role/nolas-operators"]
github_repository       = "your-org/nolas-task"
state_bucket_name       = "nolas-dev-tfstate-000000000000"

# Check against the versions EKS currently supports before any real use; this repository cannot know.
kubernetes_version = "1.36"
