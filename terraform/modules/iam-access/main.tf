locals {
  tags = merge({ Module = "iam-access" }, var.tags)

  # Hosts must carry Role=<this value> for the operator to open a Session Manager session on them.
  runner_tag_value = "runner"

  github_oidc_url = "https://token.actions.githubusercontent.com"
  ci_subjects     = [for s in var.ci_subjects : "repo:${var.github_repository}:${s}"]
}

# ── Operator (human) role ────────────────────────────────────────────────────
# Assumed by named principals only, and only with MFA. Short sessions.

resource "aws_iam_role" "operator" {
  name                 = "${var.name}-operator"
  max_session_duration = 3600

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Action    = "sts:AssumeRole"
      Principal = { AWS = var.operator_principal_arns }
      Condition = { Bool = { "aws:MultiFactorAuthPresent" = "true" } }
    }]
  })

  tags = local.tags
}

resource "aws_iam_role_policy" "operator" {
  name = "operate-platform"
  role = aws_iam_role.operator.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "DescribeOwnCluster"
        Effect   = "Allow"
        Action   = ["eks:DescribeCluster"]
        Resource = "arn:aws:eks:*:*:cluster/${var.cluster_name}"
      },
      {
        # Management access to the runner host is Session Manager only (no SSH).
        Sid      = "SessionManagerToRunnerHostOnly"
        Effect   = "Allow"
        Action   = ["ssm:StartSession"]
        Resource = ["arn:aws:ec2:*:*:instance/*", "arn:aws:ssm:*:*:document/SSM-SessionManagerRunShell"]
        Condition = {
          StringEquals = { "ssm:resourceTag/Role" = local.runner_tag_value }
        }
      }
    ]
  })
}

# ── CI role: GitHub Actions via OIDC, no stored keys ─────────────────────────

resource "aws_iam_openid_connect_provider" "github" {
  url            = local.github_oidc_url
  client_id_list = ["sts.amazonaws.com"]

  tags = local.tags
}

resource "aws_iam_role" "ci" {
  name                 = "${var.name}-ci"
  max_session_duration = 3600

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Action    = "sts:AssumeRoleWithWebIdentity"
      Principal = { Federated = aws_iam_openid_connect_provider.github.arn }
      Condition = {
        StringEquals = {
          "token.actions.githubusercontent.com:aud" = "sts.amazonaws.com"
          "token.actions.githubusercontent.com:sub" = local.ci_subjects
        }
      }
    }]
  })

  tags = local.tags
}

# The CI role plans only: read everything, write state, nothing else.
resource "aws_iam_role_policy_attachment" "ci_read_only" {
  role       = aws_iam_role.ci.name
  policy_arn = "arn:aws:iam::aws:policy/ReadOnlyAccess"
}

resource "aws_iam_role_policy" "ci_state" {
  name = "terraform-state"
  role = aws_iam_role.ci.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid       = "ListOwnPrefix"
        Effect    = "Allow"
        Action    = ["s3:ListBucket"]
        Resource  = var.state_bucket_arn
        Condition = { StringLike = { "s3:prefix" = ["${var.state_key_prefix}/*"] } }
      },
      {
        Sid      = "ReadWriteOwnStateAndLock"
        Effect   = "Allow"
        Action   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
        Resource = "${var.state_bucket_arn}/${var.state_key_prefix}/*"
      }
    ]
  })
}

# ── Application role: assumed by pods through EKS Pod Identity ───────────────

resource "aws_iam_role" "app" {
  name = "${var.name}-app"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Action    = ["sts:AssumeRole", "sts:TagSession"]
      Principal = { Service = "pods.eks.amazonaws.com" }
    }]
  })

  tags = local.tags
}

resource "aws_iam_role_policy" "app" {
  name = "read-own-secrets"
  role = aws_iam_role.app.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["secretsmanager:GetSecretValue"]
      Resource = var.app_secret_arns
    }]
  })
}
