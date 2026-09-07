# agw-budget-guard

> 📖 **Read the write-up:** [agentgateway v1.5.0: Per-Key LLM Budgets That Return 429](https://webofmike.com/agentgateway-per-key-llm-budgets/)

A runnable demo of the two API-key controls that landed in [agentgateway](https://agentgateway.dev) v1.5.0: **per-key spend budgets** that return a hard 429, and **per-key model allowlists** that refuse models a key was never approved for.

Everything runs locally against a mock LLM that reports exactly 1000 tokens per call, so the budget arithmetic is provable instead of approximate. No provider API key, no cluster, no network egress.

## The problem this maps to

An LLM gateway that only counts tokens tells you what happened after it happened. The two questions a platform team actually gets asked are:

1. What stops one key from burning the quarter's budget in an afternoon?
2. What stops a key issued for a cheap model from calling the expensive one?

agentgateway v1.5.0 answers both at the key, in config, enforced in the data plane. This repo is the smallest complete example.

## What is in here

| Path | What it is |
|---|---|
| `config/agentgateway.yaml` | Four API keys with different budget and allowlist shapes |
| `mock-llm/server.py` | Deterministic OpenAI-compatible completions endpoint (800 prompt + 200 completion tokens, always) |
| `docker-compose.yaml` | agentgateway v1.5.0 + the mock LLM |
| `scripts/demo.sh` | Narrated walkthrough of every behavior |
| `scripts/verify.sh` | Asserts every claim in this README, exits non-zero on drift |

The four keys:

| Key | Allowlist | Budget | On exceed |
|---|---|---|---|
| `sk-demo-research` | `gpt-4o-mini` | 5000 tokens / 1h | Block |
| `sk-demo-platform` | none (all models) | $0.01 / 24h | Block |
| `sk-demo-observer` | `gpt-4o*` | 3000 tokens / 1h | Audit |
| `sk-demo-locked` | `[]` (nothing) | none | n/a |

## Quickstart

Requires Docker and `python3` (for pretty-printing JSON).

```bash
git clone https://github.com/themsquared/agw-budget-guard.git
cd agw-budget-guard
mkdir -p data
docker compose up -d --build
```

Wait a few seconds, then run the walkthrough:

```bash
bash scripts/demo.sh
```

Or assert every claim:

```bash
bash scripts/verify.sh
```

Reset between runs (budgets are persisted, so a stale `data/` will make the first call fail):

```bash
docker compose down && rm -rf data && mkdir -p data && docker compose up -d
```

## What you should see

A token budget of 5000 with 1000 tokens burned per call gives five successful calls and then a hard stop:

```
1. Token budget: research is capped at 5000 tokens/hour, 1000 tokens per call
   call 1 -> HTTP 200
   call 2 -> HTTP 200
   call 3 -> HTTP 200
   call 4 -> HTTP 200
   call 5 -> HTTP 200
   call 6 -> HTTP 429
   last response body: {"error":{"message":"Budget exceeded","type":"rate_limit_error","code":"budget_exceeded"}}
```

The allowlist is a separate check with its own status code and error code:

```
   sk-demo-observer -> o4-mini  HTTP 403  {"error":{"message":"Model is not allowed for this API key","type":"invalid_request_error","code":"model_not_allowed"}}
   sk-demo-observer -> gpt-4o   HTTP 200
```

`onBudgetExceeded: Audit` records the overage and keeps serving. Five calls against a 3000-token budget all return 200, and the status API reports `used: 5000, remaining: 0, exceeded: true`.

Dollar budgets charge against the price catalog. At `$2.50` in / `$10.00` out per million tokens, each `gpt-4o` call costs `$0.004`, so a `$0.01` budget survives three calls:

```
5. Dollar budget: platform is capped at $0.01/day, $0.004 per gpt-4o call
   call 1 -> HTTP 200
   call 2 -> HTTP 200
   call 3 -> HTTP 200
   call 4 -> HTTP 429
```

## Reading the counters

The budget status API is served on the admin interface:

```bash
curl -s localhost:15000/api/budgets/status | python3 -m json.tool
curl -s 'localhost:15000/api/budgets/status?apiKeyName=research' | python3 -m json.tool
```

```json
{
    "apiKeyName": "research",
    "name": "hourly-tokens",
    "limit": { "unit": "Tokens", "amount": "5000" },
    "usage": { "used": "5000", "remaining": "0", "exceeded": true },
    "window": {
        "start": 1787932800000,
        "end": 1787936400000,
        "durationMs": 3600000,
        "expired": false
    },
    "onBudgetExceeded": "Block",
    "updatedAt": 1787933179803
}
```

## Gotchas worth knowing before you configure this

**Budgets need a database, not hybrid storage.** The v1.5.0 release notes say budgets require hybrid storage mode. The requirement the binary actually enforces is `config.database`. Budgets block and persist correctly under the default file storage mode as long as a database URL is set. Hybrid mode is what lets the UI and admin API write configuration, which is a separate concern.

```
Error: API key budgets require config.database to be configured
```

**A budget needs `metadata.name` on its key.** Budget counters are keyed by the key's name, so a key with a budget and no name is rejected at startup:

```
Error: API keys with budgets must have a metadata.name
```

**Windows are aligned to the Unix epoch, not to your first request.** A `1h` window follows UTC clock hours and `24h` starts at midnight UTC. The `retry-after` header on a 429 is the seconds remaining in the current window, which is why it comes back as an odd number like `3209` rather than a round hour.

**`/v1/models` is gated by the budget too.** Once a blocking budget is exhausted, model discovery returns 429 along with everything else. A client that lists models before calling one sees the failure at discovery time:

```
sk-demo-research   {'error': {'message': 'Budget exceeded', 'type': 'rate_limit_error', 'code': 'budget_exceeded'}}
sk-demo-observer   ['gpt-4o-mini', 'gpt-4o']
sk-demo-platform   {'error': {'message': 'Budget exceeded', 'type': 'rate_limit_error', 'code': 'budget_exceeded'}}
sk-demo-locked     []
```

With budget headroom, `/v1/models` returns only what the key's allowlist permits, so allowlists shape discovery as well as enforcement.

**The budget check runs before the allowlist check.** A key that is both over budget and asking for a disallowed model gets 429, not 403. Worth remembering when you are debugging why a 403 you expected did not appear.

**Allowlist patterns take at most one wildcard, at the start or the end.** These are rejected at startup:

```
Error: allowedModels cannot combine '*' with other values
Error: allowedModels pattern "*gpt*" must contain at most one wildcard, at the beginning or end
```

**USD budgets are silent without prices.** A model with no catalog entry still serves traffic, it just never charges the budget. That failure is invisible unless you check `/api/budgets/status` and notice the counter is not moving. This demo ships an inline `config.modelCatalog` so every model has a price.

## Architecture

```
client --Bearer sk-demo-*--> agentgateway :3300
                               |
                               |  1. API key authentication (401 if absent)
                               |  2. budget check          (429 if exhausted, Block only)
                               |  3. model allowlist       (403 if not permitted)
                               |
                               +--> mock-llm :8088  (OpenAI /v1/chat/completions)
                               |
                               +--> sqlite  data/agentgateway.db
                                      persisted budget counters,
                                      survive a gateway restart
```

Budget usage is charged after the response, once the provider reports token counts. Two consequences follow. A request whose provider does not report usage cannot be charged retroactively. And a request that starts under the limit is always served, so the counter finishes over the limit rather than exactly on it: the `$0.01` platform budget ends the run at `$0.012` used, because the third call was admitted at `$0.008` and then charged `$0.004`.

## Running without Docker

Download the v1.5.0 binary from the [release page](https://github.com/agentgateway/agentgateway/releases/tag/v1.5.0), then:

```bash
MOCK_PORT=8088 python3 mock-llm/server.py &
mkdir -p data
MOCK_LLM_URL=http://127.0.0.1:8088 ./agentgateway -f config/agentgateway.yaml
```

Validate a config change without starting anything:

```bash
MOCK_LLM_URL=http://127.0.0.1:8088 ./agentgateway -f config/agentgateway.yaml --validate-only
```

## Docs

- [agentgateway v1.5.0 release notes](https://github.com/agentgateway/agentgateway/releases/tag/v1.5.0)
- [agentgateway standalone quickstart](https://agentgateway.dev/docs/standalone/latest/quickstart/)
- [agentgateway LLM providers](https://agentgateway.dev/docs/standalone/main/llm/providers/)
- [Full config schema](https://github.com/agentgateway/agentgateway/blob/v1.5.0/schema/config.md)

## Topics

`agentgateway` `ai-gateway` `llm` `finops` `mcp` `ai-agents` `rate-limiting` `platform-engineering`

## License

Apache-2.0. See [LICENSE](LICENSE).
