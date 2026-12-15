# Nolas DevOps homework

A small email-sending service, run on a local Kubernetes cluster, plus a cloud infrastructure design for it.
Everything is provisioned with Terraform. **Nothing here was ever applied to a real cloud account.**

| Layer | What it is | Does it really run? |
|---|---|---|
| **Cloud design** (`terraform/modules`, `terraform/envs/cloud`) | VPC, runner VM, IAM roles, state bucket, EKS cluster | Checked with mocked tests, static scanners and an apply against an AWS emulator (Moto). Not applied to AWS. |
| **Local environment** (`terraform/envs/local`) | A real `kind` cluster with ingress, TLS, monitoring and logs | Yes, on your machine. |
| **Application** (`app/`, `charts/mailer`) | A Flask API that sends mail through an SMTP sink (Mailpit) | Yes, in the kind cluster. |
| **CI** (`.github/workflows/ci.yml`) | Tests, scans, container build | Yes, on GitHub-hosted runners. |
| **Runner host bootstrap** (`host/`) | cloud-init and a setup script for the CI runner VM | Run in a container only, not on a VM. |

What each check proves and what it cannot is written down in [docs/LIMITS.md](docs/LIMITS.md). Please read it
before judging any claim in this repository.

## Quick start

Needs Docker and the tools listed by `make doctor`: terraform, kind, kubectl, helm, tflint, trivy, kubeconform and
gitleaks from your package manager; checkov (and optionally shellcheck and actionlint) from the Python venv.
**Activate the venv in every new terminal**, or `make doctor` reports checkov as missing:

```
python3 -m venv .venv && source .venv/bin/activate
pip install -r app/requirements.txt "moto[server]" checkov shellcheck-py actionlint-py   # first time only
source .venv/bin/activate                                                                 # every new terminal
```

```
make doctor        # which tools are missing
make test          # every offline check: Terraform tests and scans, app tests, chart lint, host bootstrap

make cluster-up    # creates the kind cluster and the platform (ingress, cert-manager, monitoring, logs)
make deploy        # builds the image, loads it into kind, installs the Helm chart
make verify        # request from outside -> ingress -> app -> SMTP -> message found in Mailpit
make drill         # break the SMTP sink, watch the alert fire and the logs explain it, recover
make down          # remove the app and destroy the cluster
```

`make cluster-up` and `make down` run `terraform apply` and `terraform destroy` against your machine's Docker, so
they ask for confirmation. The local hostnames end in `.localtest.me`. If your resolver does not return
`127.0.0.1` for them, add one `/etc/hosts` line per name: `mailer`, `mail.mailer`, `grafana`, `prometheus`,
`alertmanager` (each followed by `.localtest.me`).

Local URLs once deployed (loopback only): `https://mailer.localtest.me` (API), `https://mail.mailer.localtest.me`
(Mailpit inbox), `https://grafana.localtest.me`. The certificates are self-signed (cert-manager), so the browser
will warn.

## Repository map

```
terraform/modules/   network, iam-access, state-backend, runner-host, eks   (each with mocked tests)
terraform/envs/      cloud (the design), emulator (Moto, produces the committed state file), local (kind)
app/                 Flask API, Dockerfile, unit tests
charts/mailer/       Helm chart: deployment, service, ingress, network policies, HPA, PDB, Mailpit, alerts
monitoring/          values for kube-prometheus-stack, Loki and Alloy
host/                cloud-init and bootstrap script for the runner VM, with container tests
scripts/             verify.sh, drill.sh, check_state.py, pre-commit hook
docs/                see below
```

## Documents

| Read this | To learn |
|---|---|
| [docs/WALKTHROUGH.md](docs/WALKTHROUGH.md) | A 15-20 minute guided tour with commands and likely questions |
| [docs/PLAN.md](docs/PLAN.md) | Requirements traceability and every design decision with its trade-off |
| [docs/LIMITS.md](docs/LIMITS.md) | What the checks prove and what they cannot; shortcuts taken on purpose |
| [docs/ACCESS-MODEL.md](docs/ACCESS-MODEL.md) | Who and what can reach what; IAM vs Kubernetes RBAC vs network |
| [docs/STATE.md](docs/STATE.md) | The committed Terraform state file, how to reproduce it, and real-cloud state design |
| [docs/EXPOSURE.md](docs/EXPOSURE.md) | What is reachable from where, and why |
| [docs/DEPLOYMENT.md](docs/DEPLOYMENT.md) | Deploy, rollback, configuration changes, persistence limits |
| [docs/PRODUCTION-FLOW.md](docs/PRODUCTION-FLOW.md) | Production networks and certificates |
| [docs/OPERATIONS.md](docs/OPERATIONS.md) | Monitoring, alert, failure drill, incident runbook |
| [docs/CI-TRUST-MODEL.md](docs/CI-TRUST-MODEL.md) | What CI can and cannot do, and how far each job is proven |
| [host/README.md](host/README.md) | The runner VM bootstrap |

## Honest status

- **Executed:** unit and mocked tests, scanners, the emulator apply and its 32 state checks, the kind cluster,
  `make verify`, `make drill`, the CI workflow on GitHub, the host bootstrap in a container.
- **Built but never applied:** the `eks` module (mocked tests, scanners, a creation-order check; Moto cannot do EKS,
  so the emulator state file has no cluster). Kubernetes runs on kind.
- **Designed, not built or not run:** wiring the chart to Pod Identity, a CI plan job using OIDC (needs a real account), running the runner bootstrap on a real VM, in-cluster
  RBAC demo accounts.
- **Open decision:** the `NodeClockNotSynchronising` alert is noisy on kind.
- **Fixed:** metrics are served on their own port (9100), which no ingress routes; `make verify` checks it.

## Safety rules in this repository

No real account ids, keys or personal paths are committed; all example values are synthetic. A gitleaks hook
(`git config core.hooksPath scripts/hooks`) and a CI job guard this. The committed `terraform.tfstate` is the
emulator's, not a real account's.
