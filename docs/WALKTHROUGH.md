# Walkthrough (15-20 minutes)

A script for presenting this repository. Each section has a time budget, what to show, what to say, and the
questions it tends to draw. Items are labelled **Live** (run during the session), **Shown** (output already
captured in the docs) or **Design** (written but not executed). Say which one it is; do not blur them.

**Before you start (not counted in the time):** `make cluster-up && make deploy`, then `make verify` once so the
cluster is warm. Open `docs/PLAN.md` section 2 (the traceability table) in one tab and Grafana in another.

| Min | Section |
|---|---|
| 0-2 | 1. Frame the problem and the honesty rule |
| 2-6 | 2. The working system: send a mail from outside the cluster |
| 6-9 | 3. Exposure and access: who can reach what |
| 9-12 | 4. Failure drill: monitoring that earns its keep |
| 12-15 | 5. The cloud design and how it was validated without a cloud |
| 15-18 | 6. CI and the runner host: what is proven and what is not |
| 18-20 | 7. Limits and what I would do next |

## 1. Frame it (2 min)

Say: "There are three layers. A cloud design in Terraform that I never applied to AWS. A local kind cluster that
really runs. CI around both. For each claim I will say whether it was executed or only designed, and
`docs/LIMITS.md` lists what each check cannot show."

Show: the table at the top of `README.md`. Mention the single rule: **no claim without a command that produced it.**

## 2. The working system (4 min, Live)

Goal: a request from outside the cluster ends as a received email.

1. `make verify`. It does three things: sends through the ingress and expects `202`; sends
   without a token and expects `401`; searches Mailpit's API for that exact message.
2. Open `https://mail.mailer.localtest.me` and show the message in the inbox.
3. Show the path: `curl` on the host, loopback port 443, Traefik, the app Service, the pod, port 1025 on Mailpit.
   `kubectl -n mailer get pods,svc,ingress,hpa,pvc,networkpolicy`.
4. Point out the production details in the chart (`charts/mailer`): probes, requests and limits, HPA, a
   PodDisruptionBudget, a PVC for Mailpit, a read-only root filesystem, a non-root user, a Secret for the API token.
5. Config change: `helm upgrade mailer charts/mailer -n mailer --reuse-values --set config.rateLimitPerMinute=77 --wait`
   and show the pods rolled. Explain the `checksum/config` annotation: without it a changed ConfigMap would not
   restart the pods. Then `helm rollback` (see `docs/DEPLOYMENT.md`, Shown).

Likely questions:
- *Why Mailpit?* An open-source SMTP sink with an API, so the test can prove delivery without a real mail provider.
- *Why one gunicorn worker with threads?* The rate limiter keeps its counters in memory; several worker processes
  would each have their own counter and the limit would not hold.
- *Is the HPA exercised?* It exists and metrics-server is installed. A load test of scale-out is not part of `make verify`.

## 3. Exposure and access (3 min, Shown)

Open `docs/EXPOSURE.md`, the first table.

Say: "Only the web entrypoint is reachable from outside the cluster. SMTP is reachable only from the app pods, by a
default-deny network policy plus one allow rule. All host ports are bound to loopback, which is the only
protection for the unauthenticated rows (Mailpit UI, Prometheus, Alertmanager)."

Then open `docs/ACCESS-MODEL.md`, section 1 (IAM vs RBAC vs network) and section 2 (the actors table).
Key points: no long-lived keys; operators assume a role with MFA; CI uses OIDC and is read-only; the app uses Pod
Identity and reads exactly one secret; the runner host has no SSH key and no inbound port.

Be explicit: the cloud side of that table is **Built and tested**; the EKS access entries are **Built** (`modules/eks`, mocked tests, never applied) and the in-cluster RBAC demo accounts
are **Designed**, not built.

Likely questions:
- *Is `/metrics` public?* No. The app serves metrics on a separate port (9100) that the ingress does not route,
  and a network policy admits only Prometheus. `make verify` asserts that `/metrics` through the ingress is 404.
- *Why is the Mailpit UI unauthenticated?* Deliberate for the demo; loopback binding protects it. Production
  would not expose it.

## 4. Failure drill (3 min, Live)

Run `make drill` (about 2 minutes) and narrate while it runs, or show the captured output in `docs/OPERATIONS.md`.

Narrate the four beats: the SMTP sink is stopped; `/send` starts returning 502; the `MailerSmtpFailures` alert goes
pending, then firing (about 27 seconds in the recorded run); the logs in Loki show `smtp send failed` with a
`TimeoutError`; Mailpit is restored and the alert clears (about 72 seconds, because the one-minute rate window
has to drain).

