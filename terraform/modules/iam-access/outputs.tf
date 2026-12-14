output "operator_role_arn" {
  description = "Role humans assume (MFA required)."
  value       = aws_iam_role.operator.arn
}

output "ci_role_arn" {
  description = "Role the CI pipeline assumes through GitHub OIDC."
  value       = aws_iam_role.ci.arn
}

output "app_role_arn" {
  description = "Role for the application, to be bound to a ServiceAccount with a Pod Identity association."
  value       = aws_iam_role.app.arn
}

output "github_oidc_provider_arn" {
  description = "ARN of the GitHub OIDC identity provider."
  value       = aws_iam_openid_connect_provider.github.arn
}

output "runner_session_tag" {
  description = "Value of the Role tag a host must carry for the operator to start Session Manager sessions on it."
  value       = local.runner_tag_value
}
