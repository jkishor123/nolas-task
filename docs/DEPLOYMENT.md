# Deployment, rollback, configuration changes and persistence limits

All commands and numbers below come from runs on the local kind cluster. The "limits" section lists what this
setup does not protect against.

## Deploy

```
make cluster-up   # Terraform: kind cluster, Traefik, cert-manager, metrics-server, Prometheus, Loki, Alloy
make deploy       # build the image, load it into kind, apply the issuer, helm upgrade --install the app
make verify       # send a mail through the ingress and find it in Mailpit
```

`make deploy` runs `helm upgrade --install mailer charts/mailer --wait`, so it either finishes with every pod
ready or fails. The image is loaded straight into the cluster's nodes (`kind load docker-image`); there is no
registry. A new version needs a new tag, which is set in three places and kept in step: the Makefile's `IMAGE`,
`image.tag` in `values.yaml`, and `appVersion` in `Chart.yaml`.

## How a rollout behaves

The Deployment has 2 replicas (the autoscaler allows 2 to 5), a rolling update with `maxUnavailable: 0` and
`maxSurge: 1`, and a PodDisruptionBudget that keeps at least one pod during voluntary disruptions. A new pod
must pass its readiness probe before an old one is removed.

**A measured problem and its fix.** With only the settings above, a rolling restart under constant load
(10 requests per second through the ingress) failed 6 requests out of 245 (about 2.4%): the old pod stopped
accepting connections before Traefik had stopped sending it traffic. The chart now gives every pod a
`preStop` step that sleeps for `shutdownDelaySeconds` (10) before the process receives the stop signal. The
grace period is 30 seconds, so the delay fits inside it. After the change, two further rolling restarts under
the same load served 704 of 704 requests successfully. A control run with no rollout also had no failures.

An earlier run right after a `helm upgrade` still showed 2 failures in 320. That load overlapped with the
previous revision's pods, which were still shutting down without the delay. Repeating the test after they had
gone was clean. The honest summary: the delay removes the failure for rollouts that start from the fixed
revision, and the test is a small, local one (not a statistical guarantee).

## Changing configuration

Non-secret settings live in the `mailer-config` ConfigMap, built from chart values. The pod template carries a
`checksum/config` annotation computed from the rendered ConfigMap, so **any change to a configuration value
changes the annotation and rolls the pods**. Without that, running pods would keep the old environment
variables, because they are read at start-up.

Observed:

```
helm upgrade mailer charts/mailer -n mailer --reuse-values --set config.rateLimitPerMinute=77 --wait
  -> ConfigMap RATE_LIMIT_PER_MINUTE = 77, pods replaced (new names)
helm rollback mailer 3 -n mailer --wait
  -> ConfigMap RATE_LIMIT_PER_MINUTE = 30 again, pods replaced
```

The API token is not part of this: it is generated once, kept across upgrades (its hash was identical before and
after) and never written to the ConfigMap. Changing the token means deleting the Secret deliberately and
upgrading, which will then generate a new one and invalidate old clients.

## Rollback

```
helm -n mailer history mailer      # lists revisions, newest last
helm -n mailer rollback mailer <revision> --wait
```

A rollback is a new revision (the history shows `Rollback to 3` as revision 5). It restores the chart
manifests and the values of that revision, including the checksum annotation, so the pods roll back too.
Checked: after the rollback the ConfigMap value was back to 30 and the app answered.

What a rollback does **not** undo:
- **Data.** Mailpit's stored messages stay. A rollback never touches the volume.
- **The Secret's token**, which is kept on purpose.
- **Anything outside the release**: the cluster issuer, the monitoring stack and the Terraform-managed platform.
- **Image availability.** Rolling back to an older tag works only if that image is still loaded in the nodes.
  kind has no registry, so older images disappear if the cluster is recreated.

## Persistence

Mailpit runs as a StatefulSet with one replica and a 256 MiB PersistentVolumeClaim on kind's default
local-path storage.

Checked: 33 messages were stored; the Mailpit pod was deleted and recreated; 33 messages were still there.

## Limits (what this setup does not give you)

- **One Mailpit replica, one volume.** While the pod is down (restart, node loss, an upgrade), `/send` returns
  502 and the request is lost, because the app has no queue or retry. The failure drill shows this on purpose.
- **The volume is tied to one node.** local-path storage lives on the node's disk. If that node is lost, so is
  the data. It is also deleted with the cluster.
- **No backups** of the volume, of Grafana, or of Prometheus and Loki data.
- **No automated rollback.** A failed `helm upgrade --wait` leaves the release in a failed state; the operator
  runs `helm rollback`. Using `--atomic` would roll back automatically.
- **No canary or blue-green.** A rolling update replaces pods gradually; if the new version is bad but passes
  its probes, it serves some traffic until someone notices (the alert would catch SMTP failures, not all
  defects).
- **Single cluster, single environment.** There is no staging, and the same chart values serve dev and demo.
  Environment separation for the cloud design is done in Terraform (`dev.tfvars`, `prod.tfvars`), not here.
- **The autoscaler's scale-up was not exercised under load.** It reads CPU (about 2% of the 70% target when idle),
  but a load test that triggers a scale-up has not been run.
- **Voluntary disruptions only.** The disruption budget does not protect against a node crash.

## Teardown

```
make down    # helm uninstall, then terraform destroy: the cluster, volumes and all data are removed
```
