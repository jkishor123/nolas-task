"""Builds cloud-init.yaml from bootstrap.sh, so the script exists in one place only.

    python3 -I host/build-cloud-init.py          write host/cloud-init.yaml
    python3 -I host/build-cloud-init.py --check  fail if the file is out of date or too large
"""
import pathlib
import sys

HERE = pathlib.Path(__file__).resolve().parent
SCRIPT = HERE / "bootstrap.sh"
OUT = HERE / "cloud-init.yaml"
LIMIT = 16 * 1024  # EC2 user data limit in bytes

HEADER = """#cloud-config
# Generated from host/bootstrap.sh by host/build-cloud-init.py. Do not edit by hand.
write_files:
  - path: /usr/local/sbin/nolas-bootstrap.sh
    owner: root:root
    permissions: "0700"
    content: |
"""
FOOTER = """runcmd:
  - [bash, -c, "/usr/local/sbin/nolas-bootstrap.sh 2>&1 | tee -a /var/log/nolas-bootstrap.log"]
"""


def build() -> str:
    body = "".join(("      " + line if line.strip() else line) for line in SCRIPT.read_text().splitlines(keepends=True))
    if not body.endswith("\n"):
        body += "\n"
    return HEADER + body + FOOTER


def main() -> int:
    text = build()
    if "--check" in sys.argv:
        if not OUT.exists() or OUT.read_text() != text:
            print("host/cloud-init.yaml is out of date: run python3 -I host/build-cloud-init.py")
            return 1
        size = len(text.encode())
        if size > LIMIT:
            print(f"user data is {size} bytes, over the {LIMIT} byte EC2 limit")
            return 1
        print(f"cloud-init.yaml is up to date ({size} bytes of {LIMIT})")
        return 0
    OUT.write_text(text)
    print(f"wrote {OUT.name} ({len(text.encode())} bytes)")
    return 0


sys.exit(main())
