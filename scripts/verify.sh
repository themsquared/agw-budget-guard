#!/usr/bin/env bash
# Assert the demo behaves exactly as the README claims. Exits non-zero on drift.
# Run against a freshly started stack (rm -rf data first).
set -uo pipefail

GW="${GW:-http://localhost:3300}"
ADMIN="${ADMIN:-http://localhost:15000}"
fails=0

call() {
  curl -s -o /tmp/agw-verify-body.json -w '%{http_code}' \
    "$GW/v1/chat/completions" \
    -H "Authorization: Bearer $1" \
    -H 'Content-Type: application/json' \
    -d "{\"model\":\"$2\",\"messages\":[{\"role\":\"user\",\"content\":\"hi\"}]}"
}

expect() { # expect <label> <want> <got>
  if [ "$2" = "$3" ]; then
    printf 'ok    %s (%s)\n' "$1" "$3"
  else
    printf 'FAIL  %s: want %s, got %s\n' "$1" "$2" "$3"
    fails=$((fails + 1))
  fi
}

expect "no api key is rejected" 401 "$(curl -s -o /dev/null -w '%{http_code}' \
  "$GW/v1/chat/completions" -H 'Content-Type: application/json' \
  -d '{"model":"gpt-4o-mini","messages":[]}')"

for i in 1 2 3 4 5; do
  expect "research call $i under budget" 200 "$(call sk-demo-research gpt-4o-mini)"
done
expect "research call 6 blocked" 429 "$(call sk-demo-research gpt-4o-mini)"
grep -q budget_exceeded /tmp/agw-verify-body.json \
  && echo "ok    429 body carries code=budget_exceeded" \
  || { echo "FAIL  429 body missing budget_exceeded"; fails=$((fails + 1)); }

expect "observer o4-mini off allowlist" 403 "$(call sk-demo-observer o4-mini)"
expect "observer gpt-4o-mini prefix match" 200 "$(call sk-demo-observer gpt-4o-mini)"
expect "locked key empty allowlist" 403 "$(call sk-demo-locked gpt-4o-mini)"

for i in 2 3 4 5 6; do
  expect "observer audit call $i still served" 200 "$(call sk-demo-observer gpt-4o-mini)"
done

for i in 1 2 3; do
  expect "platform usd call $i under budget" 200 "$(call sk-demo-platform gpt-4o)"
done
expect "platform usd call 4 blocked" 429 "$(call sk-demo-platform gpt-4o)"

status=$(curl -s "$ADMIN/api/budgets/status")
echo "$status" | grep -q '"used": *"6000"' \
  && echo "ok    audit budget recorded 6000 of 3000 tokens used" \
  || { echo "FAIL  audit budget usage not recorded"; fails=$((fails + 1)); }

echo
if [ "$fails" -eq 0 ]; then echo "all checks passed"; else echo "$fails check(s) failed"; fi
exit "$fails"
