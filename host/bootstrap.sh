#!/usr/bin/env bash
# First-boot setup for the CI runner host (Amazon Linux 2023, x86_64).
#
# Installs Docker and the GitHub Actions runner software, creates an unprivileged runner user, applies a
# small hardening baseline and turns on automatic security updates. Safe to run again: every step checks
# its own result first. It does NOT register the runner: that needs a short-lived token which must not live
# in this file or in user data (see host/README.md).
#
# Management is Session Manager only. There is no SSH key pair and no inbound port, so the script also
# makes sure sshd is off.
set -euo pipefail

RUNNER_VERSION="${RUNNER_VERSION:-2.339.0}"
# SHA-256 of actions-runner-linux-x64-<version>.tar.gz, copied from the release notes. Change both together.
RUNNER_SHA256="${RUNNER_SHA256:-f0838d46be1acab720e7d01fdb60ff7b3b5b6c763c3de9d045aadfcbbb4a1599}"
RUNNER_USER="${RUNNER_USER:-runner}"
RUNNER_DIR="${RUNNER_DIR:-/opt/actions-runner}"
CACHE_DIR="${CACHE_DIR:-/var/cache/nolas}"
STATE_DIR=/var/lib/nolas

log() { printf '[bootstrap] %s\n' "$*"; }
die() { printf '[bootstrap] ERROR: %s\n' "$*" >&2; exit 1; }
# A container used for testing has no systemd: the service steps are skipped there.
have_systemd() { [ -d /run/systemd/system ]; }

[ "$(id -u)" -eq 0 ] || die "run as root"
# shellcheck disable=SC1091
. /etc/os-release
[ "${ID:-}" = "amzn" ] && [ "${VERSION_ID:-}" = "2023" ] || die "needs Amazon Linux 2023, found ${PRETTY_NAME:-unknown}"
[ "$(uname -m)" = "x86_64" ] || die "the runner archive pinned here is x86_64"

log "packages"
dnf -y -q install docker git jq tar gzip shadow-utils libicu dnf-automatic

log "unprivileged user: ${RUNNER_USER}"
if ! id "$RUNNER_USER" >/dev/null 2>&1; then
  useradd --system --create-home --home-dir "/home/${RUNNER_USER}" --shell /sbin/nologin "$RUNNER_USER"
fi
# Members of the docker group are root-equivalent on this host: see docs/CI-TRUST-MODEL.md.
usermod -aG docker "$RUNNER_USER"

log "hardening baseline"
install -d -m 0755 /etc/sysctl.d /etc/ssh/sshd_config.d /etc/docker
cat > /etc/sysctl.d/90-nolas-hardening.conf <<'CONF'
kernel.kptr_restrict = 2
kernel.dmesg_restrict = 1
net.ipv4.conf.all.rp_filter = 1
net.ipv4.conf.all.accept_redirects = 0
net.ipv4.conf.all.send_redirects = 0
net.ipv4.tcp_syncookies = 1
fs.protected_hardlinks = 1
fs.protected_symlinks = 1
CONF
cat > /etc/ssh/sshd_config.d/90-nolas.conf <<'CONF'
PasswordAuthentication no
PermitRootLogin no
CONF
cat > /etc/docker/daemon.json <<'CONF'
{
  "log-driver": "json-file",
  "log-opts": { "max-size": "10m", "max-file": "3" },
  "live-restore": true
}
CONF

log "automatic security updates"
if [ -f /etc/dnf/automatic.conf ]; then
  sed -i -E 's/^#?\s*upgrade_type\s*=.*/upgrade_type = security/; s/^#?\s*apply_updates\s*=.*/apply_updates = yes/' /etc/dnf/automatic.conf
else
  die "dnf-automatic did not install /etc/dnf/automatic.conf"
fi

log "GitHub Actions runner ${RUNNER_VERSION}"
if [ -x "${RUNNER_DIR}/run.sh" ] && [ "$(cat "${RUNNER_DIR}/.nolas-version" 2>/dev/null)" = "$RUNNER_VERSION" ]; then
  log "already installed, skipping download"
else
  archive="actions-runner-linux-x64-${RUNNER_VERSION}.tar.gz"
  install -d -m 0755 "$CACHE_DIR"
  if [ ! -s "${CACHE_DIR}/${archive}" ]; then
    curl -fsSL --retry 3 -o "${CACHE_DIR}/${archive}" \
      "https://github.com/actions/runner/releases/download/v${RUNNER_VERSION}/${archive}"
  fi
  echo "${RUNNER_SHA256}  ${CACHE_DIR}/${archive}" | sha256sum -c - >/dev/null || die "checksum mismatch for ${archive}"
  install -d -m 0755 "$RUNNER_DIR"
  tar -xzf "${CACHE_DIR}/${archive}" -C "$RUNNER_DIR"
  echo "$RUNNER_VERSION" > "${RUNNER_DIR}/.nolas-version"
  chown -R "${RUNNER_USER}:${RUNNER_USER}" "$RUNNER_DIR"
fi

# The unit stays idle until someone registers the runner (config.sh writes .runner).
cat > /etc/systemd/system/actions-runner.service <<CONF
[Unit]
Description=GitHub Actions runner
After=network-online.target docker.service
Wants=network-online.target
ConditionPathExists=${RUNNER_DIR}/.runner

[Service]
User=${RUNNER_USER}
WorkingDirectory=${RUNNER_DIR}
ExecStart=${RUNNER_DIR}/run.sh
Restart=always
RestartSec=10
NoNewPrivileges=yes
PrivateTmp=yes

[Install]
WantedBy=multi-user.target
CONF

if have_systemd; then
  log "services"
  sysctl --system >/dev/null
  systemctl daemon-reload
  systemctl enable --now docker.service dnf-automatic.timer
  systemctl enable actions-runner.service
  # sshd is not used: Session Manager is the only way in.
  systemctl disable --now sshd.service 2>/dev/null || true
else
  log "no systemd here (container test): skipping service steps"
fi

install -d -m 0755 "$STATE_DIR"
date -u +%FT%TZ > "${STATE_DIR}/bootstrap.done"
log "done. Register the runner through Session Manager (see host/README.md)."
