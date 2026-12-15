# Nolas DevOps homework: build plan and decisions

This began as the plan and is kept up to date as the record of what was decided and what changed along the way.
Status markers: **done**, **partly**, **todo**. Where the build differs from the first plan, the change is stated.

The task is the DevOps engineer homework (cloud infrastructure with Terraform, a local Kubernetes email app,
CI, monitoring). Nothing from any earlier infrastructure is reused.

## 1. Approach in one paragraph

Build one self-contained repo that anyone can run on a laptop with Docker. Terraform is the single way
anything is provisioned, in three layers:

1. **Cloud design modules** (VPC, EKS, runner VM, IAM/access, state backend). This is the "real cloud" design the
   assignment asks for. It is **never applied to real AWS**. It is checked with mocked-provider tests, static
   analysis, and applied against an emulator to produce the required state file.
2. **Local environment** (Terraform + `kind` + `helm` providers). Creates a real kind cluster and deploys
   ingress, TLS, Mailpit, the app, monitoring and logs. This is the working demo.
3. **Everything around it**: Helm chart, CI workflow, host bootstrap, monitoring rules, runbooks, docs.

Why this split: the PDF wants a believable cloud design *and* a local, no-cloud-cost validation, and a local
Kubernetes app. Each layer answers one of those directly, with no overclaiming.

## 2. Requirement traceability

| PDF requirement | Delivered by | Proof I will show |
|---|---|---|
| Virtual network, subnets, routing | `modules/network` | mock test asserts private route to NAT, no direct IGW route; state file lists the resources |
| Managed Kubernetes + worker capacity | `modules/eks` (cloud design), kind (local run) | mock test on node group/endpoint/logging; kind cluster is the working one |
| Linux VM with a purpose | `modules/runner-host` (CI runner), bootstrapped by cloud-init + a shell script | script run in a Linux container; `shellcheck`, `cloud-init schema` |
| SG / firewall controls | SGs in modules + K8s NetworkPolicies | tests: no `0.0.0.0/0` ingress, SG-to-SG rules; netpol deny test in kind |
| Identities, roles, permissions | `modules/iam-access` | tests on trust policies and no wildcard actions |
| Components connected, not unrelated | root composition passes outputs to inputs | dependency graph (`terraform graph`) in docs |
| Inputs, outputs, deps, pinned versions | module variables/outputs, lock file, `required_providers` | committed `.terraform.lock.hcl` |
| Access model (operator, CI, K8s, host, secrets, workload identity) | `docs/ACCESS-MODEL.md` + code | IAM vs RBAC vs network table; `kubectl auth can-i` demo |
| Local validation without real resources | `terraform test` + mock providers + static scanners | `make test` output |
| Locally generated state file | emulator apply of a cloud slice, committed `terraform.tfstate` | `docs/STATE.md` with reproduce + inspect steps |
| State storage/locking/env separation for real cloud | `modules/state-backend` + doc | S3 + native lockfile, per-env keys/accounts explained |
| Limits of approach | `docs/LIMITS.md` | explicit list |
| App in local K8s, email via OSS SMTP | Flask app + Mailpit on kind | `make verify` |
| Request from outside cluster to received email | host `curl` -> kind ingress -> app -> Mailpit | Mailpit API shows the message |
| Helm or Argo CD | Helm chart `charts/mailer` (deployed by Terraform `helm_release`) | `helm lint`, `helm template` + kubeconform |
| Ingress + networking config | Traefik, kind port mappings, cert-manager TLS | HTTPS request works |
| Config, secrets, health, resources, storage, autoscaling | chart values, Secret, probes, requests/limits, PVC, HPA | `kubectl get hpa,pvc`, load test scales pods |
| Deliberate exposure model | table in `docs/EXPOSURE.md` + NetworkPolicies | app public, SMTP internal only, admin UI port-forward only |
| Verify end to end + remove | `make verify`, `make down` | clean teardown shown |
| Production flow (network + certs) | `docs/PRODUCTION-FLOW.md` | diagram + explanation |
| Deploy/rollback/config reload/limits | `docs/DEPLOYMENT.md` | `helm rollback` demo, checksum annotation |
| CI pipeline | `.github/workflows/ci.yml` | runs on GitHub if repo is pushed (see decision D4) |
| Runner model, trust boundaries | `docs/CI-TRUST-MODEL.md` | written, matched to workflow permissions |
| Host bootstrap for Linux VM | `host/` (cloud-init + bootstrap script) | validated in container |
| Monitoring, logs, one alert, failure + recovery | kube-prometheus-stack, Loki, PrometheusRule, `make drill` | screenshots/log capture in `docs/evidence/` |
| Incident response + prod improvements | `docs/OPERATIONS.md` | written |
| README, walkthrough | `README.md`, `docs/WALKTHROUGH.md` | 15-20 min script + Q&A |

