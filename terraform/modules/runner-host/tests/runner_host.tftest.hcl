# Tests for the runner-host module.
#
# Mocked provider: nothing here talks to AWS and nothing is created. The tests check how the VM,
# its security group and its role are configured, not that the VM would boot or be reachable.
#
# "No SSH key pair" is NOT tested here: under a mock, an unset optional attribute such as key_name
# gets a generated value, so a test could not tell "never set" from "mock filled it in". The
# Makefile target guard-no-ssh-key enforces it by searching the module for key_name instead.
#
# Run from this module's folder:  terraform init -backend=false && terraform test

mock_provider "aws" {
  # Valid-looking role ARN for the provider's validation. Account 000000000000 is synthetic.
  mock_resource "aws_iam_role" {
    defaults = {
      arn = "arn:aws:iam::000000000000:role/mock-role"
    }
  }
  # The AMI comes from a public SSM parameter looked up at plan time; the mock returns a plausible id.
  mock_data "aws_ssm_parameter" {
    defaults = {
      value = "ami-0123456789abcdef0"
    }
  }
}

# Shared inputs. The vpc and subnet ids only need to look like real ids (the module takes them as
# inputs from the network module), and the user data is a minimal valid cloud-config.
variables {
  name      = "nolas-test"
  vpc_id    = "vpc-0123456789abcdef0"
  subnet_id = "subnet-0123456789abcdef0"
  user_data = "#cloud-config\npackage_update: true\n"
}

run "host_has_no_inbound_and_https_only_outbound" {
  command = apply

  assert {
    condition     = length(aws_security_group.host.ingress) == 0
    error_message = "The runner host must have no inbound rules (management is Session Manager)."
  }

  assert {
    condition     = aws_vpc_security_group_egress_rule.https.from_port == 443 && aws_vpc_security_group_egress_rule.https.to_port == 443 && aws_vpc_security_group_egress_rule.https.ip_protocol == "tcp"
    error_message = "Outbound traffic must be limited to TCP 443."
  }

  assert {
    condition     = aws_vpc_security_group_egress_rule.https.security_group_id == aws_security_group.host.id
    error_message = "The egress rule must belong to the host security group."
  }

  assert {
    condition     = aws_security_group.host.vpc_id == var.vpc_id
    error_message = "The security group must live in the given VPC."
  }
}

run "host_is_private_keyless_and_hardened" {
  command = apply

  assert {
    condition     = aws_instance.host.associate_public_ip_address == false
    error_message = "The host must not get a public IP."
  }

  assert {
    condition     = aws_instance.host.monitoring == true
    error_message = "Detailed monitoring must be on by default."
  }

  assert {
    condition     = aws_instance.host.metadata_options[0].http_tokens == "required"
    error_message = "IMDSv2 must be required."
  }

  assert {
    condition     = aws_instance.host.metadata_options[0].http_put_response_hop_limit == 1
    error_message = "Hop limit 1 keeps containers on the host away from instance metadata."
  }

  assert {
    condition     = aws_instance.host.root_block_device[0].encrypted == true
    error_message = "The root volume must be encrypted."
  }

  assert {
    condition     = aws_instance.host.subnet_id == var.subnet_id
    error_message = "The host must be placed in the subnet given (the private one)."
  }

  assert {
    condition     = contains(aws_instance.host.vpc_security_group_ids, aws_security_group.host.id)
    error_message = "The host must use its own security group."
  }
}

run "host_identity_is_ssm_only_and_tag_matches_operator_policy" {
  command = apply

  assert {
    condition     = aws_iam_role_policy_attachment.ssm.policy_arn == "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
    error_message = "The instance role must have the SSM managed policy."
  }

  assert {
    condition     = jsondecode(aws_iam_role.host.assume_role_policy).Statement[0].Principal.Service == "ec2.amazonaws.com"
    error_message = "Only EC2 may assume the instance role."
  }

  assert {
    condition     = aws_instance.host.tags["Role"] == "runner"
    error_message = "The Role=runner tag is the contract with the operator Session Manager policy."
  }

  assert {
    condition     = aws_instance.host.iam_instance_profile == aws_iam_instance_profile.host.name
    error_message = "The host must use the instance profile created here."
  }
}

run "changing_cloud_init_replaces_the_host" {
  command = apply

  assert {
    condition     = aws_instance.host.user_data_replace_on_change == true
    error_message = "A cloud-init change must replace the instance."
  }
}

run "rejects_tiny_root_volume" {
  command = plan

  variables {
    root_volume_gb = 8
  }

  expect_failures = [var.root_volume_gb]
}

run "rejects_bad_name" {
  command = plan

  variables {
    name = "Bad Name"
  }

  expect_failures = [var.name]
}
