locals {
  tags = merge({ Module = "runner-host" }, var.tags)
}

# Latest Amazon Linux 2023 AMI, resolved at plan time from the public SSM parameter.
data "aws_ssm_parameter" "al2023" {
  name = "/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-x86_64"
}

# ── Identity: the host can talk to Session Manager and nothing else ──────────

resource "aws_iam_role" "host" {
  name = "${var.name}-runner-host"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Action    = "sts:AssumeRole"
      Principal = { Service = "ec2.amazonaws.com" }
    }]
  })

  tags = local.tags
}

resource "aws_iam_role_policy_attachment" "ssm" {
  role       = aws_iam_role.host.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_instance_profile" "host" {
  name = "${var.name}-runner-host"
  role = aws_iam_role.host.name

  tags = local.tags
}

# ── Network: no inbound at all; outbound HTTPS only ─────────────────────────

resource "aws_security_group" "host" {
  name        = "${var.name}-runner-host"
  description = "Runner host: no inbound, outbound HTTPS only"
  vpc_id      = var.vpc_id

  tags = merge(local.tags, { Name = "${var.name}-runner-host" })
}

# trivy:ignore:AWS-0104 Outbound HTTPS to any address is needed for SSM, package mirrors, the registry and the CI service; the private subnet's route table is the real boundary. Production would use VPC endpoints and a prefix list (see docs/LIMITS.md).
resource "aws_vpc_security_group_egress_rule" "https" {
  security_group_id = aws_security_group.host.id
  description       = "HTTPS to SSM, package mirrors, container registry and the CI service"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
  cidr_ipv4         = "0.0.0.0/0"

  tags = local.tags
}

# ── The host ─────────────────────────────────────────────────────────────────

resource "aws_instance" "host" {
  ami                         = data.aws_ssm_parameter.al2023.value
  instance_type               = var.instance_type
  subnet_id                   = var.subnet_id
  vpc_security_group_ids      = [aws_security_group.host.id]
  iam_instance_profile        = aws_iam_instance_profile.host.name
  associate_public_ip_address = false
  monitoring                  = var.detailed_monitoring
  ebs_optimized               = true
  user_data                   = var.user_data == "" ? null : var.user_data

  # No key pair on purpose: management is Session Manager only.
  # A cloud-init change must replace the host, since user data runs once.
  user_data_replace_on_change = true

  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required" # IMDSv2 only
    http_put_response_hop_limit = 1          # containers on the host cannot reach IMDS
  }

  root_block_device {
    volume_type = "gp3"
    volume_size = var.root_volume_gb
    encrypted   = true
    kms_key_id  = var.kms_key_arn
  }

  # The operator role in iam-access allows Session Manager only to hosts with this exact tag.
  tags = merge(local.tags, { Name = "${var.name}-runner-host", Role = "runner" })

  lifecycle {
    ignore_changes = [ami] # new AMIs must not silently replace the host
  }
}
