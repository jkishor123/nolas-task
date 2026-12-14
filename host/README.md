# Runner host bootstrap

First-boot setup for the CI runner VM from `terraform/modules/runner-host` (Amazon Linux 2023, x86_64).

| File | Purpose |
|---|---|
| `bootstrap.sh` | The setup: packages, `runner` user, hardening baseline, automatic security updates, runner download with checksum, idle systemd unit. Idempotent. |
| `cloud-init.yaml` | **Generated** from `bootstrap.sh` by `build-cloud-init.py`. This is what Terraform passes as `user_data`. Do not edit it by hand. |
| `build-cloud-init.py` | Regenerates it (`python3 -I host/build-cloud-init.py`); `--check` fails if it is stale or over EC2's 16 KiB limit. |
| `test-static.sh` | Generated file is current, shellcheck, `cloud-init schema`. |
| `test-bootstrap.sh`, `tests/` | Runs the script twice in an Amazon Linux 2023 container and asserts the result. |

Run everything with `make test-host` (needs Docker; the first run downloads the runner archive into `.cache/`).

## What it does not do

- **It does not register the runner.** Registration needs a short-lived token from GitHub. The host's role can only talk
  to Session Manager, and a token in user data would sit in the instance metadata and in Terraform state.
- **It does not run on a real VM in this repository.** The test is a container: systemd units, sshd and the update
  timer are checked as files only. See [../docs/LIMITS.md](../docs/LIMITS.md).

## Registering the runner (by an operator, for a private repository)

1. Open a Session Manager session on the host (the operator role needs the matching `Role=runner` tag).
2. In GitHub, create a registration token for the repository (Settings, Actions, Runners, New self-hosted runner).
   It expires after about an hour.
3. On the host:
   ```
   sudo -u runner /opt/actions-runner/config.sh --unattended --url https://github.com/<owner>/<repo> --token <TOKEN>
   sudo systemctl restart actions-runner
   ```
4. The unit has `ConditionPathExists=/opt/actions-runner/.runner`, so it starts only after step 3 created that file.

Do not do this for a public repository: see [../docs/CI-TRUST-MODEL.md](../docs/CI-TRUST-MODEL.md).

## Changing the runner version

Edit `RUNNER_VERSION` and `RUNNER_SHA256` together in `bootstrap.sh` (the checksum is in the release notes), then
run `python3 -I host/build-cloud-init.py` and `make test-host`. A changed `user_data` replaces the instance.
