# Tests for the eks module.
#
# Mocked provider: nothing here talks to AWS and nothing is created. The tests check how the cluster, its
# nodes, its access entries and its security rules are configured, NOT that a cluster would start, that
# the Kubernetes version is still supported by EKS, or that the IAM policies behave as written.
#
# Run from this module's folder:  terraform init -backend=false && terraform test

mock_provider "aws" {
  # Valid-looking values for the provider's own validation. Account 000000000000 is synthetic.
  mock_resource "aws_iam_role" {
    defaults = {
      arn = "arn:aws:iam::000000000000:role/mock-role"
    }
  }
  mock_resource "aws_kms_key" {
    defaults = {
      arn = "arn:aws:kms:eu-central-1:000000000000:key/00000000-0000-0000-0000-000000000000"
    }
  }
  mock_resource "aws_launch_template" {
    defaults = {
      id             = "lt-0123456789abcdef0"
      latest_version = 1
    }
  }
  mock_resource "aws_security_group" {
    defaults = {
      id = "sg-0123456789abcdef0"
    }
  }
  mock_resource "aws_eks_cluster" {
    defaults = {
      arn      = "arn:aws:eks:eu-central-1:000000000000:cluster/nolas-test"
      endpoint = "https://0000000000000000000000000000000.gr7.eu-central-1.eks.amazonaws.com"
    }
  }
}

# Shared inputs. Subnet and VPC ids only need to look like real ids (they come from the network module).
variables {
  name               = "nolas-test"
  kubernetes_version = "1.36"
  vpc_id             = "vpc-0123456789abcdef0"
  vpc_cidr           = "10.20.0.0/16"
  private_subnet_ids = ["subnet-0123456789abcdef0", "subnet-0123456789abcdef1"]
  operator_role_arn  = "arn:aws:iam::000000000000:role/nolas-test-operator"
  ci_role_arn        = "arn:aws:iam::000000000000:role/nolas-test-ci"
  app_role_arn       = "arn:aws:iam::000000000000:role/nolas-test-app"
}

run "api_is_private_by_default" {
  command = apply

  assert {
    condition     = aws_eks_cluster.this.vpc_config[0].endpoint_private_access == true
    error_message = "The Kubernetes API must be reachable from inside the VPC."
  }

  assert {
    condition     = aws_eks_cluster.this.vpc_config[0].endpoint_public_access == false
    error_message = "With no allowed ranges the API must have no public endpoint."
  }

  assert {
    condition     = output.public_endpoint_enabled == false
    error_message = "The output must report the endpoint as private only."
  }
}

run "public_endpoint_is_limited_to_listed_ranges" {
  command = apply

  variables {
    public_access_cidrs = ["203.0.113.0/24"]
  }

  assert {
    condition     = aws_eks_cluster.this.vpc_config[0].endpoint_public_access == true
    error_message = "Listing a range should enable the public endpoint."
  }

  assert {
    condition     = toset(aws_eks_cluster.this.vpc_config[0].public_access_cidrs) == toset(["203.0.113.0/24"])
    error_message = "Only the listed range may reach the public endpoint."
  }
}

run "refuses_to_open_the_api_to_everyone" {
  command = plan

  variables {
    public_access_cidrs = ["0.0.0.0/0"]
  }

  expect_failures = [var.public_access_cidrs]
}

run "control_plane_and_nodes_live_in_the_private_subnets" {
  command = apply

  assert {
    condition     = toset(aws_eks_cluster.this.vpc_config[0].subnet_ids) == toset(var.private_subnet_ids)
    error_message = "The control plane network interfaces must use the private subnets."
  }

  assert {
    condition     = toset(aws_eks_node_group.this.subnet_ids) == toset(var.private_subnet_ids)
    error_message = "Nodes must run in the private subnets."
  }
}

run "needs_exactly_two_zones" {
  command = plan

  variables {
    private_subnet_ids = ["subnet-0123456789abcdef0"]
  }

  expect_failures = [var.private_subnet_ids]
}

run "kubernetes_secrets_are_encrypted_with_the_modules_key" {
  command = apply

  assert {
    condition     = aws_eks_cluster.this.encryption_config[0].provider[0].key_arn == aws_kms_key.secrets.arn
    error_message = "The cluster must encrypt secrets with this module's KMS key."
  }

  assert {
    condition     = contains(aws_eks_cluster.this.encryption_config[0].resources, "secrets")
    error_message = "Secrets must be in the encrypted resources."
  }

  assert {
    condition     = aws_kms_key.secrets.enable_key_rotation == true
    error_message = "Key rotation must be on."
  }
}

