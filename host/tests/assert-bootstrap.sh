#!/usr/bin/env bash
# Runs inside the test container after bootstrap.sh has run twice. Prints PASS/FAIL per check.
set -uo pipefail
fail=0
check() { # check "name" command...
  local name=$1; shift
  if "$@" >/dev/null 2>&1; then echo "PASS  $name"; else echo "FAIL  $name"; fail=1; fi
}
# shellcheck disable=SC2329  # called indirectly through check
has_line() { grep -qxF "$1" "$2"; }

check "runner user exists"                     id runner
check "runner user has no login shell"         test "$(getent passwd runner | cut -d: -f7)" = /sbin/nologin
check "runner user is not root"                test "$(id -u runner)" -ne 0
check "runner user is in the docker group"     bash -c 'id -nG runner | tr " " "\n" | grep -qx docker'
check "docker is installed"                    command -v docker
check "git and jq are installed"               bash -c 'command -v git && command -v jq'
check "runner software is installed"           test -x /opt/actions-runner/run.sh
check "runner version is recorded"             test "$(cat /opt/actions-runner/.nolas-version)" = 2.339.0
check "runner files belong to the runner user" test "$(stat -c %U /opt/actions-runner/run.sh)" = runner
check "runner is not registered yet"           test ! -e /opt/actions-runner/.runner
check "sshd password login is off"             has_line "PasswordAuthentication no" /etc/ssh/sshd_config.d/90-nolas.conf
check "sshd root login is off"                 has_line "PermitRootLogin no" /etc/ssh/sshd_config.d/90-nolas.conf
check "sysctl hardening file is present"       has_line "kernel.kptr_restrict = 2" /etc/sysctl.d/90-nolas-hardening.conf
check "docker log rotation is configured"      jq -e '."log-opts"."max-size" == "10m"' /etc/docker/daemon.json
check "security updates apply automatically"   bash -c 'grep -qE "^apply_updates = yes" /etc/dnf/automatic.conf && grep -qE "^upgrade_type = security" /etc/dnf/automatic.conf'
check "runner unit waits for registration"     has_line "ConditionPathExists=/opt/actions-runner/.runner" /etc/systemd/system/actions-runner.service
check "runner unit runs as the runner user"    has_line "User=runner" /etc/systemd/system/actions-runner.service
check "runner unit cannot gain privileges"     has_line "NoNewPrivileges=yes" /etc/systemd/system/actions-runner.service
check "bootstrap marker was written"           test -s /var/lib/nolas/bootstrap.done
check "no ssh key or runner token left behind" bash -c '! find /home /root /opt/actions-runner -maxdepth 2 \( -name authorized_keys -o -name .credentials \) | grep -q .'

# A wrong checksum must stop the script, and for that reason (the cached archive is kept, so no download is involved).
rm -rf /opt/actions-runner
out=$(RUNNER_SHA256=0000000000000000000000000000000000000000000000000000000000000000 /host/bootstrap.sh 2>&1) && rc=0 || rc=$?
if [ "$rc" -ne 0 ] && grep -q "checksum mismatch" <<<"$out"; then
  echo "PASS  a wrong checksum is rejected"
else
  echo "FAIL  a wrong checksum is rejected (exit $rc)"; fail=1
fi
exit $fail
