# Tests for the network module.
#
# Mocked provider: nothing here talks to AWS and nothing is created. The mock invents
# IDs, so the tests below check how resources are CONNECTED and which security
# settings they carry, not that AWS would accept them.
#
# Run from this module's folder:  terraform init -backend=false && terraform test

mock_provider "aws" {
  # The AWS provider validates ARN-shaped fields, so the mock must return real-looking
  # ARNs for the two resources whose ARN is passed on to another resource.
  # Account 000000000000 is synthetic: it cannot belong to a real account.
  mock_resource "aws_iam_role" {
    defaults = {
      arn = "arn:aws:iam::000000000000:role/mock-role"
    }
  }
  mock_resource "aws_cloudwatch_log_group" {
    defaults = {
      arn = "arn:aws:logs:eu-central-1:000000000000:log-group:/mock"
    }
  }
}

# Shared inputs for every run below. Each run overrides only what it wants to break.
variables {
  # Short, valid name prefix. Matches ^[a-z][a-z0-9-]{1,20}$.
  name = "nolas-test"

  # RFC 1918 range. Chosen to avoid the ranges used elsewhere in this project:
  # kind pods 10.244.0.0/16, kind services 10.96.0.0/12, the Docker VM 192.168.65.0/24.
  vpc_cidr = "10.20.0.0/16"

  # The two AZs of the target region (eu-central-1). The module requires exactly two.
  azs = ["eu-central-1a", "eu-central-1b"]

  # One /24 per AZ for each tier. All four lie inside 10.20.0.0/16 and none overlap.
  # Private subnets start at 10.20.10.x so that a tier is recognisable from the address.
  public_subnet_cidrs  = ["10.20.0.0/24", "10.20.1.0/24"]
  private_subnet_cidrs = ["10.20.10.0/24", "10.20.11.0/24"]
}

# ── Routing: how traffic leaves each tier ───────────────────────────────────

run "private_subnets_reach_internet_only_through_nat" {
  command = apply # needs apply so the mock assigns IDs that can be compared

  assert {
    condition     = aws_route.private_nat.nat_gateway_id == aws_nat_gateway.this.id
    error_message = "Private default route must point at the NAT gateway."
  }

  assert {
    condition     = aws_route.private_nat.gateway_id == null || aws_route.private_nat.gateway_id == ""
    error_message = "Private route table must NOT route to the internet gateway."
  }

  assert {
    condition     = aws_route.private_nat.route_table_id == aws_route_table.private.id
    error_message = "NAT route must live in the private route table."
  }
}

run "public_subnets_use_internet_gateway" {
  command = apply

  assert {
    condition     = aws_route.public_internet.gateway_id == aws_internet_gateway.this.id
    error_message = "Public default route must point at the internet gateway."
  }

  assert {
    condition     = alltrue([for s in aws_subnet.public : s.map_public_ip_on_launch == false])
    error_message = "Public subnets must not auto-assign public IPs; use explicit EIPs/load balancers."
  }
}

run "nat_gateway_sits_in_a_public_subnet" {
  command = apply

  assert {
    condition     = aws_nat_gateway.this.subnet_id == aws_subnet.public[0].id
    error_message = "NAT gateway must be placed in a public subnet."
  }
}

# ── Layout: AZs and route table associations ────────────────────────────────

run "subnets_span_two_azs_and_are_associated_correctly" {
  command = apply

  assert {
    condition     = length(distinct([for s in concat(aws_subnet.public, aws_subnet.private) : s.availability_zone])) == 2
    error_message = "Subnets must cover exactly the two requested AZs."
  }

  assert {
    condition     = alltrue([for a in aws_route_table_association.private : a.route_table_id == aws_route_table.private.id])
    error_message = "All private subnets must use the private route table."
  }

  assert {
    condition     = alltrue([for a in aws_route_table_association.public : a.route_table_id == aws_route_table.public.id])
    error_message = "All public subnets must use the public route table."
  }
}

# ── Security baseline ───────────────────────────────────────────────────────

run "default_security_group_has_no_rules" {
  command = apply

  assert {
    condition     = length(aws_default_security_group.this.ingress) == 0 && length(aws_default_security_group.this.egress) == 0
    error_message = "The VPC default security group must have no ingress or egress rules."
  }
}

run "flow_logs_capture_all_traffic_and_role_is_scoped" {
  command = apply

  assert {
    condition     = aws_flow_log.this.traffic_type == "ALL"
    error_message = "Flow logs must capture ALL traffic."
  }

  # The policies are built with jsonencode in the module, so they can be decoded here
  # and checked as real content (a data source would be mocked to random text).
  assert {
    condition     = jsondecode(aws_iam_role_policy.flow.policy).Statement[0].Resource != "*"
    error_message = "Flow log writer policy must not use Resource *."
  }

  assert {
    condition     = jsondecode(aws_iam_role.flow.assume_role_policy).Statement[0].Principal.Service == "vpc-flow-logs.amazonaws.com"
    error_message = "Only the VPC flow logs service may assume the role."
  }

  assert {
    condition     = !contains(jsondecode(aws_iam_role_policy.flow.policy).Statement[0].Action, "*")
    error_message = "Flow log writer policy must not allow Action *."
  }
}

# ── Input validation: bad values must be rejected before anything is planned ─
# command = plan is enough here: variable validation runs before any resource.

run "rejects_invalid_name" {
  command = plan

  variables {
    # Uppercase, underscore and "!" all violate the name regex.
    name = "Bad_Name!"
  }

  expect_failures = [var.name]
}

run "rejects_invalid_vpc_cidr" {
  command = plan

  variables {
    vpc_cidr = "not-a-cidr"
  }

  expect_failures = [var.vpc_cidr]
}

run "rejects_three_azs" {
  command = plan

  variables {
    # The subnet lists are extended to three entries too, so the only thing wrong is the AZ count.
    azs                  = ["eu-central-1a", "eu-central-1b", "eu-central-1c"]
    public_subnet_cidrs  = ["10.20.0.0/24", "10.20.1.0/24", "10.20.2.0/24"]
    private_subnet_cidrs = ["10.20.10.0/24", "10.20.11.0/24", "10.20.12.0/24"]
  }

  expect_failures = [var.azs]
}

run "rejects_duplicate_az" {
  command = plan

  variables {
    # Two entries, but the same zone: "exactly 2" must mean 2 distinct zones.
    azs = ["eu-central-1a", "eu-central-1a"]
  }

  expect_failures = [var.azs]
}

run "rejects_single_az" {
  command = plan

  variables {
    azs                  = ["eu-central-1a"]
    public_subnet_cidrs  = ["10.20.0.0/24"]
    private_subnet_cidrs = ["10.20.10.0/24"]
  }

  expect_failures = [var.azs]
}
