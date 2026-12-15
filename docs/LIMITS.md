# Limits of this approach

What the local validation proves, what it cannot, and the shortcuts taken on purpose. Nothing in this
repository has been planned or applied against a real cloud account. The only thing that really runs is the
local kind cluster.

## 1. What each kind of check can and cannot show

| Check | Shows | Cannot show |
|---|---|---|
| `terraform validate`, `tflint`, `checkov` | Syntax, provider schema, common misconfigurations | That the design is right or that AWS accepts it |
| Mocked `terraform test` (module tests, including 18 for `eks`; wiring tests, run for both dev and prod) | How resources are connected and which security settings they carry, for example the private route targets the NAT gateway, the CI trust is an exact match, no policy uses a wildcard action | That AWS would accept the call, evaluate a policy the way the text reads, or that anything works at runtime. IDs are invented by the mock, so a test cannot compare them with real values |
| Emulator apply (Moto) and `make check-state` | The real provider builds the resources and wires real (emulated) ids together; the recorded attributes carry the security properties | Real IAM evaluation, real service behaviour, any network reachability |
| kind cluster, app, `make verify`, `make drill` | The application, ingress, TLS, secrets, probes, network policies, persistence, rollback, monitoring and the email flow work end to end locally. The failure drill shows the alert firing and clearing, and the logs naming the cause | That EKS, the AWS load balancer, IAM roles for service accounts or Pod Identity work |

In short, the checks prove what the code and the recorded state **say**. They do not prove what AWS would **do**.
That needs a real account, the IAM policy simulator, and a network reachability analysis.

## 2. Mock-specific blind spots
- **Unset optional attributes** such as `key_name` get a generated value, so "no key pair" cannot be tested by
  a mock. A Makefile guard (`guard-no-ssh-key`) searches the module instead, and `check-state` checks the
  recorded state.
- **Resource ids are random strings.** For example the state bucket's output is not the name that was passed in,
  so the environment-separation test checks the input variable instead.
- **Same ARN for every role** would hide a swapped role, so the wiring tests override the three roles with
  different ARNs.
- **Nothing tests the root outputs' labels**, for example that `app_role_arn` is not accidentally wired to the
  CI role. A small gap.
- **No check that subnets sit inside the VPC range or do not overlap.** A mistyped CIDR would pass every test.

## 3. Emulator-specific differences
- Moto returns an HTTP 500 for `MonitorInstances`, which made the provider retry for minutes. Detailed
  monitoring is therefore an input that defaults to **on** and is turned **off** only for the emulator run, so
  the committed state shows monitoring off.
- Moto returns an empty network-interface association, which the provider records as
  `associate_public_ip_address = true`. The instance has no public address, so `check_state.py` checks the
  outcome (no public IP or DNS) instead of the flag.
- Moto does not load AWS-managed policies unless `MOTO_IAM_LOAD_MANAGED_POLICIES=true`, which `make emulator-up`
  sets.
- **No EKS in the emulator.** Moto cannot do EKS access entries, add-ons or Pod Identity, so `make state` applies
  `envs/cloud` with `enable_eks=false` and the committed state file contains no cluster. The `eks` module is
  validated only by mocks, and the working Kubernetes demo runs on kind, which differs from EKS in networking,
  load balancers and IAM. The emulator provider pins the `eks` endpoint to the local server, so even a mistaken
  `enable_eks=true` could not call real AWS.
