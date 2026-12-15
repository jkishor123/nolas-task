# Access model

Who can reach what, how each credential is obtained and limited, and where cloud IAM, Kubernetes RBAC and
network rules each draw their line.

**Status legend:** `Built` = in the Terraform and covered by tests; `Designed` = specified here, not yet built.

## 1. The boundary: IAM, RBAC and network

| Layer | Question it answers | Where it lives | Status |
|---|---|---|---|
| **Cloud IAM** | Who may call AWS APIs, and which ones? | `modules/iam-access` (operator, CI, app roles), the state bucket policy | Built |
| **Kubernetes RBAC** | Once inside the cluster, who may do what to which objects? | Roles, RoleBindings and ServiceAccounts in the kind demo; EKS access entries in the cloud design (`modules/eks`) | Access entries Built; in-cluster roles and bindings Designed |
| **Network** | Which hosts and ports can reach each other? | Security groups and routes (`network`, `runner-host`); NetworkPolicies and ingress in the cluster | Built (cloud side); Designed (cluster side) |

The layers do not substitute for each other. IAM decides whether an identity can *reach* the cluster API;
RBAC decides what that identity can *do* there; the network decides whether a packet gets to the endpoint
at all. A mistake in one is meant to be contained by the others: for instance, a leaked CI token cannot
change infrastructure (IAM is read-only), and a pod that is compromised cannot call another pod's database
(network policy) or another secret (RBAC and its own narrow cloud role).

## 2. Actors and credentials

| Actor | Reaches | How the credential is obtained | Scope | Lifetime, rotation, revocation | Kept out of git and logs by | Status |
|---|---|---|---|---|---|---|
| **Operator (human)** | AWS | Signs in through the identity provider or SSO, then assumes the `operator` role with MFA | Describe their own EKS cluster; start Session Manager sessions on hosts tagged `Role=runner`. No admin rights. | Sessions last at most 1 hour. Revoke by removing the person from `operator_principal_arns`; existing sessions expire on their own | No long-lived keys exist to leak. MFA is required in the trust policy (`Bool aws:MultiFactorAuthPresent`) | Built |
| **CI (GitHub Actions)** | AWS | The workflow exchanges its OIDC token for the `ci` role (`AssumeRoleWithWebIdentity`) | Read-only on AWS (the broad managed `ReadOnlyAccess`; see the caveat in [LIMITS.md](LIMITS.md)), plus read and write on its own environment's prefix of the state bucket. It plans; it cannot apply | Session at most 1 hour. Revoke by changing `ci_subjects`, deleting the role, or removing the OIDC provider | Nothing is stored in GitHub secrets. Trust is an exact match on repo and ref (`StringEquals`, never wildcards); prod trusts only the protected `prod` environment | Built |
| **Operator, CI** | Kubernetes API | EKS access entries map the IAM roles to Kubernetes identities; the kind demo uses the local kubeconfig | Operator: `AmazonEKSClusterAdminPolicy` on its own cluster only. CI: `AmazonEKSEditPolicy` scoped to the namespaces in `ci_namespaces` (default `mailer`), so no cluster-wide objects and no RBAC changes. The cluster creator gets no hidden admin rights (`bootstrap_cluster_creator_admin_permissions = false`) and the `aws-auth` ConfigMap is not used (authentication mode `API`) | Same as the IAM session; access entries are removed in Terraform | `kubeconfig*` is ignored by git | Built (`modules/eks`, mocked tests, never applied); the kind demo uses the local kubeconfig |
| **In-cluster users** | Kubernetes objects | Through the identities above | RBAC: a `viewer` that can read and a `deployer` that can change workloads in one namespace; no cluster-wide secrets access. Proven with `kubectl auth can-i` | Revoke by deleting the binding | n/a | Designed |
| **Runner host (management)** | The Linux VM | Session Manager only. There is no SSH key pair, no inbound port, and no public address | Only principals whose policy allows `ssm:StartSession` on hosts tagged `Role=runner` | Revoke by changing the operator policy or the tag | Nothing to leak: no key exists. `guard-no-ssh-key` fails the build if `key_name` is added | Built |
| **Runner host (its own identity)** | AWS | The instance profile (`AmazonSSMManagedInstanceCore` only) | Talk to Session Manager. Nothing else | Credentials are issued by the instance metadata service, which requires IMDSv2 with hop limit 1 so containers on the host cannot read them | No keys in user data or code | Built |
| **Application** | AWS | **EKS Pod Identity**: the pod's service account is bound to the `app` role by an association; no static keys | `secretsmanager:GetSecretValue` on exactly one secret | Credentials are short-lived and refreshed automatically. Revoke by deleting the association or the role | No keys in the image, environment or repository | Built (role in `iam-access`, association in `modules/eks`, mocked tests). Not yet used by the chart: see section 5 |
| **Application secrets** | The SMTP credential | The secret **container** is created by Terraform; the value is set out of band with `aws secretsmanager put-secret-value` | Readable only by the `app` role above | Rotate by writing a new value. Automatic rotation is a documented gap | The value never enters Terraform code or state (`check_state.py` fails if a secret version appears). Locally on kind, a generated Kubernetes Secret is used instead | Cloud side Built; local side Designed |