Say what it shows: "A timeout, not a refused connection, means the Service has no endpoints. That is how the logs
point to a missing pod rather than a misbehaving server." The drill refuses to start unless the system is healthy
and always restores Mailpit on exit.

Likely questions:
- *Why is the threshold so sensitive?* It is a demo; `docs/OPERATIONS.md` lists what a real rule set needs
  (error ratio, burn rate, paging policy).
- *The clock alert is noisy.* `NodeClockNotSynchronising` fires on kind; it is an open decision whether to disable it.

## 5. The cloud design (3 min, Shown and Live)

Open `docs/PLAN.md` section 2 and `terraform/envs/cloud/main.tf`. Say: "Five modules, composed in one
environment: network, IAM and access, the state bucket, the runner host, and the EKS cluster. Outputs of one module feed inputs of the
next, for example the runner's tag and the operator policy's tag must match, and there is a test for that."

Live (30 seconds): `make test-modules` or `cd terraform/modules/network && terraform test`. Then
`make check-state`: 32 checks against the committed `terraform/envs/emulator/terraform.tfstate`, which Terraform
wrote by applying the dev environment to Moto (`docs/STATE.md` explains how to reproduce it).

Say what this proves and what it does not: it proves the code and the recorded state say the private subnet routes
through NAT, the runner has no inbound rule and no key pair, the state bucket admits exactly two roles, and the
CI role trusts exactly one repository. It does **not** prove that AWS accepts the IAM policies or that a packet
would really flow; that needs a real account, the policy simulator and reachability analysis (`docs/LIMITS.md`).

Likely questions:
- *Where is EKS?* `terraform/modules/eks`: private-by-default API, KMS-encrypted secrets, all control-plane logs, access entries (operator admin, CI scoped to one namespace), Pod Identity for the app, hardened nodes. It is checked by 18 mocked tests, root wiring tests and a creation-order check, and was **never applied**: Moto cannot emulate it, so the committed state file has no cluster, and the running demo is kind. Say plainly that the Kubernetes version is a placeholder and the chart is not yet wired to Pod Identity.
- *How would state work in a real cloud?* `docs/STATE.md` section 2: S3 bucket with versioning, KMS encryption,
  native locking, one key per environment, and the bootstrap order.
- *Why Moto and not LocalStack?* Free, scriptable in CI, and enough to make the real provider build and wire the resources.

## 6. CI and the runner host (3 min, Shown)

Open the latest green run in the repository's Actions tab, then `docs/CI-TRUST-MODEL.md`.

Say: "CI proves; it does not change anything. No job has cloud credentials, permissions are read-only, actions
are pinned to commit SHAs, and branch protection requires a pull request and the checks." Tell the story of the
first runs: three real failures (a Trivy finding on the runner's outbound rule, a CVE carried by pip in the
image, and a flaky check that mistook part of a random id for an account id), each fixed and recorded in the doc.
This is evidence the checks bite.

Then `host/README.md`: the bootstrap script and its container test (21 assertions, run twice to prove it is
re-runnable). Be exact about the limit: it ran in a container, not on a VM; the runner is installed but not
registered, and it must not be attached to this public repository.

Likely questions:
- *Why not a self-hosted runner for the deploy to kind?* GitHub-hosted runners cannot reach a laptop's cluster, and
  a self-hosted runner on a public repo would run strangers' code. The design is for a private repo.
- *Why is the plan and apply path not in CI?* It needs a real account and an OIDC provider; it is Designed only.
- *Branch protection and a single owner?* The owner can change the ruleset; there is no second reviewer. It is listed as a gap.

## 7. Limits and next steps (2 min)

Open `docs/LIMITS.md`. Name the three that matter most: nothing was applied to real AWS (including EKS); the chart is not wired to the EKS design; the
bootstrap never booted on a VM.

What I would do next, in order: apply the `eks` module in a sandbox account and wire the chart to Pod Identity; add a CI plan job
using the OIDC role against a sandbox account; replace the unauthenticated
admin surfaces with real authentication; a rule set based on error ratio and burn rate; checksum-verify the CI
tools and pin the Python tools.

## Cheat sheet

| Need | Command |
|---|---|
| Is everything up? | `kubectl get pods -A` |
| Prove the flow | `make verify` |
| Break and recover | `make drill` |
| All offline checks | `make test` |
| State checks | `make check-state` |
| Mailpit scaled to 0 after a reboot | `kubectl -n mailer scale statefulset mailer-mailpit --replicas=1` |
| Names do not resolve | add the `*.localtest.me` names to `/etc/hosts` (see `README.md`) |
| Tear down | `make down` |