## 3. Key decisions

| # | Decision | Reason | Trade-off |
|---|---|---|---|
| D1 | Cloud provider for the design: **AWS**, never applied for real | Familiar platform; keeps cost at zero | Reviewer sees a design proven by tests, not a live cluster |
| D2 | Local K8s: **kind**, created by Terraform (`tehcyx/kind` provider) | Reproducible and already installed | kind is not EKS; networking, IAM and LB behavior differ (documented) |
| D3 | Own thin Terraform modules for network, runner-host, iam, state; **EKS likewise own module** | Easier to explain and assert in mocked tests than a large community module | More code than `terraform-aws-modules/*`. The community EKS module could replace it, and its configuration would still need explaining |
| D4 | CI: **GitHub Actions** | `gh` is installed, so the workflow can really run on a pushed repo; GitLab is out of scope | Delivery job to kind cannot run on hosted runners (see section 7) |
| D5 | SMTP: **Mailpit** | Maintained, single binary, has an API for automated verification | Not a production MTA (documented, SES in production flow) |
| D6 | Emulator for state: **Moto server** (changed from LocalStack) | Terraform AWS provider can target it; needs no account or token | LocalStack's current images need an auth token a reviewer would also need, so it was dropped. Moto has quirks, recorded in `LIMITS.md` |
| D7 | Ingress: **Traefik** (changed from ingress-nginx), TLS by **cert-manager** with a self-signed issuer | ingress-nginx was retired in March 2026, so a maintained controller was chosen. Mirrors the production cert flow without a domain | Browser warning on the self-signed certificate; `curl -k` used |
| D8 | Logs: **Loki + Grafana Alloy** (Alloy chosen) | Pairs with Prometheus/Grafana in one UI | Extra pods and storage on the cluster; Docker has 16 GB, so it fits. Loki needs a 2 GiB volume to start |
| D9 | Secrets locally: Terraform-generated random credentials into a Kubernetes Secret, never in git | Simple and demonstrable | Value is in Terraform state (documented); production uses Secrets Manager + External Secrets + Pod Identity |
| D11 | Host bootstrap: **cloud-init + shell script**, no Ansible | PDF accepts any approach; fewer tools to install and explain | Handles first boot and is safe to re-run, but does not detect or repair drift (documented) |
| D10 | NetworkPolicy enforcement: verify that kind's default CNI enforces it, otherwise install **Calico** | Policies are useless if not enforced | Verified on kind's default CNI with allowed and blocked test pairs, so Calico was not needed |
| D12 | Region **eu-central-1**, exactly **2 availability zones** | Fixed by the owner | Fewer failure domains than three AZs; validated in the network module |
| D13 | App runs **one gunicorn worker with threads** | Several workers kept separate in-memory counters, which broke Prometheus rate calculations | Less parallelism per pod; scale with replicas |
| D14 | Local host ports **80 and 443**, hosts `*.localtest.me`, monitoring UIs through the ingress on loopback only | No port-forwarding needed for any UI | Ports must be free; DNS can be blocked by some routers (hosts-file fallback) |

## 4. Architecture

```
                        laptop (Docker, 16 GB)
  curl https://mailer.localtest.me  ──►  kind node (127.0.0.1 ports 80/443 mapped)
                                              │
                                      Traefik  (TLS from cert-manager)
                                              │
                          ns: mailer ─────────┼───────────────────────────────
                          app (Deployment, HPA, probes) ──SMTP 1025──► Mailpit (StatefulSet+PVC)
                              │ /metrics                                  │ UI :8025 (port-forward only)
                              ▼                                           ▼
                          ns: monitoring: Prometheus, Alertmanager, Grafana, Loki, Alloy
                          NetworkPolicy: default deny; app->mailpit:1025 only; Traefik->app and Traefik->Mailpit UI only;
                          monitoring->app metrics port only
```