run "all_control_plane_logs_are_kept_with_a_retention" {
  command = apply

  assert {
    condition     = toset(aws_eks_cluster.this.enabled_cluster_log_types) == toset(["api", "audit", "authenticator", "controllerManager", "scheduler"])
    error_message = "All five control-plane log types must be enabled."
  }

  assert {
    condition     = aws_cloudwatch_log_group.cluster.name == "/aws/eks/${var.name}/cluster" && aws_cloudwatch_log_group.cluster.retention_in_days == 14
    error_message = "The log group must be the one EKS writes to, with a finite retention."
  }
}

run "only_access_entries_grant_kubernetes_access" {
  command = apply

  assert {
    condition     = aws_eks_cluster.this.access_config[0].authentication_mode == "API"
    error_message = "Authentication mode must be API, so only access entries count (no aws-auth ConfigMap)."
  }

  assert {
    condition     = aws_eks_cluster.this.access_config[0].bootstrap_cluster_creator_admin_permissions == false
    error_message = "The cluster creator must not receive hidden administrator rights."
  }
}

run "operator_is_admin_and_ci_is_limited_to_its_namespaces" {
  command = apply

  assert {
    condition     = aws_eks_access_entry.operator.principal_arn == var.operator_role_arn && aws_eks_access_entry.ci.principal_arn == var.ci_role_arn
    error_message = "Access entries must map the operator and CI roles."
  }

  assert {
    condition     = endswith(aws_eks_access_policy_association.operator_admin.policy_arn, "/AmazonEKSClusterAdminPolicy") && aws_eks_access_policy_association.operator_admin.access_scope[0].type == "cluster"
    error_message = "The operator is a cluster administrator of this cluster."
  }

  assert {
    condition     = endswith(aws_eks_access_policy_association.ci_edit.policy_arn, "/AmazonEKSEditPolicy") && aws_eks_access_policy_association.ci_edit.access_scope[0].type == "namespace"
    error_message = "CI must get the edit policy scoped to namespaces, not the whole cluster."
  }

  assert {
    condition     = toset(aws_eks_access_policy_association.ci_edit.access_scope[0].namespaces) == toset(["mailer"])
    error_message = "CI may deploy only into the namespaces listed."
  }

  assert {
    condition     = aws_eks_access_entry.operator.principal_arn != aws_eks_access_entry.ci.principal_arn
    error_message = "The operator and CI must be different principals."
  }
}

run "ci_cannot_be_given_a_wildcard_namespace" {
  command = plan

  variables {
    ci_namespaces = ["*"]
  }

  expect_failures = [var.ci_namespaces]
}

run "app_role_is_bound_to_exactly_one_service_account" {
  command = apply

  assert {
    condition     = aws_eks_pod_identity_association.app.role_arn == var.app_role_arn
    error_message = "The association must hand out the app role."
  }

  assert {
    condition     = aws_eks_pod_identity_association.app.namespace == "mailer" && aws_eks_pod_identity_association.app.service_account == "mailer"
    error_message = "Only the mailer service account in the mailer namespace may receive the credentials."
  }

  assert {
    condition     = aws_eks_addon.pod_identity_agent.addon_name == "eks-pod-identity-agent"
    error_message = "The Pod Identity agent add-on is required for the association to work."
  }
}

run "network_plugin_has_its_own_narrow_role" {
  command = apply

  assert {
    condition     = length(aws_eks_addon.vpc_cni.pod_identity_association) == 1 && alltrue([for a in aws_eks_addon.vpc_cni.pod_identity_association : a.service_account == "aws-node" && a.role_arn == aws_iam_role.vpc_cni.arn])
    error_message = "The VPC CNI add-on must use its own Pod Identity role."
  }

  assert {
    condition     = jsondecode(aws_iam_role.vpc_cni.assume_role_policy).Statement[0].Principal.Service == "pods.eks.amazonaws.com"
    error_message = "Only EKS Pod Identity may assume the network plugin role."
  }

  assert {
    condition     = !contains([aws_iam_role_policy_attachment.node_worker.policy_arn, aws_iam_role_policy_attachment.node_registry.policy_arn], "arn:aws:iam::aws:policy/AmazonEKS_CNI_Policy")
    error_message = "The CNI policy must not be attached to the node role."
  }
}

