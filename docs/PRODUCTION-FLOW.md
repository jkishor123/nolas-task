# Production flow: networks and certificates

This is the **design** for running the same application on AWS. Parts of it exist as Terraform modules that were
validated with mocked tests and an emulator (network, IAM, runner host, state backend). The managed Kubernetes
cluster, the load balancer, DNS, the certificate and the mail service are **described here but not built**. The
demo in this repository runs on kind, which differs from all of that (see [LIMITS.md](LIMITS.md)).

## Request path

```
Internet
   │  HTTPS 443 (TLS 1.2+)
   ▼
Route 53 (mailer.example.com) ──► AWS WAF (managed rules, rate limit)
   ▼
Application Load Balancer   ← public subnets, 2 AZs, certificate from ACM
   │  HTTP or HTTPS 8080, security group allows only the ALB's group
   ▼
EKS worker nodes / pods     ← private subnets, 2 AZs, no public addresses
   │  SMTP submission 587 (TLS, authenticated)
   ▼
Amazon SES                  ← reached over a VPC interface endpoint or through the NAT gateway
   ▼
Recipient's mail server
```

Compared with the demo: Traefik and the kind port mapping become the ALB (created by the AWS Load Balancer
Controller from the same Ingress object), Mailpit is replaced by SES, and the self-signed issuer is replaced by
a certificate from a trusted authority.

## Network layout (matches `modules/network`)

| Part | Design | Notes |
|---|---|---|
| Region and zones | `eu-central-1`, exactly two availability zones | Fixed requirement; the module validates the count |
| VPC | One per environment: dev `10.20.0.0/16`, prod `10.30.0.0/16` | Separate, non-overlapping ranges, so the two could be peered later without renumbering |
| Public subnets | One per zone: load balancer and NAT gateway only | Route `0.0.0.0/0` to the internet gateway |
| Private subnets | One per zone: worker nodes, the CI runner VM, VPC endpoints | Route `0.0.0.0/0` to the NAT gateway. No route to the internet gateway (asserted by a test) |
| NAT | **One** gateway in the module, as a cost trade-off | Production should use one per zone, otherwise a zone failure removes outbound access for the other zone too |
| Flow logs | Enabled, 14 days in the demo | A year or more in production, encrypted with a customer-managed key |
| Default security group | Emptied | Nothing attaches to it by accident |

### Security groups (SG-to-SG, no CIDR rules for internal traffic)

| Group | Inbound | Outbound |
|---|---|---|
| Load balancer | 443 from the internet (or only from the WAF's range if CloudFront is used) | Pod port to the node group |
| Nodes | Pod port from the load balancer's group; node-to-node; control plane to kubelet | HTTPS to endpoints and the NAT; SMTP to SES |
| Control-plane endpoint | 443 from the node group, the CI runner and the operator network | n/a |
| CI runner VM | **None.** Managed through Session Manager, no SSH, no key pair | HTTPS only |

No rule allows `0.0.0.0/0` inbound except the load balancer's 443. The existing tests assert this for the
modules that exist.

### Kubernetes API access

Implemented in `terraform/modules/eks`: the endpoint is private unless ranges are listed (`0.0.0.0/0` is rejected),
and the node security group has only security-group-to-security-group inbound rules (see the table above for the
rules that are not built: the load balancer group).

The cluster endpoint is private, with public access either off or limited to listed ranges. Operators and CI
reach it through IAM (EKS access entries mapping roles to Kubernetes groups). See [ACCESS-MODEL.md](ACCESS-MODEL.md).

## Certificates

| Layer | Mechanism | Rotation |
|---|---|---|
| Browser to load balancer | An **ACM** public certificate for `mailer.example.com`, validated through a DNS record in Route 53 | ACM renews it automatically while the validation record exists. No private key ever leaves AWS |
| Load balancer to pods | Plain HTTP inside the VPC is acceptable for a first version because the security groups allow only the load balancer. If policy requires encryption in transit, run TLS to the pods with certificates from cert-manager and a private CA (AWS Private CA), set on the Ingress backend protocol | cert-manager renews before expiry; pods reload on the secret update |
| Pods to SES | TLS on the submission port with SES SMTP credentials, or the SES API using the pod's IAM role | The IAM role is temporary and refreshed automatically |
| Control plane and kubelets | Managed by EKS | Managed by AWS |

Why the demo differs: cert-manager with a self-signed issuer shows the same Ingress annotation workflow, but a
browser cannot trust it. In production the same cert-manager approach works with Let's Encrypt (HTTP-01 or DNS-01)
if ACM is not used, with the DNS-01 solver given a narrowly scoped Route 53 role.

## Mail delivery

The demo's Mailpit only captures mail. In production:

- Send through **SES** with a verified domain. Publish SPF, DKIM (three CNAMEs from SES) and a DMARC record so
  receivers accept the mail.
- Start in the SES sandbox and request production access. Handle bounces and complaints (an SNS topic into a
  queue), and suppress addresses that bounce.
- Give the app an **IAM role through EKS Pod Identity** limited to `ses:SendEmail` on one identity, so no SMTP
  password is stored. Keep any remaining secret in Secrets Manager and sync it with the External Secrets
  operator.
- Put a **queue** between the API and the mail send (SQS plus a worker). The demo returns 502 and drops the
  request when the mail server is down; production should accept the request, queue it and retry.

## Reliability and operations

- Two availability zones with at least one replica in each (topology spread and a disruption budget, as in the
  chart), a managed node group with minimum two nodes, and the horizontal autoscaler plus cluster autoscaling
  (or Karpenter).
- Metrics and logs go to managed or replicated storage (Amazon Managed Prometheus and a log service, or
  replicated Prometheus and Loki), alerts route to a pager, and dashboards cover latency, errors and SES
  delivery. See [OPERATIONS.md](OPERATIONS.md).
- Terraform state in the S3 bucket from `modules/state-backend`: versioned, KMS-encrypted, public access blocked,
  TLS-only, native lock file, one key (or one account) per environment. See [STATE.md](STATE.md).
- Images in ECR with scanning on push, tagged by digest, signed if policy requires.

## What is not designed here

Multi-region failover, a service mesh, a data store (the app is stateless), cost estimates, and a disaster
recovery runbook.