Cloud design (validated, not deployed): VPC in **eu-central-1** with public/private subnets in exactly 2 AZs (`eu-central-1a`, `eu-central-1b`), NAT, EKS in private subnets
with a locked-down API endpoint, a runner VM in a private subnet reached only through SSM, OIDC-based CI role,
Pod Identity role for the app, KMS-encrypted S3 state bucket with native locking.

`localtest.me` resolves to 127.0.0.1 through public DNS. If a router blocks that, add the names to `/etc/hosts`.

## 5. Repo layout

```
nolas-task/
├── README.md                     architecture, setup, decisions, limits (written last)
├── Makefile                      up | test | verify | break | recover | down | state
├── docs/  PLAN.md  ACCESS-MODEL.md  STATE.md  LIMITS.md  EXPOSURE.md  DEPLOYMENT.md
│          PRODUCTION-FLOW.md  CI-TRUST-MODEL.md  OPERATIONS.md  WALKTHROUGH.md  evidence/
├── terraform/
│   ├── modules/  network  runner-host  iam-access  state-backend   eks
│   ├── envs/
│   │   ├── cloud/      root composing the AWS modules (dev.tfvars, prod.tfvars) -- never applied for real
│   │   ├── emulator/   Moto slice, writes the committed terraform.tfstate
│   │   └── local/      kind cluster + Helm releases for the platform and monitoring (the real local apply)
│   └── (each module has its own tests/ folder with *.tftest.hcl using mock_provider)
├── charts/mailer/                Helm chart (Deployment, Service, Ingress, HPA, PDB, NetworkPolicy, SA, RBAC)
├── app/                          Flask service + Dockerfile + unit tests
├── host/                         cloud-init.yaml, bootstrap.sh, container-based test
├── monitoring/                   Helm values for kube-prometheus-stack, Loki and Alloy (the rules live in the chart)
├── deploy/                       cluster issuer manifest
├── scripts/                      verify.sh, drill.sh, check_state.py, hooks/pre-commit
└── .github/workflows/ci.yml
```

## 6. Phases, tasks and acceptance checks

Each phase ends with something that can be run.

### Phase 0: Prerequisites and scaffold: **done**
- `git init` in `nolas-task`, `.gitignore` (state except the committed emulator one, kubeconfig, `.terraform`, secrets).
- Install missing tools via Homebrew: `tflint`, `checkov`, `trivy`, `kubeconform`, `shellcheck`, plus `moto`.
- Makefile skeleton; pre-commit hook or CI check that blocks secrets and real account IDs.
- Accept: `make doctor` prints all tool versions.

### Phase 1: Cloud design modules: **done** (network, iam-access, runner-host, state-backend, eks; none applied to AWS)
- `network`: VPC in eu-central-1, exactly 2 AZs (validated), 2 public + 2 private subnets, IGW, single NAT gateway (documented trade-off), route tables, default security group emptied, flow logs.
- `iam-access`: operator role (MFA condition), CI role with OIDC trust scoped to repo/branch, Pod Identity role for the app limited to one secret, EKS access entries mapping IAM to Kubernetes groups.
- `eks`: cluster in private subnets, endpoint private + restricted public CIDRs, managed node group (min/max/desired), control-plane logging, secrets encryption with KMS, IMDSv2. **As built:** authentication mode `API` with access entries (operator admin, CI edit scoped to namespaces), Pod Identity association for the app plus a separate narrow role for the network plugin, add-ons created in a checked order, node security group with security-group-to-security-group rules, hardened launch template (IMDSv2 hop limit 1, encrypted gp3 root volume, no SSH key). `envs/cloud` has `enable_eks`; the emulator run sets it to false because Moto cannot do EKS.
- `runner-host`: Linux VM in a private subnet, SSM-only (no SSH, no key pair), encrypted EBS, SG with no ingress, user_data from `host/`.
- `state-backend`: S3 bucket (versioning, SSE-KMS, public access block, TLS-only policy), native lockfile, bucket policy restricted to CI and operator roles.
- Root `envs/cloud` wires outputs to inputs; `dev.tfvars` / `prod.tfvars` show environment separation.
- Pin Terraform and provider versions; commit lock file.
- Accept: `terraform init -backend=false && terraform validate && tflint` clean.

