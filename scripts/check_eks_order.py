"""Checks the creation order of the eks module from `terraform graph`.

Mocked tests cannot see ordering, but a wrong order makes a real apply hang: nodes only become Ready once the
network plugin works, and the plugin needs Pod Identity credentials. So the add-ons that nodes depend on must be
created BEFORE the node group, DNS must come AFTER it, and the application's association needs the agent.

    python3 -I scripts/check_eks_order.py        (run after `terraform init` in terraform/modules/eks)
"""
import re
import subprocess
import sys

out = subprocess.run(["terraform", "-chdir=terraform/modules/eks", "graph"], capture_output=True, text=True, check=True).stdout
deps = {}
for a, b in re.findall(r'"([^"]+)" -> "([^"]+)"', out):
    deps.setdefault(a, set()).add(b)


def needs(a, b):
    """True if resource a (transitively) depends on b."""
    seen, stack = set(), [a]
    while stack:
        for d in deps.get(stack.pop(), ()):
            if d == b:
                return True
            if d not in seen:
                seen.add(d)
                stack.append(d)
    return False


checks = [
    ("node group waits for the network plugin add-on", needs("aws_eks_node_group.this", "aws_eks_addon.vpc_cni")),
    ("node group waits for kube-proxy", needs("aws_eks_node_group.this", "aws_eks_addon.kube_proxy")),
    ("network plugin waits for the Pod Identity agent", needs("aws_eks_addon.vpc_cni", "aws_eks_addon.pod_identity_agent")),
    ("network plugin waits for its role policy", needs("aws_eks_addon.vpc_cni", "aws_iam_role_policy_attachment.vpc_cni")),
    ("DNS waits for the node group", needs("aws_eks_addon.coredns", "aws_eks_node_group.this")),
    ("the app association waits for the agent", needs("aws_eks_pod_identity_association.app", "aws_eks_addon.pod_identity_agent")),
    ("cluster waits for its log group (retention applies from the first line)", needs("aws_eks_cluster.this", "aws_cloudwatch_log_group.cluster")),
    ("cluster waits for the key policy on its role", needs("aws_eks_cluster.this", "aws_iam_role_policy.cluster_secrets_key")),
    ("node group does NOT depend on DNS (that would be a cycle in practice)", not needs("aws_eks_node_group.this", "aws_eks_addon.coredns")),
]
failed = 0
for name, ok in checks:
    print(("PASS  " if ok else "FAIL  ") + name)
    failed += not ok
sys.exit(1 if failed else 0)
