output "instance_id" {
  description = "Instance ID, used with: aws ssm start-session --target <id>."
  value       = aws_instance.host.id
}

output "security_group_id" {
  description = "Security group of the host."
  value       = aws_security_group.host.id
}

output "role_arn" {
  description = "Instance role ARN."
  value       = aws_iam_role.host.arn
}

output "role_tag" {
  description = "Value of this host's Role tag (the operator Session Manager policy matches it)."
  value       = aws_instance.host.tags["Role"]
}

output "subnet_id" {
  description = "Subnet the host was placed in."
  value       = aws_instance.host.subnet_id
}
