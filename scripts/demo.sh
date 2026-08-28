#!/usr/bin/env bash
# Walk through every budget and allowlist behavior, printing what happened.
set -euo pipefail

GW="${GW:-http://localhost:3300}"
ADMIN="${ADMIN:-http://localhost:15000}"

call() { # call <key> <model>
  curl -s -o /tmp/agw-budget-guard-body.json -w '%{http_code}' \
    "$GW/v1/chat/completions" \
    -H "Authorization: Bearer $1" \
    -H 'Content-Type: application/json' \
    -d "{\"model\":\"$2\",\"messages\":[{\"role\":\"user\",\"content\":\"hi\"}]}"
}

body() { head -c 200 /tmp/agw-budget-guard-body.json; echo; }

say() { printf '\n\033[1m%s\033[0m\n' "$*"; }

say "1. Token budget: research is capped at 5000 tokens/hour, 1000 tokens per call"
for i in $(seq 1 6); do
  printf '   call %d -> HTTP %s\n' "$i" "$(call sk-demo-research gpt-4o-mini)"
done
printf '   last response body: '; body

say "2. Model allowlist: observer is scoped to gpt-4o*, so o4-mini is refused"
printf '   sk-demo-observer -> o4-mini  HTTP %s  ' "$(call sk-demo-observer o4-mini)"; body
printf '   sk-demo-observer -> gpt-4o   HTTP %s\n' "$(call sk-demo-observer gpt-4o)"

say "3. Empty allowlist denies everything"
printf '   sk-demo-locked -> gpt-4o-mini  HTTP %s  ' "$(call sk-demo-locked gpt-4o-mini)"; body

say "4. Audit budgets record the overage and still serve the request"
for i in $(seq 1 5); do
  printf '   call %d -> HTTP %s\n' "$i" "$(call sk-demo-observer gpt-4o-mini)"
done

say "5. Dollar budget: platform is capped at \$0.01/day, \$0.004 per gpt-4o call"
for i in $(seq 1 4); do
  printf '   call %d -> HTTP %s\n' "$i" "$(call sk-demo-platform gpt-4o)"
done

say "6. /v1/models shows each key only the models it is allowed to call"
for k in sk-demo-research sk-demo-observer sk-demo-platform sk-demo-locked; do
  printf '   %-18s %s\n' "$k" \
    "$(curl -s "$GW/v1/models" -H "Authorization: Bearer $k" \
       | python3 -c 'import json,sys; d=json.load(sys.stdin); print([m["id"] for m in d["data"]] if "data" in d else d)')"
done

say "7. Where the counters live"
curl -s "$ADMIN/api/budgets/status" | python3 -m json.tool
