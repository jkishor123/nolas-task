# Tests for the iam-access module.
#
# Mocked provider: nothing here talks to AWS and nothing is created. The policies in the
# module are built with jsonencode, so these tests decode the real policy text and check
# what it SAYS. They do not prove what AWS would grant or deny when it evaluates a request.
#
# Run from this module's folder:  terraform init -backend=false && terraform test

mock_provider "aws" {
  # The AWS provider validates ARN-shaped fields, so the mock returns valid-looking ARNs for
  # the two resources whose ARN is used by another resource. Account 000000000000 is
  # synthetic: it cannot belong to a real account.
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
}

# Shared inputs for every run. Each rejection run overrides only the value it wants to break.
variables {
  name = "nolas-test"

  # A role (not the account root) that humans would assume the operator role from, such as an SSO role.
  operator_principal_arns = ["arn:aws:iam::000000000000:role/operators"]

  # Placeholder owner/name. The CI role must trust exactly this repository.
  github_repository = "acme/nolas-task"
  ci_subjects       = ["ref:refs/heads/main"]

  # A bucket ARN with no object path, and the prefix this environment may write to.
  state_bucket_arn = "arn:aws:s3:::nolas-test-state"
  state_key_prefix = "dev"

  cluster_name = "nolas-test"

  # One Secrets Manager secret. The random suffix mimics what AWS appends to real secret ARNs.
  app_secret_arns = ["arn:aws:secretsmanager:eu-central-1:000000000000:secret:nolas/app-smtp-AbCdEf"]
}

# ── Operator role: humans ───────────────────────────────────────────────────

run "operator_role_requires_mfa_and_short_sessions" {
  command = apply

  assert {
    condition     = jsondecode(aws_iam_role.operator.assume_role_policy).Statement[0].Condition.Bool["aws:MultiFactorAuthPresent"] == "true"
    error_message = "Operator role must require MFA."
  }

  assert {
    condition     = aws_iam_role.operator.max_session_duration <= 3600
    error_message = "Operator sessions must be at most 1 hour."
  }

  assert {
    condition     = !anytrue([for p in jsondecode(aws_iam_role.operator.assume_role_policy).Statement[0].Principal.AWS : endswith(p, ":root")])
    error_message = "The account root must not be able to assume the operator role."
  }
}

run "operator_policy_is_narrow" {
  command = apply

  assert {
    condition     = length(setintersection(toset(flatten([for s in jsondecode(aws_iam_role_policy.operator.policy).Statement : s.Action])), toset(["*", "eks:*", "ssm:*"]))) == 0
    error_message = "Operator policy must not contain broad wildcard actions."
  }

  # The tag is a contract with the runner-host module, which must apply Role=runner.
  assert {
    condition     = jsondecode(aws_iam_role_policy.operator.policy).Statement[1].Condition.StringEquals["ssm:resourceTag/Role"] == "runner"
    error_message = "Session Manager access must be limited to hosts tagged Role=runner."
  }

  assert {
    condition     = !contains(flatten([for s in jsondecode(aws_iam_role_policy.operator.policy).Statement : [s.Resource]]), "*")
    error_message = "Operator policy must not use a bare Resource *."
  }
}

# ── CI role: GitHub Actions through OIDC ────────────────────────────────────

run "ci_role_trusts_only_this_repo_and_branch_via_oidc" {
  command = apply

  assert {
    condition     = jsondecode(aws_iam_role.ci.assume_role_policy).Statement[0].Action == "sts:AssumeRoleWithWebIdentity"
    error_message = "CI must authenticate with web identity (OIDC), not static keys."
  }

  assert {
    condition     = jsondecode(aws_iam_role.ci.assume_role_policy).Statement[0].Principal.Federated == aws_iam_openid_connect_provider.github.arn
    error_message = "CI trust must be the GitHub OIDC provider created here."
  }

  # The subject is built as repo:<owner/name>:<suffix>. Exact equality, no wildcards.
  assert {
    condition     = jsondecode(aws_iam_role.ci.assume_role_policy).Statement[0].Condition.StringEquals["token.actions.githubusercontent.com:sub"] == ["repo:acme/nolas-task:ref:refs/heads/main"]
    error_message = "CI subject must be exactly this repository and branch."
  }

  assert {
    condition     = jsondecode(aws_iam_role.ci.assume_role_policy).Statement[0].Condition.StringEquals["token.actions.githubusercontent.com:aud"] == "sts.amazonaws.com"
    error_message = "CI audience must be sts.amazonaws.com."
  }

  assert {
    condition     = !can(jsondecode(aws_iam_role.ci.assume_role_policy).Statement[0].Condition.StringLike)
    error_message = "CI trust must use exact matching (StringEquals), never wildcard StringLike."
  }
}

