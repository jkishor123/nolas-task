# Tests for the state-backend module.
#
# Mocked provider: nothing here talks to AWS and nothing is created. The tests check how the
# bucket, key and policies are configured, not that AWS would accept them.
#
# Run from this module's folder:  terraform init -backend=false && terraform test

mock_provider "aws" {
  # The provider validates ARN-shaped fields, so the mock returns valid-looking ARNs for the
  # bucket and the key. Account 000000000000 is synthetic and cannot belong to a real account.
  mock_resource "aws_s3_bucket" {
    defaults = {
      arn = "arn:aws:s3:::nolas-test-state"
    }
  }
  mock_resource "aws_kms_key" {
    defaults = {
      arn = "arn:aws:kms:eu-central-1:000000000000:key/00000000-0000-0000-0000-000000000000"
    }
  }
}

# Shared inputs. The bucket name is 3-63 lowercase characters. The two principals are the roles
# that would use the bucket in a real deployment (CI and operator), as role ARNs, not the root account.
variables {
  bucket_name            = "nolas-test-state"
  allowed_principal_arns = ["arn:aws:iam::000000000000:role/nolas-test-ci", "arn:aws:iam::000000000000:role/nolas-test-operator"]
}

run "state_is_encrypted_versioned_and_private" {
  command = apply

  assert {
    condition     = aws_s3_bucket_versioning.state.versioning_configuration[0].status == "Enabled"
    error_message = "State bucket must be versioned so a bad apply can be rolled back."
  }

  assert {
    condition     = one(aws_s3_bucket_server_side_encryption_configuration.state.rule).apply_server_side_encryption_by_default[0].sse_algorithm == "aws:kms"
    error_message = "State must be encrypted with KMS."
  }

  assert {
    condition     = one(aws_s3_bucket_server_side_encryption_configuration.state.rule).apply_server_side_encryption_by_default[0].kms_master_key_id == aws_kms_key.state.arn
    error_message = "State must use the customer-managed key created here."
  }

  assert {
    condition     = aws_kms_key.state.enable_key_rotation == true
    error_message = "KMS key rotation must be on."
  }

  assert {
    condition = alltrue([
      aws_s3_bucket_public_access_block.state.block_public_acls,
      aws_s3_bucket_public_access_block.state.block_public_policy,
      aws_s3_bucket_public_access_block.state.ignore_public_acls,
      aws_s3_bucket_public_access_block.state.restrict_public_buckets,
    ])
    error_message = "All four public access blocks must be on."
  }
}

run "bucket_policy_denies_plain_http_and_unlisted_principals" {
  command = apply

  assert {
    condition     = jsondecode(aws_s3_bucket_policy.state.policy).Statement[0].Condition.Bool["aws:SecureTransport"] == "false" && jsondecode(aws_s3_bucket_policy.state.policy).Statement[0].Effect == "Deny"
    error_message = "Plain HTTP must be denied."
  }

  assert {
    condition     = tolist(jsondecode(aws_s3_bucket_policy.state.policy).Statement[1].Condition.StringNotLike["aws:PrincipalArn"]) == var.allowed_principal_arns
    error_message = "Only the listed principals may use the bucket; the deny must match exactly that list."
  }

  assert {
    condition     = alltrue([for s in jsondecode(aws_s3_bucket_policy.state.policy).Statement : s.Effect == "Deny"])
    error_message = "The bucket policy must only contain Deny statements (grants come from IAM roles)."
  }
}

run "kms_key_policy_is_explicit_and_not_public" {
  command = apply

  assert {
    condition     = alltrue([for s in jsondecode(aws_kms_key.state.policy).Statement : s.Principal.AWS != "*"])
    error_message = "The KMS key policy must not grant access to everyone."
  }

  assert {
    condition     = endswith(jsondecode(aws_kms_key.state.policy).Statement[0].Principal.AWS, ":root")
    error_message = "The key policy must delegate to the account (IAM), not to arbitrary principals."
  }
}

run "old_versions_expire_but_not_too_soon" {
  command = apply

  assert {
    condition     = one(aws_s3_bucket_lifecycle_configuration.state.rule).noncurrent_version_expiration[0].noncurrent_days >= 30
    error_message = "Old state versions must be kept for at least 30 days."
  }
}

run "backend_config_uses_native_locking" {
  command = apply

  assert {
    condition     = output.backend_config.use_lockfile == true && output.backend_config.encrypt == true
    error_message = "Backend config must enable encryption and the native S3 lockfile."
  }

  assert {
    condition     = !contains(keys(output.backend_config), "dynamodb_table")
    error_message = "Native locking replaces DynamoDB; do not require a lock table."
  }
}

run "rejects_account_root_principal" {
  command = plan

  variables {
    allowed_principal_arns = ["arn:aws:iam::000000000000:root"]
  }

  expect_failures = [var.allowed_principal_arns]
}

run "rejects_empty_principal_list" {
  command = plan

  variables {
    allowed_principal_arns = []
  }

  expect_failures = [var.allowed_principal_arns]
}

run "rejects_short_version_retention" {
  command = plan

  variables {
    noncurrent_version_days = 7
  }

  expect_failures = [var.noncurrent_version_days]
}

run "rejects_bad_bucket_name" {
  command = plan

  variables {
    bucket_name = "Bad_Bucket"
  }

  expect_failures = [var.bucket_name]
}