### Phase 2: Local validation and state file: **done**
- `terraform/tests/*.tftest.hcl` with `mock_provider "aws"`. Assertions on relationships and security, for example:
  - private route tables send `0.0.0.0/0` to NAT, never to the IGW
  - no SG ingress from `0.0.0.0/0` on node, runner or control-plane SGs
  - node SG can reach the cluster endpoint on 443 only
  - CI role trust is limited to the repo/branch condition; Pod Identity role trusts only `pods.eks.amazonaws.com`
  - no `Action: *` with `Resource: *` in workload policies
  - EBS, S3 and EKS secrets encrypted; IMDSv2 required; S3 public access blocked
  - prod tfvars differ from dev (separation) and use a different state key
- Negative tests (`expect_failures`) that prove a bad input is rejected by variable validation.
- Emulator slice in `envs/emulator`: network, iam-access, runner-host (EC2), state-backend (S3) applied to Moto. Terraform writes `terraform.tfstate`. Use a fake account ID and fake region data only.
- Commit that state file; write `docs/STATE.md` (what it represents, `make state` to reproduce, `terraform state list/show` and `jq` to inspect, what is missing because the emulator lacks EKS).
- `docs/LIMITS.md`: mocks do not prove real IAM, managed-service behavior or network reachability.
- Accept: `make test` runs fmt, validate, tflint, checkov, `terraform test`; `make state` regenerates the state identically in structure.

### Phase 3: Local cluster and platform via Terraform: **done**
- `kind-cluster` module: 1 control-plane + 2 workers (room for the HPA and topology spread; check the existing `kind` Docker network is unused first), host port mappings 80/443, node labels.
- Platform releases (helm_release, pinned chart versions): Traefik, cert-manager + self-signed `ClusterIssuer`, metrics-server (for HPA), Mailpit.
- Decide CNI (D10) and prove NetworkPolicies are enforced.
- Accept: `make up` creates the cluster and platform from zero; `make down` removes it, including state for the env.

### Phase 4: App, chart and email workflow: **done** (HPA scale-up under load not demonstrated)
- Flask app: `POST /send` (validates input, rate limit, SMTP with auth), `/healthz`, `/readyz`, `/metrics`, structured JSON logs. Unit tests with a fake SMTP.
- Hardened Dockerfile (non-root, read-only rootfs, pinned base), image loaded into kind.
- Helm chart `charts/mailer`: Deployment (probes, requests/limits, security context, topology spread), Service, Ingress with TLS, ConfigMap with checksum annotation (config changes roll pods), Secret reference, ServiceAccount + minimal Role/RoleBinding, HPA, PDB, NetworkPolicies, Mailpit PVC.
- Exposure model (`docs/EXPOSURE.md`): app public via ingress; SMTP ClusterIP reachable only from the app; Mailpit UI reachable only by `kubectl port-forward`.
- `scripts/verify.sh`: request from outside the cluster, then Mailpit API assertion that the message arrived with the right subject/body.
- Accept: `make verify` exits 0; changing a ConfigMap value rolls pods; `helm rollback` works; load test scales the HPA.

### Phase 5: Access model docs and in-cluster RBAC: **partly** (document done; in-cluster demo accounts todo)
- `docs/ACCESS-MODEL.md`: operator and CI auth to cloud and Kubernetes, in-cluster authorization, VM management (SSM), app secrets, workload identity. For each credential: how obtained, scope, rotation, revocation, kept out of git and logs. Table for **IAM vs RBAC vs network**.
- Local demo: two ServiceAccounts (`deployer`, `viewer`) with namespaced Roles; show `kubectl auth can-i` results as evidence; show the app SA cannot read other Secrets.

