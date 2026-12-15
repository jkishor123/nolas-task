# Terraform state

Two separate topics: the **local demonstration state file** that is committed to this repo, and how
state would be stored, accessed, locked and separated in a **real cloud deployment**.

## 1. The committed state file

`terraform/envs/emulator/terraform.tfstate`

### What it represents
The result of running `terraform apply` on the `dev` environment (`terraform/envs/cloud`) against a
**local Moto server**, an open-source AWS emulator. It records 44 resources in 43 entries: the VPC,
two public and two private subnets, route tables, internet and NAT gateways, flow logs, the operator,
CI and app IAM roles with the GitHub OIDC provider, the encrypted and versioned state bucket with its
KMS key and policy, the runner VM with its security group and instance profile, and the secret container
for the application's SMTP credential.

It was written by Terraform (1.15.6), not by hand. It holds only synthetic data: Moto's fake account
`123456789012`, our placeholder `000000000000`, and the AWS documentation example key `AKIAIOSFODNN7EXAMPLE`
that Moto returns as the fake caller's user id. No real account, hostname, address or key appears in it.

`terraform/envs/emulator` reuses `main.tf`, `variables.tf`, `outputs.tf` and `versions.tf` from `envs/cloud`
through symlinks. The only file of its own is `provider.tf`, which points the provider at `127.0.0.1`
with fake credentials (and rejects any non-local URL). `make state` passes `enable_eks=false`, because Moto cannot
do EKS access entries, add-ons or Pod Identity: the committed state has no cluster. So the emulator applies exactly the same modules
and wiring as the cloud environment, and the two cannot drift apart.

### Reproduce it
```bash
source .venv/bin/activate
make state          # starts Moto, resets it, applies the dev environment, writes the state file
make check-state    # 32 checks of security rules and wiring against the recorded state
make emulator-down  # stops Moto
```
A second run gives the same resources with different generated ids (verified: same 43 entries, 32/32 checks).

### Inspect it
```bash
make state-list
terraform -chdir=terraform/envs/emulator state show 'module.network.aws_route.private_nat'
jq -r '.resources[] | select(.type=="aws_instance") | .instances[0].attributes.metadata_options[0].http_tokens' \
  terraform/envs/emulator/terraform.tfstate
```
`scripts/check_state.py` reads the file only. It checks, for example, that the private route points at the
NAT gateway and not the internet gateway, that the VM is private with no key pair and IMDSv2, that the state
bucket admits exactly the CI and operator role ARNs found in the state, and that the operator's Session
Manager tag equals the tag on the VM. It also fails if any account id other than the two synthetic ones appears.

### What this evidence is worth
- **Proves:** the configuration is accepted by the real provider, the modules connect as designed, and the
  recorded attributes carry the security properties the tests assert.
- **Does not prove:** that real AWS would accept every call, that IAM policies grant or deny what they say,
  or that traffic can flow. See [LIMITS.md](LIMITS.md).
- **Emulator differences are recorded, not hidden:** detailed monitoring is off in this run because Moto
  cannot do it, and the recorded `associate_public_ip_address` is `true` although the instance has no public
  address (a Moto quirk). Both are explained in `LIMITS.md`.

## 2. State in a real cloud deployment

Implemented by `terraform/modules/state-backend` and tested (9 tests, plus wiring tests in the root environment).

| Concern | Design |
|---|---|
| **Storage** | One S3 bucket per environment. Versioned, encrypted with a customer-managed KMS key with rotation, all four public-access blocks on, plain HTTP denied. Old versions are kept at least 30 days (default 90) so a bad apply can be rolled back. |
| **Access** | The bucket policy contains only `Deny` statements. Anyone who is not the CI role or the operator role is denied, including other administrators. Grants come from IAM: the CI role gets read and write on its own prefix (`<env>/*`) and is otherwise read-only (it uses the broad managed `ReadOnlyAccess`, so separate buckets per environment, not prefixes, are the real isolation; see [LIMITS.md](LIMITS.md)). Developers and the application never get access. |
| **Locking** | Native S3 lock files (`use_lockfile = true`, Terraform 1.10 or later). No DynamoDB table to operate. |
| **Environment separation** | A separate bucket and key prefix per environment (`nolas-dev-tfstate-...`, `nolas-prod-tfstate-...`), different network ranges, and a different CI trust: prod accepts only the protected GitHub environment `prod`. Ideally each environment is a separate AWS account; the tfvars files are written so that is a change of credentials only. |
| **Secrets in state** | State can contain secret values. This repo keeps application secrets out of Terraform state by creating only the secret container; the value is set out of band. Read access to the bucket is limited as above. |

### Backend block for another stack
```hcl
terraform {
  backend "s3" {
    bucket       = "nolas-dev-tfstate-<account>"   # output state_backend_config.bucket
    key          = "dev/<stack>/terraform.tfstate"  # the dev/ prefix is what the CI role may use
    region       = "eu-central-1"
    encrypt      = true
    use_lockfile = true
  }
}
```

### Bootstrapping order (the chicken and the egg)
The bucket cannot store its own state until it exists, and its policy names roles that live in the same
configuration. In a real rollout:
1. Apply `envs/cloud` once with **local state** from an operator session.
2. Add the backend block above and run `terraform init -migrate-state`.
3. Delete the local state file and apply everything else normally.

Terraform orders the resources correctly in a single apply (the dependency graph has no cycle between the
bucket and the roles). It has not been applied to real AWS in this project.

### Recovery
Restore a previous object version in S3, or `terraform state pull` and `push` from a known-good copy.
Do not edit state by hand except through `terraform state` commands.