- **LocalStack was not used.** Its current images need an account token ([auth token docs](https://docs.localstack.cloud/getting-started/api-key/)),
  which a reviewer would also need. Moto needs nothing.

## 4. Deliberate demo shortcuts (each is a `checkov` skip with a stated reason)
| Where | Skipped check | What production would do |
|---|---|---|
| `network` | `CKV_AWS_338`: flow logs kept 14 days, not a year | Retain 365 days or more |
| `network` | `CKV_AWS_158`: log group not encrypted with a customer-managed key | Use a KMS key |
| `state-backend` | `CKV_AWS_18`: no access logging | S3 server access logs or CloudTrail data events to a dedicated log bucket |
| `state-backend` | `CKV2_AWS_62`: no bucket event notifications | Notify on state changes |
| `state-backend` | `CKV_AWS_144`: no cross-region replication | Replicate state to a second region |
| root env | `CKV_AWS_149`: secret uses the default AWS-managed key | Customer-managed KMS key |
| root env | `CKV2_AWS_57`: secret is not rotated | Automatic rotation |

## 5. Design trade-offs
- **One NAT gateway.** Cheaper, but a single point of failure tied to one availability zone. Production uses one per AZ.
- **Single runner host**, no autoscaling or redundancy. If it dies, CI stops until it is replaced.
- **Session Manager sessions are not logged** to S3 or CloudWatch yet.
- **CI is plan-only** on the cloud side by design. Applies stay with a human operator.
- **CI's read access is broader than it needs to be.** It uses AWS's managed `ReadOnlyAccess`, which lets it read
  every S3 object in the account. Inside one state bucket it could therefore read state under another prefix.
  Separate buckets per environment limit this to one environment, but a custom read policy (describe calls only,
  no object reads outside its own prefix) is the proper fix.
- **Bootstrap is manual.** The state bucket must be created first with local state and then migrated (see [STATE.md](STATE.md)).
- **Role principals must exist in a real account.** The operator principals in `dev.tfvars` and `prod.tfvars` are
  placeholders. Real IAM rejects a trust policy that names a role that does not exist; Moto does not.
- **Lock files carry hashes for Linux and macOS** (amd64 and arm64), added with `terraform providers lock`.
- **The host bootstrap was run in a container, not on a VM.** `host/bootstrap.sh` runs twice in an Amazon Linux
  2023 container and 21 checks pass, but systemd, sshd and the update timer are only checked as files, never as
  running services. No instance was ever booted with it.
- **The runner is installed but not registered.** Registration needs a short-lived GitHub token, and the host's role
  (`AmazonSSMManagedInstanceCore` only) cannot read a secret store. An operator registers it by hand through
  Session Manager. The runner is not ephemeral, so state can persist between jobs.
- **Never attach this runner to a public repository.** Anyone can open a pull request against a public repo, and a
  self-hosted runner would execute their code on a machine that holds a Docker socket. This repo is public and
  uses GitHub-hosted runners only; the runner host is a design for a private repository.
- **`runner` is in the `docker` group, which is root on this host.** Rootless builds would remove that; not done.
- **Runner archive and its checksum are pinned in the script** and are changed by hand. Nothing alerts when a
  newer runner is released (GitHub stops accepting very old runner versions).
- **The `eks` module was never applied.** It is checked by 18 mocked tests, 3 wiring tests, tflint, checkov, Trivy
  and `check-eks-order`. Nothing shows that EKS accepts it. Known things only a real apply would settle:
  - **The Kubernetes version is a placeholder.** `kubernetes_version = "1.36"` in the tfvars was not checked
    against what EKS supports today.
  - **Add-on ordering.** The network add-ons are created before the node group and take over EKS's default copies
    (`resolve_conflicts_on_create = "OVERWRITE"`). `check-eks-order` proves the order Terraform will use, not that
    nodes become Ready; a wrong order would hang the apply for a long time.
  - **Security group rules are minimal.** The control plane may reach nodes on 10250 and 443 only. A webhook
    served from a pod on another port (cert-manager, for example) would need an extra rule.
  - **Egress to `0.0.0.0/0` on 443** (accepted with a documented `trivy:ignore`) and **one NAT gateway** remain;
    production would add VPC endpoints and one NAT per zone.
  - **No autoscaler, no load balancer controller, no storage driver.** `desired_size` is ignored after creation so
    an autoscaler could own it, but none is installed. No service of type LoadBalancer or ALB ingress exists.
  - **The chart is not wired to it**: no service account for Pod Identity, no EKS-specific values (see ACCESS-MODEL).
  - **Cost and quotas** were not estimated: two `t3.medium` nodes, a control plane and a NAT gateway run all day.

## 6. The local Kubernetes demo (kind)
- **kind is not EKS.** Networking, the load balancer (here Traefik on host ports), storage classes, node
  lifecycle and IAM all differ. Nothing proves the chart works unchanged on EKS.
- **Single machine, no real high availability.** Three nodes are three Docker containers sharing one host's
  clock, disk and failure. Spreading pods across them demonstrates the configuration, not resilience.
- **Mailpit is a test mail sink, not a mail server.** It has one replica on a 256 MiB volume. If the pod is down,
  `/send` returns 502 and the message is dropped: there is no retry queue. The volume survives pod restarts but
  not deleting the cluster. Its web UI has no login (Mailpit warns about this); the only protection is the
  network policy and the loopback-only host ports.
- **TLS is self-signed** (cert-manager `ClusterIssuer`), so browsers warn and `curl` needs `-k`. No real
  certificate authority or ACME flow was exercised; see `PRODUCTION-FLOW.md` for the production design.
- **Host names depend on DNS.** `*.localtest.me` resolves to 127.0.0.1 through public DNS, which some routers
  block (DNS rebinding protection). The fallback is `/etc/hosts` entries, one line per name (no wildcards).
- **Ports 80 and 443 must be free** on the host, and the cluster must be recreated to change them.
- **Images are loaded straight into kind** (`kind load docker-image`); there is no registry, signing or image
  promotion. The image is built for the host architecture (amd64 on this Mac).
- **Application secrets.** The API token is generated by the chart (Helm `lookup`) and kept on upgrade. It lives in
  the Kubernetes Secret and in Helm's release data. There is no rotation. Production would use a secrets manager.
- **Rate limiting and metrics are per process.** The app runs one gunicorn worker with threads, because several
  workers each keep their own counters, which made Prometheus counters appear to go backwards. Scaling out means
  per-pod limits, and a larger setup would need Prometheus multiprocess mode or a shared limiter.
- **The metrics listener needs exactly one worker.** It is started by `gunicorn.conf.py` in the worker process and
  binds port 9100, so a second worker would fail to bind. Gunicorn also logs a harmless `Control server error:
  Read-only file system` at start-up because the root filesystem is read-only; it predates the metrics change.
- **Autoscaling was checked for wiring, not under load.** The HPA reads CPU from metrics-server
  (about 2% of the 70% target at idle). A load test that scales the pods up has not been run.
- **Several verification steps were run by hand** (network policy blocked/allowed pairs, persistence across a
  pod restart, upgrade then rollback). They are not yet automated in a `make` target.

## 7. Monitoring and logging
- **Everything is small and short-lived.** Prometheus keeps 6 hours and has no persistent volume. Loki is a
  single-binary instance with filesystem storage, 24 hours of retention and a 2 GiB volume. Neither is replicated
  or backed up, and both are lost when the cluster is deleted.
- **Loki needs a writable volume.** With persistence disabled it crash-looped (read-only file system).
- **No login on Prometheus and Alertmanager**, and Grafana uses a fixed local password (`admin-local-only`).
  They are safe only because kind binds the host ports to 127.0.0.1. Never expose them further.
- **Alerts have no receivers.** Alertmanager shows alerts in its UI but pages nobody.
- **Noise from kind.** `NodeClockNotSynchronising` fires on every node because the nodes share the Docker VM's
  clock. It does not indicate a real fault. `PrometheusMissingRuleEvaluations` can briefly show as pending.
  Control-plane scrape targets are turned off for the same reason (kind does not expose them).
- **The alert thresholds are demo-sensitive**: `MailerSmtpFailures` fires on any failure rate above zero for 30s.
  Real rules would use ratios over longer windows (see `OPERATIONS.md`).
- **The drill depends on timing.** It waits for the Prometheus evaluation interval and the rate window, so the
  firing and clearing times (about 27s and 72s in the recorded run) vary from run to run.
- **Log levels.** Gunicorn's plain-text access lines have no level, so Loki shows them as `UNK`. The app's own JSON
  lines carry a level.

## 8. Not implemented yet
A narrower CI read policy, and automated cluster checks. Their limits will be added here when
they exist.