run "ci_role_is_plan_only_and_scoped_to_its_state_prefix" {
  command = apply

  assert {
    condition     = aws_iam_role_policy_attachment.ci_read_only.policy_arn == "arn:aws:iam::aws:policy/ReadOnlyAccess"
    error_message = "CI must be read-only (no AdministratorAccess)."
  }

  # state_bucket_arn + "/" + state_key_prefix + "/*"
  assert {
    condition     = jsondecode(aws_iam_role_policy.ci_state.policy).Statement[1].Resource == "arn:aws:s3:::nolas-test-state/dev/*"
    error_message = "CI may only write state under its own prefix."
  }

  assert {
    condition     = jsondecode(aws_iam_role_policy.ci_state.policy).Statement[0].Condition.StringLike["s3:prefix"] == ["dev/*"]
    error_message = "CI may only list its own prefix."
  }
}

# ── App role: pods through EKS Pod Identity ─────────────────────────────────

run "app_role_uses_pod_identity_and_reads_only_its_secret" {
  command = apply

  assert {
    condition     = jsondecode(aws_iam_role.app.assume_role_policy).Statement[0].Principal.Service == "pods.eks.amazonaws.com"
    error_message = "App role must be assumable only by EKS Pod Identity."
  }

  assert {
    condition     = toset(jsondecode(aws_iam_role.app.assume_role_policy).Statement[0].Action) == toset(["sts:AssumeRole", "sts:TagSession"])
    error_message = "Pod Identity trust needs sts:AssumeRole and sts:TagSession."
  }

  assert {
    condition     = jsondecode(aws_iam_role_policy.app.policy).Statement[0].Action == ["secretsmanager:GetSecretValue"]
    error_message = "App role may only read secret values."
  }

  # jsondecode returns a tuple; tolist() makes it comparable with the list variable.
  assert {
    condition     = tolist(jsondecode(aws_iam_role_policy.app.policy).Statement[0].Resource) == var.app_secret_arns
    error_message = "App role must be limited to exactly the listed secrets."
  }
}

# ── Across all three roles ──────────────────────────────────────────────────

run "no_inline_policy_uses_star_actions" {
  command = apply

  assert {
    condition = alltrue([
      for p in [aws_iam_role_policy.operator.policy, aws_iam_role_policy.ci_state.policy, aws_iam_role_policy.app.policy] :
      !strcontains(p, "\"Action\":\"*\"") && !strcontains(p, "\"Action\":[\"*\"]")
    ])
    error_message = "No policy may allow Action *."
  }
}

# ── Input validation: bad values must be rejected ───────────────────────────

run "rejects_account_root_as_operator" {
  command = plan

  variables {
    operator_principal_arns = ["arn:aws:iam::000000000000:root"]
  }

  expect_failures = [var.operator_principal_arns]
}

run "rejects_empty_operator_list" {
  command = plan

  variables {
    operator_principal_arns = []
  }

  expect_failures = [var.operator_principal_arns]
}

run "rejects_wildcard_ci_subject" {
  command = plan

  variables {
    ci_subjects = ["ref:refs/heads/*"]
  }

  expect_failures = [var.ci_subjects]
}

run "rejects_malformed_repository" {
  command = plan

  variables {
    github_repository = "acme/*"
  }

  expect_failures = [var.github_repository]
}

run "rejects_bucket_arn_with_object_path" {
  command = plan

  variables {
    state_bucket_arn = "arn:aws:s3:::nolas-test-state/dev"
  }

  expect_failures = [var.state_bucket_arn]
}

run "rejects_empty_secret_list" {
  command = plan

  variables {
    app_secret_arns = []
  }

  expect_failures = [var.app_secret_arns]
}
