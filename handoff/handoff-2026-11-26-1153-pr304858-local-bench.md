# Quick handoff: PR #304858 local bench (opt-in authz cache)

## Context
Steven (`kibana-6th`, branch `skip-endpoint-authz-empty-response-actions`) is on [PR #304858](https://github.com/elastic/kibana/pull/304858). The PR skips the Endpoint authz lookup when a rule has no response actions, and caches the lookup per request when it is needed. Maxim approved but [flagged](https://github.com/elastic/kibana/pull/304858#discussion_r4692610128) that the always-on cache would also apply to Agent Builder tools: one request per converse round means a role revoked mid-round wouldn't be seen. So in commit `8781304` (pushed) caching became **opt-in**. Goal now: validate locally that the PR still works, including how many authz calls we expect.

## Decision / Current state
- **`getEndpointAuthz(request, { cache?: boolean })`** is uncached by default (`endpoint_app_context_services.ts`). With `{ cache: true }`: a per-request `WeakMap<KibanaRequest, Promise>`, the result frozen, and overloads that type it `Readonly<EndpointAuthz>`. Only `authorize_rule_response_actions.ts` opts in. All other callers (Agent Builder, lists, routes) are uncached, same as `main`.
- **Replies to Maxim:** the Agent Builder thread and the Immutable thread are answered. The Immutable reply is now stale (it says no, but freeze plus `Readonly` was done). The authzCache comment and concurrent-test threads are unanswered. Defend Workflows review and CI on `8781304` are still pending.
- **Bench prepped, not launched.** The user must confirm it's OK to wipe local rules and lists first.
  - Stamp: `.knowledge/benchmarks/2026-11-26T1048.local-bench-pr304858-8781304/` (`run_bench.sh`, `env.local.sh`)
  - Target: local Kibana `localhost:5606/kbn`, ES `9205`, trial license
  - Scenarios: #1–5 as in r3, plus #15 (import 1,000 disabled rules with an isolate response action) and #16 (bulk-enable them)
- **Local-only patch** `2026-10-28.force-import-apm-txn.http_server.patch` is applied (`http_server.ts` modified). **Do not commit. Revert after the run.**

## Expected `_has_privileges` from Endpoint authz
These are counts of Endpoint authz lookups. Other `_has_privileges` spans (saved-objects checks, capabilities) are unchanged.
- **#1–#5 (no response actions):** 0 per rule. Should match the r3 PR shape: ~73 / 73 / 22 / 25 / 206 `_has_privileges` in total, vs ~1,000+ on main.
- **#15 / #16 (response actions):** 2 per request: the route-level context call (uncached at service level) plus the first authorizer call, which the rest of the batch reuses. That's about +1 vs #1 / #3, not +1,000.

## Next session focus
1. Confirm the wipe with the user, then launch `cd <stamp> && ./run_bench.sh 2>&1 | tee nohup.out` (`block_until_ms: 0`, needs `all` permissions because `.knowledge` is outside the workspace).
2. Find the transactions by `service.environment=localhost-kibana-6th` and the windows in `windows.tsv`. Export with `.knowledge/skills/apm-waterfall/scripts/export_waterfall.py` (slug `NN-…local`).
3. Group `_has_privileges` spans by parent chain and compare against r3 `*.pr.spans.json` / `*.main.spans.json`. Compare parent by parent, not total counts, because of ~350 commits of drift.
4. Revert the patch: `git checkout src/core/packages/http/server-internal/src/http_server.ts`.

## Artifacts
- r3 spans: `.knowledge/docs/benchmarks/published/2026-11-12T0852.full-bench-main5452-vs-pr304858-r3/apm/*.spans.json`
- r3 SUMMARY: `.knowledge/benchmarks/2026-11-12T0852.full-bench-main5452-vs-pr304858-r3/SUMMARY.md`
- Bench guide: `.knowledge/guides/detection_rule_wall_bench.md`
- Reply drafts: `.knowledge/drafts/prs/304858/`
- Fixture: `.knowledge/data/rules-import/1000disabled-rules.with.response_actions.ndjson`
