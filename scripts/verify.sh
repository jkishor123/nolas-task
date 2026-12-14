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

echo "3. message arrived in Mailpit"
for _ in 1 2 3 4 5 6 7 8 9 10; do
  found=$(curl -sk "${resolve[@]}" "https://mail.$HOST:$PORT/api/v1/search?query=subject:$nonce" | grep -c "\"Subject\":\"$nonce\"" || true)
  [ "$found" -ge 1 ] && { echo "PASS: '$nonce' delivered"; exit 0; }
  sleep 1
done
echo "FAIL: message not found in Mailpit"; exit 1
