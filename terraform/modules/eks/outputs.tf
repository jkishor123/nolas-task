output "cluster_name" {
  description = "Name of the EKS cluster."
  value       = aws_eks_cluster.this.name
}

output "cluster_arn" {
  description = "ARN of the EKS cluster."
  value       = aws_eks_cluster.this.arn
}

output "cluster_endpoint" {
  description = "Kubernetes API endpoint."
  value       = aws_eks_cluster.this.endpoint
}

output "cluster_security_group_id" {
  description = "Security group EKS created for the control plane."
  value       = aws_eks_cluster.this.vpc_config[0].cluster_security_group_id
}

output "node_security_group_id" {
  description = "Security group of the worker nodes."
  value       = aws_security_group.nodes.id
}

output "node_role_arn" {
  description = "Role of the worker nodes."
  value       = aws_iam_role.node.arn
}

output "secrets_key_arn" {
  description = "KMS key that encrypts Kubernetes secrets."
  value       = aws_kms_key.secrets.arn
}

output "public_endpoint_enabled" {
  description = "Whether the Kubernetes API is reachable from the internet (restricted to public_access_cidrs)."
  value       = aws_eks_cluster.this.vpc_config[0].endpoint_public_access
}

output "subnet_ids" {
  description = "Subnets the control plane and nodes use."
  value       = aws_eks_cluster.this.vpc_config[0].subnet_ids
}

output "operator_principal_arn" {
  description = "Role that has cluster-administrator access through an access entry."
  value       = aws_eks_access_entry.operator.principal_arn
}

output "ci_principal_arn" {
  description = "Role that may edit workloads in the CI namespaces through an access entry."
  value       = aws_eks_access_entry.ci.principal_arn
}

output "pod_identity_role_arn" {
  description = "Role the application's service account receives through Pod Identity."
  value       = aws_eks_pod_identity_association.app.role_arn
}
