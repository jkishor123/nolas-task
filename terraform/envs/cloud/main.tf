locals {
  name = "${var.project}-${var.environment}"
}

# The application's SMTP credential. Only the container is created here; the value is
# set out of band (aws secretsmanager put-secret-value) so it never enters code or state.
resource "aws_secretsmanager_secret" "app_smtp" {
  # checkov:skip=CKV_AWS_149:Demo uses the default AWS-managed key; production would use a customer-managed KMS key.
  # checkov:skip=CKV2_AWS_57:The demo SMTP credential is rotated by hand; production would rotate it automatically.
  name                    = "${local.name}/app-smtp"
  description             = "SMTP credential for the mailer application"
  recovery_window_in_days = 7
}

module "network" {
  source = "../../modules/network"

  name                 = local.name
  vpc_cidr             = var.vpc_cidr
  azs                  = var.azs
  public_subnet_cidrs  = var.public_subnet_cidrs
  private_subnet_cidrs = var.private_subnet_cidrs
}

# Identities. The CI role may use only this environment's prefix of the state bucket,
# and the app role may read only the secret above.
module "iam_access" {
  source = "../../modules/iam-access"

  name                    = local.name
  operator_principal_arns = var.operator_principal_arns
  github_repository       = var.github_repository
  ci_subjects             = var.ci_subjects
  state_bucket_arn        = module.state_backend.bucket_arn
  state_key_prefix        = var.environment
  cluster_name            = local.name
  app_secret_arns         = [aws_secretsmanager_secret.app_smtp.arn]
}

# The bucket admits only the CI and operator roles. Terraform orders the two modules by
# resource, so this does not create a cycle.
module "state_backend" {
  source = "../../modules/state-backend"

  bucket_name            = var.state_bucket_name
  allowed_principal_arns = [module.iam_access.ci_role_arn, module.iam_access.operator_role_arn]
}

# The cluster. The operator, CI and app roles come from iam-access, so who can reach the Kubernetes API
# and which pods receive AWS credentials is decided in one place.
module "eks" {
  count  = var.enable_eks ? 1 : 0
  source = "../../modules/eks"

  name                = local.name
  kubernetes_version  = var.kubernetes_version
  vpc_id              = module.network.vpc_id
  vpc_cidr            = module.network.vpc_cidr
  private_subnet_ids  = module.network.private_subnet_ids
  public_access_cidrs = var.eks_public_access_cidrs
  node_instance_types = var.eks_node_instance_types
  node_min_size       = var.eks_node_min_size
  node_max_size       = var.eks_node_max_size
  node_desired_size   = var.eks_node_desired_size

  operator_role_arn = module.iam_access.operator_role_arn
  ci_role_arn       = module.iam_access.ci_role_arn
  app_role_arn      = module.iam_access.app_role_arn
}


locals {
  # Default: the generated cloud-init from host/ (bootstrap.sh embedded). Override only for experiments.
  runner_user_data = var.runner_user_data != "" ? var.runner_user_data : file("${path.module}/../../../host/cloud-init.yaml")
}

module "runner_host" {
  source = "../../modules/runner-host"

  name          = local.name
  vpc_id        = module.network.vpc_id
  subnet_id     = module.network.private_subnet_ids[0]
  instance_type = var.runner_instance_type
  user_data     = local.runner_user_data

  detailed_monitoring = var.runner_detailed_monitoring
}
