output "name" {
  description = "Name prefix used for this environment."
  value       = local.name
}

output "vpc_id" {
  description = "VPC ID."
  value       = module.network.vpc_id
}

output "private_subnet_ids" {
  description = "Private subnets (EKS nodes and the runner host live here)."
  value       = module.network.private_subnet_ids
}

output "public_subnet_ids" {
  description = "Public subnets (load balancers)."
  value       = module.network.public_subnet_ids
}

output "operator_role_arn" {
  description = "Role humans assume (MFA)."
  value       = module.iam_access.operator_role_arn
}

output "ci_role_arn" {
  description = "Role CI assumes through GitHub OIDC."
  value       = module.iam_access.ci_role_arn
}

output "app_role_arn" {
  description = "Role for the application (Pod Identity)."
  value       = module.iam_access.app_role_arn
}

output "runner_instance_id" {
  description = "Runner host; reach it with: aws ssm start-session --target <id>."
  value       = module.runner_host.instance_id
}

output "state_backend_config" {
  description = "Settings for the s3 backend block of other stacks in this environment."
  value       = module.state_backend.backend_config
}

output "runner_user_data_bytes" {
  description = "Size of the runner host's cloud-init in bytes (EC2 allows at most 16384)."
  value       = length(local.runner_user_data)
}

output "cluster_name" {
  description = "EKS cluster name. Equals the name the operator policy is scoped to."
  value       = one(module.eks[*].cluster_name)
}

output "cluster_endpoint" {
  description = "Kubernetes API endpoint (reachable from inside the VPC)."
  value       = one(module.eks[*].cluster_endpoint)
}
