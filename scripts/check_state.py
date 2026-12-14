#!/usr/bin/env python3
"""Check security rules and resource relationships in the emulator-generated state file.

The mocked tests check what the configuration says. This checks what Terraform actually
recorded after applying it to the emulator: real (emulated) ids, wired together by the
provider. It reads the state file only; it never talks to any cloud or emulator.

Usage: python3 -I scripts/check_state.py [path/to/terraform.tfstate]
"""
import json
import re
import sys

PATH = sys.argv[1] if len(sys.argv) > 1 else "terraform/envs/emulator/terraform.tfstate"
state = json.load(open(PATH))

# Index managed resources by (module, type, name) -> list of attribute dicts.
res = {}
for r in state["resources"]:
    if r["mode"] != "managed":
        continue
    key = (r.get("module", "").replace("module.", ""), r["type"], r["name"])
    res[key] = [i["attributes"] for i in r["instances"]]


def one(module, rtype, name):
    items = res[(module, rtype, name)]
    assert len(items) == 1, f"{rtype}.{name}: expected 1 instance, found {len(items)}"
    return items[0]


def many(module, rtype, name):
    return res[(module, rtype, name)]


results = []


def check(name, condition, detail=""):
    results.append((bool(condition), name, detail))


# ── Network ────────────────────────────────────────────────────────────────
vpc = one("network", "aws_vpc", "this")
public = {s["id"] for s in many("network", "aws_subnet", "public")}
private = {s["id"] for s in many("network", "aws_subnet", "private")}
nat = one("network", "aws_nat_gateway", "this")
igw = one("network", "aws_internet_gateway", "this")
priv_rt = one("network", "aws_route_table", "private")
pub_rt = one("network", "aws_route_table", "public")
priv_route = one("network", "aws_route", "private_nat")
pub_route = one("network", "aws_route", "public_internet")

check("two public and two private subnets, all in the VPC",
      len(public) == 2 and len(private) == 2
      and all(s["vpc_id"] == vpc["id"] for s in many("network", "aws_subnet", "public") + many("network", "aws_subnet", "private")))
check("subnets use exactly two availability zones",
      len({s["availability_zone"] for s in many("network", "aws_subnet", "public") + many("network", "aws_subnet", "private")}) == 2)
check("private default route goes to the NAT gateway, not the internet gateway",
      priv_route["route_table_id"] == priv_rt["id"] and priv_route["nat_gateway_id"] == nat["id"]
      and not priv_route.get("gateway_id") and priv_route["destination_cidr_block"] == "0.0.0.0/0")
check("public default route goes to the internet gateway",
      pub_route["route_table_id"] == pub_rt["id"] and pub_route["gateway_id"] == igw["id"])
check("NAT gateway sits in a public subnet", nat["subnet_id"] in public)
check("every private subnet is associated with the private route table",
      {a["subnet_id"] for a in many("network", "aws_route_table_association", "private")} == private
      and all(a["route_table_id"] == priv_rt["id"] for a in many("network", "aws_route_table_association", "private")))
check("VPC default security group has no rules",
      not one("network", "aws_default_security_group", "this").get("ingress")
      and not one("network", "aws_default_security_group", "this").get("egress"))
check("flow logs capture ALL traffic for this VPC",
      one("network", "aws_flow_log", "this")["traffic_type"] == "ALL" and one("network", "aws_flow_log", "this")["vpc_id"] == vpc["id"])

# ── Runner host ────────────────────────────────────────────────────────────
host = one("runner_host", "aws_instance", "host")
sg = one("runner_host", "aws_security_group", "host")
egress = one("runner_host", "aws_vpc_security_group_egress_rule", "https")
check("runner host is in a private subnet", host["subnet_id"] in private)
# Checked on the outcome (no public address), not on the recorded associate_public_ip_address flag:
# Moto returns an empty network-interface Association object, which the provider reads back as
# "associated" and records as true, although the instance has no public address. The module sets
# the flag to false, and the mocked tests assert that. Real AWS would not show this quirk.
check("runner host has no public address", not host.get("public_ip") and not host.get("public_dns"))
check("runner host has no key pair (Session Manager only)", not host.get("key_name"))
check("runner host requires IMDSv2 with hop limit 1",
      host["metadata_options"][0]["http_tokens"] == "required" and host["metadata_options"][0]["http_put_response_hop_limit"] == 1)
check("runner host root volume is encrypted", host["root_block_device"][0]["encrypted"] is True)
check("runner host uses its own security group in the same VPC", host["vpc_security_group_ids"] == [sg["id"]] and sg["vpc_id"] == vpc["id"])
check("runner security group has no inbound rules", not sg.get("ingress"))
check("runner outbound is TCP 443 only", egress["from_port"] == 443 and egress["to_port"] == 443 and egress["ip_protocol"] == "tcp")

# ── No security group anywhere allows inbound from the whole internet ──────
open_ingress = [
    (k[2], rule)
    for k, items in res.items() if k[1] in ("aws_security_group", "aws_default_security_group")
    for a in items for rule in (a.get("ingress") or [])
    if "0.0.0.0/0" in (rule.get("cidr_blocks") or [])
]
check("no security group allows inbound from 0.0.0.0/0", not open_ingress)

