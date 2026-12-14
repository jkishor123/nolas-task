#!/usr/bin/env bash
# End-to-end check: outside the cluster -> ingress -> app -> SMTP (Mailpit) -> message received.
set -euo pipefail

NS=${NS:-mailer}; REL=${REL:-mailer}; PORT=${HTTPS_PORT:-443}; HOST=${HOST_NAME:-mailer.localtest.me}
resolve=(--resolve "$HOST:$PORT:127.0.0.1" --resolve "mail.$HOST:$PORT:127.0.0.1")
token=$(kubectl -n "$NS" get secret "$REL-api" -o jsonpath='{.data.API_TOKEN}' | base64 -d)
nonce="verify-$(date +%s)-$RANDOM"

echo "1. send through the ingress"
code=$(curl -sk "${resolve[@]}" -o /tmp/verify.out -w '%{http_code}' -X POST "https://$HOST:$PORT/send" \
  -H "Authorization: Bearer $token" -H 'Content-Type: application/json' \
  -d "{\"to\":\"dev@example.test\",\"subject\":\"$nonce\",\"body\":\"hello from verify.sh\"}")
[ "$code" = 202 ] || { echo "FAIL: expected 202, got $code: $(cat /tmp/verify.out)"; exit 1; }

echo "2. unauthenticated request is refused"
code=$(curl -sk "${resolve[@]}" -o /dev/null -w '%{http_code}' -X POST "https://$HOST:$PORT/send" -d '{}')
[ "$code" = 401 ] || { echo "FAIL: expected 401, got $code"; exit 1; }

echo "2b. metrics are not reachable through the ingress"
code=$(curl -sk "${resolve[@]}" -o /dev/null -w '%{http_code}' "https://$HOST:$PORT/metrics")
[ "$code" = 404 ] || { echo "FAIL: /metrics through the ingress returned $code, expected 404"; exit 1; }

echo "3. message arrived in Mailpit"
for _ in 1 2 3 4 5 6 7 8 9 10; do
  found=$(curl -sk "${resolve[@]}" "https://mail.$HOST:$PORT/api/v1/search?query=subject:$nonce" | grep -c "\"Subject\":\"$nonce\"" || true)
  [ "$found" -ge 1 ] && break
  sleep 1
done
[ "${found:-0}" -ge 1 ] || { echo "FAIL: message not found in Mailpit"; exit 1; }

echo "4. Prometheus still scrapes the app on its own metrics port"
PROM="/api/v1/namespaces/monitoring/services/kps-kube-prometheus-stack-prometheus:9090/proxy"
for _ in $(seq 1 20); do
  up=$(kubectl get --raw "$PROM/api/v1/query?query=up%7Bnamespace%3D%22$NS%22%2Cservice%3D%22$REL%22%7D" 2>/dev/null \
    | python3 -I -c 'import json,sys; r=json.load(sys.stdin)["data"]["result"]; print(sum(1 for x in r if x["value"][1]=="1"))' 2>/dev/null || echo 0)
  [ "$up" -ge 1 ] && { echo "PASS: '$nonce' delivered, /metrics not public, $up target(s) up"; exit 0; }
  sleep 3
done
echo "FAIL: Prometheus has no healthy target for $REL in $NS"; exit 1
