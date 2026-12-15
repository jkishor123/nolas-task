# CI trust model

What the GitHub Actions pipeline (`.github/workflows/ci.yml`) can and cannot do, and how far each check
has been proven.

**Status legend:** `Executed` = run locally or in CI with the result observed; `Static` = parsed or linted
only, never run end to end; `Designed` = specified here, not built.

## 1. Principle: CI proves, it does not change

No job holds AWS credentials, and none applies infrastructure. Every job runs against code, local mocks
(Terraform `mock_provider` tests, a Moto server on localhost) or the container image. The workflow
`permissions` are `contents: read`, and checkout uses `persist-credentials: false` so the token is not left
on disk for later steps.

## 2. Jobs

| Job | What it runs | Credentials | Status |
|---|---|---|---|
| `terraform` | `make test-modules test-envs guard-no-ssh-key check-eks-order`: fmt, validate, `terraform test`, tflint, checkov, no-SSH-key guard, EKS creation order | none | Executed locally and on GitHub (run `49362429577`, all suites passed) |
| `app-and-chart` | App unit tests, `helm lint`, `helm template` into kubeconform, image build, Trivy image scan (HIGH/CRITICAL, fixed only) | none | Executed locally and on GitHub, including the image build and Trivy image scan |
| `host-bootstrap` | `make test-host`: generated cloud-init is current, shellcheck, cloud-init schema, then `bootstrap.sh` run twice in an Amazon Linux 2023 container with 21 assertions | none | Executed locally; Executed on GitHub once this job has run |
| `recorded-state` | `make state check-state` against a Moto server on localhost with dummy keys | dummy (`test`/`test`) | Executed locally and on GitHub (32/32 checks) |
| `repo-hygiene` | actionlint, gitleaks over full history, Trivy config scan | none | Executed on GitHub: actionlint, gitleaks (no leaks) and the Trivy config scan all passed |

Not in CI, by design: `make cluster-up`, `deploy`, `verify`, `drill`. They need Docker-in-Docker and a kind
cluster and are run by hand.

### What the first runs caught

Three failures on the first two runs were fixed, which is the evidence that the checks bite:
- Trivy `AWS-0104` on the runner's outbound HTTPS rule: accepted with a documented `trivy:ignore`.
- Trivy HIGH `CVE-2025-47273` (setuptools, carried inside pip's metadata): pip is now removed from the final image.
- A flaky rule in `check_state.py` that mistook 12 digits inside a generated route id for an account id.

## 3. Supply chain choices

- **Actions are pinned to commit SHAs**, with the tag in a comment. A moved tag cannot change what runs.
- **Provider lock files carry hashes for Linux and macOS** (`terraform providers lock` for `linux_amd64`,
  `linux_arm64`, `darwin_amd64`, `darwin_arm64`), so the runner verifies the same providers used locally.
- **Tool versions are pinned** (Terraform, actionlint, gitleaks, kubeconform); downloads come from the
  vendors' release pages. Checksums of those downloads are not verified yet (a known gap).
- **Python packages**: the app's `requirements.txt` is pinned; checkov and moto are installed unpinned in CI
  (a known gap: pin them or use a hash-locked requirements file).

## 3b. Self-hosted runners (Designed, deliberately not used)

The runner host in `terraform/modules/runner-host` and `host/` is a design for a **private** repository. This
repository is public, and a self-hosted runner on a public repository would run code from any pull request on a
machine that has Docker. So every job here uses GitHub-hosted runners, which are discarded after each job. If a
self-hosted runner were attached later: private repo only, no `pull_request` from forks, ephemeral runners,
and the registration token kept out of user data (see `host/README.md`).

## 4. Triggers and forks

`pull_request` runs with a read-only token and no secrets, so a PR from a fork cannot reach anything. There is
no `pull_request_target` and no `workflow_run` chaining. `concurrency` cancels superseded runs.

## 5. The apply path (Designed)

Plan and apply are deliberately not in this workflow. The designed path is:

1. A separate workflow assumes the read-only `ci` role by OIDC (trust matches exactly one repository and ref,
   `prod` only from the protected `prod` environment; see [ACCESS-MODEL.md](ACCESS-MODEL.md)) and runs `terraform plan`.
2. A human reviews the plan; apply is done by an operator role with MFA, outside CI.

This path is **Designed, not run**: it needs a real AWS account and the OIDC provider, which this exercise
does not create.

## 6. Branch protection

The repository is public, so GitHub enforces the ruleset `protect-main` on the default branch:
- changes go through a pull request (required approvals are 0, because a sole owner cannot approve their own PR);
- the four jobs above must pass before merging;
- force pushes and deletion are blocked.

**Executed:** a direct push to `main` was rejected by the ruleset (`GH013`), and the Node 24 change went through
a pull request with all four checks green. The ruleset is a repository setting, not a file in the repository,
so it can be changed by the owner; it does not protect against an owner who disables it.

## 7. Known gaps

- The ruleset is a repository setting and the owner can bypass or change it; there is no second reviewer.
- Tool and package downloads are not checksum-verified (see section 3).
- No SBOM or image signing.
- The Trivy image scan only fails on fixed HIGH/CRITICAL findings; unfixed ones are ignored.
- The local pre-commit hook (`scripts/hooks/pre-commit`) runs gitleaks on staged changes; CI repeats it over the full history. Neither replaces rotating a secret that leaked.
