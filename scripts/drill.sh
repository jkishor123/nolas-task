#!/usr/bin/env bash
# Failure drill: break the SMTP sink, watch the alert fire and the logs show why, recover, watch it clear.
# Uses the Kubernetes API proxy, so nothing is port-forwarded and nothing is left running.
set -euo pipefail

NS=mailer; REL=mailer; PORT=${HTTPS_PORT:-443}; HOST=${HOST_NAME:-mailer.localtest.me}
PROM="/api/v1/namespaces/monitoring/services/kps-kube-prometheus-stack-prometheus:9090/proxy"
LOKI="/api/v1/namespaces/monitoring/services/loki:3100/proxy"
token=$(kubectl -n "$NS" get secret "$REL-api" -o jsonpath='{.data.API_TOKEN}' | base64 -d)

send() { curl -sk --resolve "$HOST:$PORT:127.0.0.1" -o /dev/null -w '%{http_code}' -X POST "https://$HOST:$PORT/send" \
  -H "Authorization: Bearer $token" -H 'Content-Type: application/json' \
  -d '{"to":"dev@example.test","subject":"drill","body":"drill"}'; }
alert_state() {  # prints firing / pending / inactive for MailerSmtpFailures
  kubectl get --raw "$PROM/api/v1/alerts" | python3 -I -c '
import json,sys
a=[x["state"] for x in json.load(sys.stdin)["data"]["alerts"] if x["labels"]["alertname"]=="MailerSmtpFailures"]
print(a[0] if a else "inactive")'; }
# Waits (up to $3 seconds) until alert_state == $1, sending one mail per loop so there is traffic to measure.
wait_alert() { for ((i=0; i<$2; i+=3)); do s=$(alert_state); code=$(send); echo "   t=${i}s  alert=$s  /send=$code"; [ "$s" = "$1" ] && return 0; sleep 3; done; return 1; }

# Whatever happens, never leave the SMTP sink stopped.
trap 'kubectl -n "$NS" scale statefulset "$REL-mailpit" --replicas=1 >/dev/null 2>&1 || true' EXIT

echo "0. baseline"
# Start only from a clean state: an alert left over from an earlier run would make this drill prove nothing.
for ((i=0; i<240; i+=5)); do [ "$(alert_state)" = inactive ] && break; echo "   waiting for a previous alert to clear (${i}s)"; sleep 5; done
[ "$(alert_state)" = inactive ] && [ "$(send)" = 202 ] || { echo "FAIL: baseline not healthy"; exit 1; }
echo "   healthy: /send=202, alert inactive"

echo "1. BREAK: stop the SMTP sink (mailpit)"
kubectl -n "$NS" scale statefulset "$REL-mailpit" --replicas=0 >/dev/null
kubectl -n "$NS" wait --for=delete pod "$REL-mailpit-0" --timeout=60s >/dev/null
[ "$(send)" != 202 ] || { echo "FAIL: /send still succeeds with the SMTP sink down"; exit 1; }
echo "   confirmed: /send now fails"
echo "2. wait for the alert to fire (rate over 1m + 30s hold)"
wait_alert firing 240 || { echo "FAIL: alert did not fire"; exit 1; }

echo "3. evidence in the logs (Loki)"
LOKI_QUERY="$(python3 -I -c '
import urllib.parse,time
print(urllib.parse.urlencode({"query":"{namespace=\"mailer\",app=\"mailer\"} |= \"smtp send failed\"","limit":3,"start":int((time.time()-600)*1e9),"end":int(time.time()*1e9)}))')"
kubectl get --raw "$LOKI/loki/api/v1/query_range?${LOKI_QUERY}" \
  | python3 -I -c '
import json,sys
r=json.load(sys.stdin)["data"]["result"]
lines=[v[1] for s in r for v in s["values"]][:3]
print("   " + "\n   ".join(lines) if lines else "NOLOGS")' | tee /dev/stderr | grep -qv NOLOGS || { echo "FAIL: no log lines in Loki"; exit 1; }

echo "4. RECOVER: bring the SMTP sink back"
kubectl -n "$NS" scale statefulset "$REL-mailpit" --replicas=1 >/dev/null
kubectl -n "$NS" rollout status statefulset "$REL-mailpit" --timeout=120s >/dev/null
echo "5. wait for the alert to clear"
wait_alert inactive 300 || { echo "FAIL: alert did not clear"; exit 1; }
[ "$(send)" = 202 ] && echo "DRILL PASS: broke, alerted, diagnosed from logs, recovered, alert cleared"
