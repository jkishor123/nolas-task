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
| `terraform` | `make test-modules test-envs guard-no-ssh-key`: fmt, validate, `terraform test`, tflint, checkov, no-SSH-key guard | none | Executed locally (`make test`); the GitHub run is Executed once pushed |
| `app-and-chart` | App unit tests, `helm lint`, `helm template` into kubeconform, image build, Trivy image scan (HIGH/CRITICAL, fixed only) | none | Tests and chart Executed locally; image scan is Static until the first GitHub run |
| `recorded-state` | `make state check-state` against a Moto server on localhost with dummy keys | dummy (`test`/`test`) | Executed locally |
| `repo-hygiene` | actionlint, gitleaks over full history, Trivy config scan | none | actionlint Executed locally (clean); gitleaks and Trivy config Static until the first GitHub run |

Not in CI, by design: `make cluster-up`, `deploy`, `verify`, `drill`. They need Docker-in-Docker and a kind
cluster and are run by hand.

## 3. Supply chain choices

- **Actions are pinned to commit SHAs**, with the tag in a comment. A moved tag cannot change what runs.
- **Provider lock files carry hashes for Linux and macOS** (`terraform providers lock` for `linux_amd64`,
  `linux_arm64`, `darwin_amd64`, `darwin_arm64`), so the runner verifies the same providers used locally.
- **Tool versions are pinned** (Terraform, actionlint, gitleaks, kubeconform); downloads come from the
  vendors' release pages. Checksums of those downloads are not verified yet (a known gap).
- **Python packages**: the app's `requirements.txt` is pinned; checkov and moto are installed unpinned in CI
  (a known gap: pin them or use a hash-locked requirements file).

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

## 6. Branch protection (to set on GitHub, not in code)

Require the four jobs above to pass, require a pull request before merging to `main`, and block force pushes.
These are repository settings and are not enforceable from the repository's files.

## 7. Known gaps

- Tool and package downloads are not checksum-verified (see section 3).
- No SBOM or image signing.
- The Trivy image scan only fails on fixed HIGH/CRITICAL findings; unfixed ones are ignored.
- The local pre-commit hook (`scripts/hooks/pre-commit`) runs gitleaks on staged changes; CI repeats it over the full history. Neither replaces rotating a secret that leaked.
