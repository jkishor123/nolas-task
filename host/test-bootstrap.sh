#!/usr/bin/env bash
# Runs bootstrap.sh twice in a throwaway Amazon Linux 2023 container and checks the result.
# This is a real execution of the script, but not of a real VM: systemd, sshd and the unattended-upgrade
# timer are only checked as files, not as running services.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cache="$(cd "$here/.." && pwd)/.cache/runner"
mkdir -p "$cache"

docker run --rm --platform linux/amd64 \
  -v "$here":/host:ro -v "$cache":/var/cache/nolas \
  amazonlinux:2023 bash -euo pipefail -c '
    echo "--- first run";  /host/bootstrap.sh
    echo "--- second run (must be a no-op that still succeeds)"; /host/bootstrap.sh
    echo "--- checks";     /host/tests/assert-bootstrap.sh
  '