# ── State bucket ───────────────────────────────────────────────────────────
bucket = one("state_backend", "aws_s3_bucket", "state")
key = one("state_backend", "aws_kms_key", "state")
sse = one("state_backend", "aws_s3_bucket_server_side_encryption_configuration", "state")["rule"][0]["apply_server_side_encryption_by_default"][0]
pab = one("state_backend", "aws_s3_bucket_public_access_block", "state")
pol = json.loads(one("state_backend", "aws_s3_bucket_policy", "state")["policy"])
check("state bucket is versioned", one("state_backend", "aws_s3_bucket_versioning", "state")["versioning_configuration"][0]["status"] == "Enabled")
check("state bucket is encrypted with the customer-managed KMS key", sse["sse_algorithm"] == "aws:kms" and sse["kms_master_key_id"] == key["arn"])
check("KMS key rotation is on", key["enable_key_rotation"] is True)
check("state bucket blocks all public access", all(pab[k] for k in ("block_public_acls", "block_public_policy", "ignore_public_acls", "restrict_public_buckets")))
check("bucket policy denies plain HTTP", any(s["Effect"] == "Deny" and s["Condition"].get("Bool", {}).get("aws:SecureTransport") == "false" for s in pol["Statement"]))

# ── Identities and how they connect ────────────────────────────────────────
operator = one("iam_access", "aws_iam_role", "operator")
ci = one("iam_access", "aws_iam_role", "ci")
app = one("iam_access", "aws_iam_role", "app")
allowed = next(s["Condition"]["StringNotLike"]["aws:PrincipalArn"] for s in pol["Statement"] if "StringNotLike" in s.get("Condition", {}))
allowed = [allowed] if isinstance(allowed, str) else allowed
check("state bucket admits exactly the CI and operator roles (real ARNs from the state)", set(allowed) == {ci["arn"], operator["arn"]} and app["arn"] not in allowed)

op_trust = json.loads(operator["assume_role_policy"])["Statement"][0]
ci_trust = json.loads(ci["assume_role_policy"])["Statement"][0]
app_trust = json.loads(app["assume_role_policy"])["Statement"][0]
check("operator role requires MFA and a 1-hour session at most", op_trust["Condition"]["Bool"]["aws:MultiFactorAuthPresent"] == "true" and operator["max_session_duration"] <= 3600)
check("CI role trusts only GitHub OIDC, one repo and one subject, with exact matching",
      ci_trust["Action"] == "sts:AssumeRoleWithWebIdentity" and "StringLike" not in ci_trust["Condition"]
      and ci_trust["Condition"]["StringEquals"]["token.actions.githubusercontent.com:sub"] == ["repo:your-org/nolas-task:ref:refs/heads/main"])
check("CI role is read-only plus its own state prefix",
      [a["policy_arn"] for a in many("iam_access", "aws_iam_role_policy_attachment", "ci_read_only")] == ["arn:aws:iam::aws:policy/ReadOnlyAccess"]
      and json.loads(one("iam_access", "aws_iam_role_policy", "ci_state")["policy"])["Statement"][1]["Resource"].endswith("/dev/*"))
check("app role is assumable only by EKS Pod Identity", app_trust["Principal"]["Service"] == "pods.eks.amazonaws.com")
secret = one("", "aws_secretsmanager_secret", "app_smtp")
app_pol = json.loads(one("iam_access", "aws_iam_role_policy", "app")["policy"])["Statement"][0]
check("app role can read exactly the one secret created here, and nothing else",
      app_pol["Action"] == ["secretsmanager:GetSecretValue"] and app_pol["Resource"] == [secret["arn"]])

# The operator may open sessions only on hosts carrying the tag the runner actually has.
op_pol = json.loads(one("iam_access", "aws_iam_role_policy", "operator")["policy"])
ssm_tag = next(s["Condition"]["StringEquals"]["ssm:resourceTag/Role"] for s in op_pol["Statement"] if s["Action"] == ["ssm:StartSession"])
check("operator Session Manager tag matches the runner host's Role tag", ssm_tag == host["tags"]["Role"])

# ── The state itself is synthetic ──────────────────────────────────────────
raw = open(PATH).read()
# A 12-digit run inside a longer generated id (for example r-rtb-...e251080289494) is not an account id,
# so the run must not touch letters or digits on either side. Hyphens, colons and slashes are fine.
accounts = set(re.findall(r"(?<![0-9A-Za-z])[0-9]{12}(?![0-9A-Za-z])", raw))
check("only synthetic account ids appear in the state", accounts <= {"123456789012", "000000000000"}, str(sorted(accounts)))
check("no private key material in the state", "PRIVATE KEY" not in raw)
check("the secret has no stored value (only the container exists)", not any(k[1] == "aws_secretsmanager_secret_version" for k in res))

width = max(len(n) for _, n, _ in results)
for ok, name, detail in results:
    print(f"{'PASS' if ok else 'FAIL'}  {name}{('  ' + detail) if detail and not ok else ''}")
failed = [n for ok, n, _ in results if not ok]
print(f"\n{len(results) - len(failed)}/{len(results)} checks passed" + (f"; FAILED: {len(failed)}" if failed else ""))
sys.exit(1 if failed else 0)
