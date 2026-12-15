# eks module

An EKS cluster for the mailer: private control-plane access, KMS-encrypted secrets, all control-plane logs,
Kubernetes access through EKS access entries, application credentials through Pod Identity, and a hardened
managed node group. **Checked with mocked tests and scanners only; never applied to AWS.**

## What it creates

| Part | Choice | Why |
|---|---|---|
| API endpoint | Private; public only if `public_access_cidrs` is set, and `0.0.0.0/0` is rejected | Nobody reaches the API from the internet by default |
| Authentication | Mode `API`, creator gets no admin rights | Only the access entries below grant access; no hidden admin, no `aws-auth` ConfigMap |
| Operator | Access entry with `AmazonEKSClusterAdminPolicy` (cluster scope) | Humans administer this cluster, through the role with MFA from `iam-access` |
| CI | Access entry with `AmazonEKSEditPolicy` scoped to `ci_namespaces` | CI deploys to named namespaces only; no cluster-wide objects or RBAC |
| Application | `aws_eks_pod_identity_association` for one service account | Only that account receives the `app` role's credentials |
| Network plugin | Own role through the add-on's Pod Identity association | The node role stays narrow (worker + registry read only) |
| Secrets | Envelope encryption with a rotating customer-managed key | Kubernetes secrets are encrypted at rest with a key we control |
| Logs | All five control-plane log types, finite retention, log group created first | Audit trail from the first line |
| Nodes | Launch template: IMDSv2 only, hop limit 1, encrypted gp3, no key pair; AL2023; private subnets | Pods cannot read node credentials; nobody logs in over SSH |
| Node security group | Inbound only from itself and from the control plane (kubelet 10250, webhooks 443); outbound 443 and DNS to the VPC | Security-group-to-security-group rules, no address ranges inbound |
| Add-ons | Pod Identity agent, VPC CNI and kube-proxy before the nodes; CoreDNS after | Nodes become Ready only once the network plugin works (`make check-eks-order`) |

## Inputs and outputs

See `variables.tf` and `outputs.tf`. Required inputs come from the other modules: the VPC and private subnets from
`network`, and the operator, CI and app role ARNs from `iam-access`. `name` must equal the `cluster_name` given to
`iam-access`, because its operator policy is scoped to that cluster name (a root test checks it).

## Tests

```
cd terraform/modules/eks && terraform init -backend=false && terraform test   # 18 mocked tests
make check-eks-order                                                           # creation order, from `terraform graph`
```

The tests cover the assertions in the table above, plus negative cases: public access to everyone, a wildcard CI
namespace, one subnet instead of two, and a malformed Kubernetes version are all rejected. Each security
assertion was also checked to fail when the setting it guards was deliberately broken.

## Limits

See "The `eks` module was never applied" in [../../../docs/LIMITS.md](../../../docs/LIMITS.md). The main ones: the
Kubernetes version is a placeholder, a real apply may reveal ordering or permission problems the mocks cannot, and
the Helm chart is not yet wired to Pod Identity.
