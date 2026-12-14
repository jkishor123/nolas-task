output "bucket_name" {
  description = "State bucket name."
  value       = aws_s3_bucket.state.id
}

output "bucket_arn" {
  description = "State bucket ARN (input for iam-access)."
  value       = aws_s3_bucket.state.arn
}

output "kms_key_arn" {
  description = "KMS key that encrypts state."
  value       = aws_kms_key.state.arn
}

output "backend_config" {
  description = "Values for a backend \"s3\" block. Add key = <env>/<stack>/terraform.tfstate."
  value = {
    bucket       = aws_s3_bucket.state.id
    region       = data.aws_region.current.region
    encrypt      = true
    use_lockfile = true
  }
}

output "allowed_principal_arns" {
  description = "Principals the bucket policy allows (everyone else is denied)."
  value       = var.allowed_principal_arns
}
