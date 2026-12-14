# Wiring tests for the cloud environment.
#
# The module tests check each module alone. These check the LINKS between modules, which only
# exist once they are composed: a rule in one module that depends on a value in another.
#
# Mocked provider: nothing talks to AWS and nothing is created.
#
# Run with an environment's variables (a test file cannot read tfvars on its own):
#   terraform init -backend=false && terraform test -var-file=dev.tfvars
#   terraform test -var-file=prod.tfvars

mock_provider "aws" {
  # Valid-looking ARNs for the provider's validation. Account 000000000000 is synthetic.
  mock_resource "aws_iam_role" {
    defaults = {
      arn = "arn:aws:iam::000000000000:role/mock-role"
    }
  }
  mock_resource "aws_iam_openid_connect_provider" {
    defaults = {
      arn = "arn:aws:iam::000000000000:oidc-provider/token.actions.githubusercontent.com"
    }
  }
  mock_resource "aws_cloudwatch_log_group" {
    defaults = {
      arn = "arn:aws:logs:eu-central-1:000000000000:log-group:/mock"
    }
  }
  mock_resource "aws_s3_bucket" {
    defaults = {
      arn = "arn:aws:s3:::mock-state-bucket"
    }
  }
  mock_resource "aws_kms_key" {
    defaults = {
      arn = "arn:aws:kms:eu-central-1:000000000000:key/00000000-0000-0000-0000-000000000000"
    }
  }
  mock_resource "aws_secretsmanager_secret" {
    defaults = {
      arn = "arn:aws:secretsmanager:eu-central-1:000000000000:secret:mock/app-smtp-AbCdEf"
    }
  }
}

# The three roles get DIFFERENT ARNs. If every role shared one mock ARN, a test could not
# notice the CI role and the operator role being swapped somewhere in the wiring.
override_resource {
  target = module.iam_access.aws_iam_role.operator
  values = {
    arn = "arn:aws:iam::000000000000:role/mock-operator"
  }
}

override_resource {
  target = module.iam_access.aws_iam_role.ci
  values = {
    arn = "arn:aws:iam::000000000000:role/mock-ci"
  }
}

override_resource {
  target = module.iam_access.aws_iam_role.app
  values = {
    arn = "arn:aws:iam::000000000000:role/mock-app"
  }
}

run "runner_tag_is_the_tag_the_operator_policy_requires" {
  command = apply

  assert {
    condition     = module.runner_host.role_tag == module.iam_access.runner_session_tag
    error_message = "The runner host's Role tag must equal the tag the operator's Session Manager policy requires."
  }
}

run "runner_lives_in_a_private_subnet_of_this_vpc" {
  command = apply

  assert {
    condition     = contains(module.network.private_subnet_ids, module.runner_host.subnet_id)
    error_message = "The runner host must be in one of the network module's private subnets."
  }

  assert {
    condition     = !contains(module.network.public_subnet_ids, module.runner_host.subnet_id)
    error_message = "The runner host must not be in a public subnet."
  }
}

run "state_bucket_admits_exactly_the_ci_and_operator_roles" {
  command = apply

  assert {
    condition     = toset(module.state_backend.allowed_principal_arns) == toset([module.iam_access.ci_role_arn, module.iam_access.operator_role_arn])
    error_message = "The state bucket must allow exactly the CI and operator roles."
  }

  assert {
    condition     = !contains(module.state_backend.allowed_principal_arns, module.iam_access.app_role_arn)
    error_message = "The application role must not be able to touch Terraform state."
  }
}

run "the_three_roles_are_distinct" {
  command = apply

  assert {
    condition     = length(toset([module.iam_access.operator_role_arn, module.iam_access.ci_role_arn, module.iam_access.app_role_arn])) == 3
    error_message = "Operator, CI and app must be three different roles."
  }
}

run "names_and_state_are_separated_per_environment" {
  command = apply

  assert {
    condition     = output.name == "${var.project}-${var.environment}"
    error_message = "Resource names must carry the environment."
  }

  # Checked on the input: under a mock the bucket's id is a random string, so the module's
  # output cannot show the name that was passed in. This catches a tfvars file that reuses
  # another environment's bucket.
  assert {
    condition     = strcontains(var.state_bucket_name, var.environment)
    error_message = "Each environment needs its own state bucket, named for the environment."
  }

  assert {
    condition     = output.state_backend_config.use_lockfile == true
    error_message = "State locking must be on."
  }
}

run "rejects_unknown_environment" {
  command = plan

  variables {
    environment = "staging"
  }

  expect_failures = [var.environment]
}

run "runner_boots_from_the_generated_cloud_init_within_the_ec2_limit" {
  command = plan

  assert {
    condition     = output.runner_user_data_bytes > 0 && output.runner_user_data_bytes <= 16384
    error_message = "The runner host must get host/cloud-init.yaml, and it must fit EC2's 16 KiB user data limit."
  }
}