## 3. Boundary decisions worth defending

- **No human or CI key is long-lived.** Operators federate and assume a role; CI uses OIDC. There is nothing
  to rotate because there is nothing stored.
- **CI cannot change infrastructure.** It is `ReadOnlyAccess` plus its own state prefix. A compromised
  pipeline can read, and can corrupt its own state file (which is versioned), but cannot create or delete resources.
- **The state bucket denies by default.** Only the CI and operator roles are admitted; even other
  administrators in the account are denied.
- **Trust is exact, not pattern-based.** The CI role matches `repo:<owner>/<name>:<ref>` with `StringEquals`.
  A fork, another branch or another repository cannot assume it.
- **The root account is never a principal.** The operator and bucket allow-lists reject `:root` at validation time.
- **One role per purpose.** Operator, CI and application roles are distinct, and a test asserts that, and that
  the application role is not on the state bucket's allow-list.
- **Management access is auditable and keyless.** Session Manager replaces SSH. (Session recording to a log
  destination is not yet configured; see [LIMITS.md](LIMITS.md).)

## 4. How this is verified today

| Rule | Check |
|---|---|
| Operator requires MFA, sessions at most 1 hour, no root principal | `iam-access` test `operator_role_requires_mfa_and_short_sessions`; `check_state.py` on the recorded state |
| CI trusts OIDC with exact repo and ref, read-only plus its own prefix | `ci_role_trusts_only_this_repo_and_branch_via_oidc`, `ci_role_is_plan_only_and_scoped_to_its_state_prefix` |
| App role is Pod Identity only and reads exactly one secret | `app_role_uses_pod_identity_and_reads_only_its_secret`; the root test `the_three_roles_are_distinct` |
| No inbound access to the runner, no key pair, IMDSv2, private subnet | `runner-host` tests; `guard-no-ssh-key`; the root test `runner_lives_in_a_private_subnet_of_this_vpc` |
| Operator session tag equals the host's tag | Root test `runner_tag_is_the_tag_the_operator_policy_requires`; `check_state.py` |
| State bucket admits exactly CI and operator, never the app | Root test `state_bucket_admits_exactly_the_ci_and_operator_roles`; `check_state.py` |
| No wildcard actions in inline policies | `no_inline_policy_uses_star_actions` |
| API is private unless ranges are listed; `0.0.0.0/0` is rejected | `eks` tests `api_is_private_by_default`, `public_endpoint_is_limited_to_listed_ranges`, `refuses_to_open_the_api_to_everyone` |
| Only access entries grant Kubernetes access; no hidden creator admin | `eks` test `only_access_entries_grant_kubernetes_access` |
| Operator is cluster admin, CI is namespace-scoped, wildcard namespace rejected | `eks` tests `operator_is_admin_and_ci_is_limited_to_its_namespaces`, `ci_cannot_be_given_a_wildcard_namespace` |
| The right IAM roles reach the cluster, and they are three different roles | Root tests `cluster_grants_kubernetes_access_to_the_right_roles`, `cluster_is_named_as_the_operator_policy_expects` |
| App credentials go to exactly one service account | `eks` test `app_role_is_bound_to_exactly_one_service_account` |
| Pods cannot read node credentials; no node SSH; nodes have no inbound from the internet | `eks` tests `nodes_are_hardened_and_have_no_remote_access`, `node_security_group_has_no_inbound_from_the_internet` |
| Add-ons are created in an order that lets nodes become Ready | `make check-eks-order` (reads `terraform graph`) |

These checks show what the policies say. Whether AWS grants or denies a given request is not proven here
(see [LIMITS.md](LIMITS.md)).

## 5. What is still open
- **The chart does not use Pod Identity yet.** The association binds the app role to service account `mailer` in namespace `mailer`, but the chart defines no such service account (it sets `automountServiceAccountToken: false`) and the app sends mail over SMTP; it does not call Secrets Manager. Wiring that is not built.
- RBAC roles, bindings and NetworkPolicies in the kind demo, with `kubectl auth can-i` evidence.
- Session Manager logging, and automatic secret rotation.
