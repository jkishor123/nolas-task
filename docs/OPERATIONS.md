# Operations: monitoring, alerting, failure drill, incident response

Everything here ran on the local kind cluster. Nothing in this document was tested on a real cloud.

## What is monitored

| Signal | Where it comes from | Where to look |
|---|---|---|
| Metrics | The app exposes `/metrics` on its own port (9100, not routed by the ingress) (emails sent, SMTP errors, HTTP requests, latency). A `ServiceMonitor` makes Prometheus scrape it. kube-state-metrics and node-exporter cover the cluster. | Prometheus: `http://prometheus.localtest.me` |
| Logs | The app writes one JSON line per event. Alloy (one pod per node) reads container logs and pushes them to Loki, labelled with namespace, pod, container and app. | Grafana, Explore, data source **Loki**: `http://grafana.localtest.me` |
| Alerts | `PrometheusRule` objects in the chart, evaluated by Prometheus, routed by Alertmanager. | `http://alertmanager.localtest.me` |

Useful log queries:

```
{namespace="mailer", app="mailer"}                           # everything from the app
{namespace="mailer", app="mailer"} |= "smtp send failed"     # delivery failures
{namespace="mailer", app="mailer"} != "kube-probe"           # hide health-probe noise
```

Grafana's login (`admin` / `admin-local-only`) is a local-only placeholder. Prometheus and Alertmanager have no login. All three are reachable only on `127.0.0.1` (see the exposure model in the README).

## Alerts

| Alert | Fires when | Severity | Meaning |
|---|---|---|---|
| `MailerSmtpFailures` | `sum(rate(mailer_smtp_errors_total[1m])) > 0` for 30s | critical | The app is receiving requests but cannot hand mail to the SMTP server. |
| `MailerUnavailable` | fewer than 1 available replica for 1m | critical | Nothing is serving requests. |

The thresholds are deliberately sensitive because this is a demo. See "Production improvements" for what a real rule set needs.

## Failure drill: `make drill`

The drill breaks the SMTP server on purpose and checks that the alert and logs let an operator find the cause. It aborts unless the system starts healthy, and an exit trap always restores Mailpit.

Real output from the final run:

```
0. baseline
   healthy: /send=202, alert inactive
1. BREAK: stop the SMTP sink (mailpit)
   confirmed: /send now fails
2. wait for the alert to fire (rate over 1m + 30s hold)
   t=0s   alert=inactive  /send=502
   t=15s  alert=pending   /send=502
   t=27s  alert=firing    /send=502
3. evidence in the logs (Loki)
   {"level": "ERROR", "msg": "smtp send failed", "request_id": "...", "error": "TimeoutError"}
4. RECOVER: bring the SMTP sink back
5. wait for the alert to clear
   t=0s   alert=firing    /send=202
   t=72s  alert=inactive  /send=202
DRILL PASS: broke, alerted, diagnosed from logs, recovered, alert cleared
```

Timeline: the alert was firing 27s after the failure started, and cleared 72s after recovery (the one-minute rate window must drain first).

What the evidence shows:

- The user-visible symptom is HTTP 502 `mail server unavailable` from `/send`.
- The cause is visible in the logs: `smtp send failed` with `TimeoutError`. A timeout, not "connection refused", means the SMTP Service has no endpoints (the pod is missing), not that the server rejected the connection.
- Recovery is automatic once the pod is back; no app restart is needed.

## Incident response runbook: "mail is not being delivered"

1. **Confirm and scope.** Alertmanager shows `MailerSmtpFailures`? `kubectl -n mailer get pods`: is `mailer-mailpit-0` running and ready?
2. **Read the logs** with the `smtp send failed` query. Each line has a `request_id` that matches the 502 the client received.
   - `TimeoutError`: the SMTP pod or its Service endpoints are missing. Check `kubectl -n mailer get endpoints mailer-mailpit` and `kubectl -n mailer describe statefulset mailer-mailpit`.
   - `ConnectionRefused`: the pod exists but nothing listens on 1025. Check its logs.
   - Authentication or recipient errors: check the app's `ALLOWED_RECIPIENT_DOMAINS` and SMTP settings in the ConfigMap.
3. **Check the network policy** if the pod is healthy but traffic fails: `kubectl -n mailer get networkpolicy`. Only pods labelled as the app may reach port 1025.
4. **Mitigate.** If the SMTP pod was scaled down or crashed, restore it: `kubectl -n mailer scale statefulset mailer-mailpit --replicas=1`. Stored mail survives because it lives on a persistent volume.
5. **Verify.** `make verify` must pass, and the alert must clear on its own (about 1 to 2 minutes).
6. **Afterwards.** Record cause, timeline and the missing signal, if any.

## Lessons from building this (kept because they changed the design)

- **Metrics with several gunicorn workers lie.** With two workers, each kept its own counters. Prometheus scraped a random worker each time, so counters appeared to go backwards and the rate stayed above zero forever (the alert never cleared). The app now runs one worker with several threads. A larger deployment would use Prometheus multiprocess mode instead.
- **A drill must prove its own start state.** An earlier version passed while the alert was already firing from a previous run, so nothing was actually tested. It now refuses to start unless the baseline is healthy and refuses to continue unless `/send` really fails.
- **Loki needs a writable volume.** With persistence off it crash-looped on `mkdir /var/loki: read-only file system`. It now has a 2 GiB volume.
- **Names that rely on public DNS can fail.** `localtest.me` is blocked by some routers' rebinding protection. The fallback is `/etc/hosts` entries (see the README).

## Production improvements (not done here)

- Alert on the **ratio** of failed to total sends over several minutes, plus a separate "no successful sends while traffic exists" rule, instead of "any failure".
- Add alert **routing and receivers** (on-call paging and chat). Alertmanager here has no receivers, so alerts only appear in its UI.
- Run Prometheus and Loki with **persistent, replicated storage** and real retention, or use managed services. Here Prometheus keeps 6 hours and Loki is a single replica.
- Add **SLOs** (for example, 99% of accepted sends delivered within 10s) with burn-rate alerts, and dashboards for them.
- Use **structured SMTP error classification** so timeouts, refusals and rejections are separate metrics.
- Put a **real SMTP provider** behind the app, with delivery receipts and a retry queue so a short outage does not lose mail. The current design returns 502 and drops the request.
- Protect Grafana, Prometheus and Alertmanager with SSO and TLS, and never expose them without it.
- Ship logs and metrics off the cluster so they survive the cluster being lost.
- Disable alerts that are noise on kind (for example `NodeClockNotSynchronising`, which fires because nodes share the Docker VM clock) and keep the alerts page limited to real problems.
