# Synthetic example values. Replace them before any real use.
# Same shape as dev, different network range, state bucket and CI trust.
environment = "prod"
azs         = ["eu-central-1a", "eu-central-1b"]

vpc_cidr             = "10.30.0.0/16"
public_subnet_cidrs  = ["10.30.0.0/24", "10.30.1.0/24"]
private_subnet_cidrs = ["10.30.10.0/24", "10.30.11.0/24"]

operator_principal_arns = ["arn:aws:iam::000000000000:role/nolas-operators"]
github_repository       = "your-org/nolas-task"
ci_subjects             = ["environment:prod"] # prod deploys only from the protected GitHub environment
state_bucket_name       = "nolas-prod-tfstate-000000000000"

# Check against the versions EKS currently supports before any real use; this repository cannot know.
kubernetes_version = "1.36"
