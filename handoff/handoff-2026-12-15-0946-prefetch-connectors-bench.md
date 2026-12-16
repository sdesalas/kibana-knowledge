# Handoff: prefetch connectors local bench (#9 / #12)

## Context

Steven wants a localhost wall-clock bench of [PR #311244](https://github.com/elastic/kibana/pull/311244) (`prefetchConnectors` for bulk create/update, #273680) vs main — Branch **B** only (scenarios **#9** create+1 connector, **#12** overwrite +2nd connector). Epic note: expect connector `_mget` dedupe wins on #9/#12 (~7–13s / ~19–40%).

## Decision / Current state

- PR committed+pushed on `rule-bulk-actions` → draft https://github.com/elastic/kibana/pull/311244
- Change: one `getBulk` → shared `ConnectorsById`; soft-fail → per-rule fallback
- **Scope:** Branch B only (not full 14)
- **Wall clock:** single run, both stacks in parallel if possible
- **APM / `_mget` counts:** do **not** start until Steven signals; then use `/apm-investigation` compare
- Local stacks:
  - **PR:** `http://localhost:5605/kbn` (`../kibana-5th`), ES `:9204`
  - **main:** `http://localhost:5607/kbn` (`../kibana-7th`), ES `:9206`
- Local `_import` APM often unclean without `.knowledge/patches/2026-10-28.force-import-apm-txn.http_server.patch` (TEMP, don’t commit)

## Next session focus

1. Confirm both Kibanas UP; point `kibana-knowledge/scripts/bulk-primitives/.env.sh` at 5605/5607 (auth as already configured — don’t invent secrets).
2. Clean space on both → run Branch B once:
   - **#9** seed: import `1000enabled.rules+connector-email-smtp.ndjson`
   - **#12** timed overwrite: `1000enabled.rules+2connectors-email-smtp-cases.ndjson`
   - Flags: `overwrite=true&overwrite_exceptions=true&overwrite_action_connectors=true`
3. Record curl `time_total` → stamp dir under `kibana-5th/.knowledge/benchmarks/<UTC>.local-bench-main-vs-pr311244/` + `SUMMARY.md` modeled on the Nov dual-stack template (wall table first).
4. **Stop** and wait for Steven before APM/`_mget` dig (`/apm-investigation` compare on the two import txns).

## Artifacts

- PR: https://github.com/elastic/kibana/pull/311244
- Issue: https://github.com/elastic/kibana/issues/273680 · epic signal: https://github.com/elastic/kibana/issues/264906#issuecomment-6688284635
- Templates: `kibana-5th/.knowledge/benchmarks/published/2026-10-21T0833.full-bench-954-vs-main/SUMMARY.md`, `…/2026-11-11T1706.full-bench-main5452-vs-pr304858/SUMMARY.md`
- Runbook: `kibana-knowledge/guides/detection_rule_wall_bench.md` (Branch B)
- Scripts/fixtures: `kibana-knowledge/scripts/bulk-primitives/`, `kibana-knowledge/data/rules-import/`
- Impl: `kibana-5th/.../rules_client/lib/prefetch_connectors.ts`
- Tradeoffs: `kibana-knowledge/reports/bulk-create-rules/2026-06-17.bulk-validate-actions-tradeoffs.md`