run "nodes_are_hardened_and_have_no_remote_access" {
  command = apply

  assert {
    condition     = aws_launch_template.nodes.metadata_options[0].http_tokens == "required" && aws_launch_template.nodes.metadata_options[0].http_put_response_hop_limit == 1
    error_message = "Nodes must require IMDSv2 with hop limit 1, so pods cannot read the node's credentials."
  }

  assert {
    condition     = aws_launch_template.nodes.block_device_mappings[0].ebs[0].encrypted == "true"
    error_message = "The node root volume must be encrypted."
  }

  assert {
    condition     = length(aws_eks_node_group.this.remote_access) == 0
    error_message = "Nodes must have no remote access (no SSH key pair)."
  }

  assert {
    condition     = aws_eks_node_group.this.launch_template[0].id == aws_launch_template.nodes.id
    error_message = "The node group must use the hardened launch template."
  }

  assert {
    condition     = aws_eks_node_group.this.scaling_config[0].min_size >= 2 && aws_eks_node_group.this.scaling_config[0].max_size >= aws_eks_node_group.this.scaling_config[0].desired_size
    error_message = "At least two nodes must be kept, one per zone."
  }
}

run "node_role_has_only_what_joining_and_pulling_images_need" {
  command = apply

  assert {
    condition = toset([aws_iam_role_policy_attachment.node_worker.policy_arn, aws_iam_role_policy_attachment.node_registry.policy_arn]) == toset([
      "arn:aws:iam::aws:policy/AmazonEKSWorkerNodePolicy",
      "arn:aws:iam::aws:policy/AmazonEC2ContainerRegistryReadOnly",
    ])
    error_message = "The node role must carry exactly the worker and registry read policies."
  }

  assert {
    condition     = jsondecode(aws_iam_role.node.assume_role_policy).Statement[0].Principal.Service == "ec2.amazonaws.com"
    error_message = "Only EC2 may assume the node role."
  }

  assert {
    condition     = jsondecode(aws_iam_role.cluster.assume_role_policy).Statement[0].Principal.Service == "eks.amazonaws.com"
    error_message = "Only EKS may assume the cluster role."
  }
}

run "node_security_group_has_no_inbound_from_the_internet" {
  command = apply

  assert {
    condition     = length(aws_security_group.nodes.ingress) == 0
    error_message = "Inbound rules must be separate rule resources, not inline."
  }

  assert {
    condition = alltrue([
      for r in [
        aws_vpc_security_group_ingress_rule.nodes_self,
        aws_vpc_security_group_ingress_rule.nodes_from_control_plane_kubelet,
        aws_vpc_security_group_ingress_rule.nodes_from_control_plane_webhooks,
        aws_vpc_security_group_ingress_rule.control_plane_from_nodes,
      ] : r.cidr_ipv4 == null && r.referenced_security_group_id != null
    ])
    error_message = "Every inbound rule must name a security group as its source, never an address range."
  }

  assert {
    condition     = aws_vpc_security_group_ingress_rule.nodes_from_control_plane_kubelet.from_port == 10250 && aws_vpc_security_group_ingress_rule.nodes_from_control_plane_kubelet.to_port == 10250
    error_message = "The control plane may reach only the kubelet port (and webhooks on 443)."
  }

  assert {
    condition     = aws_vpc_security_group_ingress_rule.control_plane_from_nodes.security_group_id == aws_eks_cluster.this.vpc_config[0].cluster_security_group_id
    error_message = "The nodes-to-API rule must be on the control plane's security group."
  }

  assert {
    condition     = aws_vpc_security_group_ingress_rule.control_plane_from_nodes.referenced_security_group_id == aws_security_group.nodes.id
    error_message = "Only the node security group may reach the Kubernetes API from inside the VPC."
  }
}

run "node_outbound_is_https_and_dns_only" {
  command = apply

  assert {
    condition     = aws_vpc_security_group_egress_rule.nodes_https.from_port == 443 && aws_vpc_security_group_egress_rule.nodes_https.to_port == 443 && aws_vpc_security_group_egress_rule.nodes_https.ip_protocol == "tcp"
    error_message = "Outbound internet traffic must be TCP 443 only."
  }

  assert {
    condition     = alltrue([for r in aws_vpc_security_group_egress_rule.nodes_dns : r.cidr_ipv4 == var.vpc_cidr && r.from_port == 53 && r.to_port == 53])
    error_message = "DNS must be limited to the VPC resolver range."
  }

  assert {
    condition     = aws_security_group.nodes.vpc_id == var.vpc_id
    error_message = "The node security group must live in the given VPC."
  }
}

run "names_are_derived_from_the_cluster_name" {
  command = apply

  assert {
    condition     = aws_eks_cluster.this.name == var.name && output.cluster_name == var.name
    error_message = "The cluster name must be the module's name, because iam-access scopes the operator policy by it."
  }

  assert {
    condition     = aws_eks_cluster.this.version == "1.36"
    error_message = "The Kubernetes version must be the one given."
  }
}

run "rejects_a_malformed_kubernetes_version" {
  command = plan

  variables {
    kubernetes_version = "latest"
  }

  expect_failures = [var.kubernetes_version]
}