### Phase 6: Host bootstrap and CI: **done** (as built: see `host/README.md` and `docs/CI-TRUST-MODEL.md`)
- `host/`: cloud-init for the runner VM, calling a small `bootstrap.sh` (user, hardening baseline, Docker, runner install, unattended upgrades). Test: `cloud-init schema --config-file`, `shellcheck`, then run the script in a throwaway container and assert the results (runner user exists, SSH password login off, Docker present). **As built:** the container is Amazon Linux 2023 (the host's own OS, not Ubuntu), `cloud-init.yaml` is generated from `bootstrap.sh`, and the script is idempotent (run twice in the test); the runner is installed but not registered; documented in LIMITS.md (Ansible would be the next step for a long-lived host, D11).
- `.github/workflows/ci.yml` jobs: `lint-validate` (fmt, validate, tflint, checkov) -> `tf-test` -> `app-test` -> `chart-lint` (helm lint, kubeconform) -> `image-build` (Trivy scan, fail on HIGH/CRITICAL) -> `e2e-kind` (create kind in the runner and run `make verify`) -> `deploy-prod` (manual approval environment, shows the boundary, cloud apply is **plan-only**).
- Failure behavior: gates block merge, `concurrency` groups, plan artifact, least-privilege `permissions:`, pinned action SHAs, no secrets on pull requests from forks.
- `docs/CI-TRUST-MODEL.md`: hosted vs self-hosted runner, privileges (Docker socket, rootless builds), untrusted contributions, secrets, OIDC to cloud instead of static keys.
- Label each job as **executed** or **static-only**. Do not claim execution that did not happen.
- Accept: workflow passes on GitHub (once the repo is pushed); otherwise actionlint passes and the same checks are shown via `make`.

### Phase 7: Monitoring and operations: **done** (`OPERATIONS.md`, `make drill`)
- Prometheus + Alertmanager + Grafana (default chart sizing), Loki + Promtail, app ServiceMonitor, dashboard (request rate, errors, latency, emails sent, SMTP failures, HPA replicas).
- Alerts (`PrometheusRule`): as built, `MailerSmtpFailures` and `MailerUnavailable`.
- Failure drill: `make drill` scales Mailpit to 0 -> `/send` returns 502 -> alert fires -> logs in Loki show the cause -> Mailpit restored -> alert clears. The recorded output is in `docs/OPERATIONS.md`.
- `docs/OPERATIONS.md`: incident-response approach (detect, triage, mitigate, communicate, postmortem) and main improvements before production.
- Accept: the drill is reproducible with one command and shows the alert firing and clearing (met).

### Phase 8: Production flow, README, walkthrough: **todo**
- `docs/PRODUCTION-FLOW.md`: Route53 -> (WAF) -> ALB with ACM cert in public subnets -> pods in private subnets, SG-to-SG rules, private API endpoint, cert-manager or ACM rotation, SES instead of Mailpit with SPF/DKIM/DMARC, multi-AZ, NAT choices.
- `docs/DEPLOYMENT.md`: deploy, rollback, config-change propagation, availability and persistence limits (single Mailpit replica, PVC loss, no HA).
- `README.md`: architecture diagram, quick start, decisions with trade-offs, known limitations, what is real vs mocked.
- `docs/WALKTHROUGH.md`: 15-20 min script, live demo order, likely questions.
- Accept: a fresh clone follows only the README and reaches a green `make verify`.


## 7. Risks and open points

| Risk | Impact | Mitigation |
|---|---|---|
| Docker memory (16 GB): enough for kind + Prometheus + Loki + Grafana | Low | Fits; nothing was OOM-killed in testing |
| LocalStack licensing/service coverage changed | Cannot produce state | Happened: Moto is used; the slice covers VPC, IAM, S3, EC2 |
| `terraform test` mocks hide real errors | False confidence | State it in `LIMITS.md`; keep assertions about relationships, not just existence |
| GitHub-hosted runner cannot reach a laptop's kind | "Deploy to local" cannot run in hosted CI | Hosted CI runs a throwaway kind (`e2e-kind`); describe a self-hosted runner for a persistent cluster, and label what ran where |
| Intel Mac (amd64) | Image arch assumptions | Build for the host arch, document multi-arch as an improvement |
| Local state holds generated credentials | Secrets in `.tfstate` | Do not commit `envs/local` state; only the emulator state with synthetic data is committed |
| Scope is large for the time available | Missing parts at interview | Do Phase 2 and 4 first; they are the hard requirements. Memory is no longer a reason to cut Loki; if time runs short, Loki is still the first item to drop |

## 8. Order of work (as planned; phases 0 to 4 and 7 are done)

0 -> 2 (validation harness skeleton with network module first) -> 1 (rest of modules) -> 3 -> 4 -> 7 -> 5 -> 6 -> 8.
Rationale: validation and the working email flow are the assessed core; docs and CI polish come last but cannot be skipped.
