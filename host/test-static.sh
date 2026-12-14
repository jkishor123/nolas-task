#!/usr/bin/env bash
# Static checks for the host bootstrap: generated file is current, shellcheck, cloud-init schema.
# Needs only Docker (shellcheck and cloud-init run in containers, so nothing is installed on the machine).
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

echo "--- cloud-init.yaml is generated from bootstrap.sh and fits the EC2 limit"
python3 -I "$here/build-cloud-init.py" --check

echo "--- shellcheck"
docker run --rm -v "$here":/mnt:ro koalaman/shellcheck:stable -x /mnt/bootstrap.sh /mnt/test-bootstrap.sh /mnt/test-static.sh /mnt/tests/assert-bootstrap.sh
echo "ok"

echo "--- cloud-init schema (cloud-init from Amazon Linux 2023, the host's own distribution)"
docker run --rm --platform linux/amd64 -v "$here":/h:ro amazonlinux:2023 sh -c '
  dnf -y -q install cloud-init >/dev/null 2>&1
  cloud-init schema --config-file /h/cloud-init.yaml'
