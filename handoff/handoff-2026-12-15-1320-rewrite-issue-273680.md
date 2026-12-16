# Handoff: help Steven rewrite issue #273680 (conversation, not a spec)

## Context

Steven (Kibana Security Solution / detection rules) shipped [PR #311244](https://github.com/elastic/kibana/pull/311244) for [issue #273680](https://github.com/elastic/kibana/issues/273680) ("[Alerting] Add `bulkValidateActions` to reduce connector lookups during bulk rule operations", open). The PR achieves the goal of the issue (stop repeating `actionsClient.getBulk` / ES `_mget` per rule in bulk ops) but **not with the approach the issue describes**. He wants to rewrite the issue so it matches reality. He wants to talk it through with you first; do not draft a full rewrite unprompted and do not edit the issue without being asked. Ask before any `gh issue edit` / comment.

"Parent issue" most likely means #273680 (the issue the PR says `Fixes`). Its own parent is the epic [#264906](https://github.com/elastic/kibana/issues/264906) "[Security Solution] Optimize performance of bulk operations in Detections API" (there is an earlier comment from Steven on that epic: https://github.com/elastic/kibana/issues/264906#issuecomment-6688284635). Confirm with Steven which one(s) he means.

## What the issue currently says (summary)

- Title and framing: add a purpose-built `bulkValidateActions` function (Option A in the tradeoff doc).
- "Prior art" section: an earlier attempt (commit `d0483a2` in #268133) added an optional `preFetchedActions` parameter to `validateActions`; it was "dropped because overriding existing calls with pass-through params produces a messier architecture. The proper solution is a purpose-built bulk function."
- Problem: 1,000 rules sharing a connector cause up to ~3,000 `_mget` per bulk create/update, from three per-rule call sites: `validateActions`, `validateAndAuthorizeSystemActions`, `denormalizeActions` (via `extractReferences`).
- Scope: `bulkCreateRules`, `bulkUpdateRules`; `bulkEditRules` only "when an operation has `field: 'actions'`"; it explicitly says `bulkEditParams`, `bulkEnable`, `bulkDisable`, `bulkDelete`, etc. are **not affected**.
- Acceptance criteria: no per-rule repeats of connector loads (ideally one union fetch per batch shared by validate, system-action authorize, denormalize); single-rule paths unchanged; per-rule outcomes unchanged; **wall-clock** improvement verified on #9 (create) and #12 (update), "not span counts alone"; `bulkEditRules` (actions) included if low-cost.
- Links the tradeoff doc: `kibana-knowledge/reports/bulk-create-rules/2026-06-17.bulk-validate-actions-tradeoffs.md` (Options A–E).

## What was actually built (key divergences)

- **Approach:** not a `bulkValidateActions` function. It is a small helper, `prefetchConnectors(actionsClient, rules, logger)` in `rules_client/lib/prefetch_connectors.ts`, that unions all action + system-action IDs, does one `getBulk`, and returns a `ConnectorsById` map. That map is passed through the **existing** helpers as an **optional** parameter (`validateActions`, `validateAndAuthorizeSystemActions`, `extractReferences` → `denormalizeActions`). If the prefetch fails or an ID is missing from the map, the helpers fall back to their normal per-call `getBulk`. This is essentially Option D from the tradeoff doc, i.e. the pattern the issue says was dropped as "messier". The reasons for choosing it over a purpose-built function aren't recorded in this session; ask Steven how he wants to frame that rather than assuming.
- **Granularity:** bulkCreate/bulkUpdate prefetch once per batch; bulkEdit/bulkEditRuleParams prefetch once per 100-rule page inside the OCC loop (`rules_client/common/bulk_edit/bulk_edit_rules_occ.ts`), using IDs from the stored rules (`getActionIds` resolves each rule's `actionRef`s via its `references`, skipping rules with dangling refs) plus IDs in any `actions` edit operation.
- **Scope is wider than the issue says:** measurements show bulkEdit benefits for **any** operation (e.g. `add_tags`), not just `field: 'actions'`, because the in-memory update path calls `extractReferences` → denormalize for every rule. `bulkEditRuleParams` (the "bulkEditParams" the issue calls unaffected) benefits too for the same reason (`set_investigation_fields` was measured). `bulkEnable` was checked and excluded (no connector lookups there); `bulkDisable`/`bulkDelete` not touched. Worth correcting the "Where else this shows up" / "not affected" lists.
- **`listTypes`:** the tradeoff doc also covered `actionsClient.listTypes` N-calls. Steven explicitly does **not** care about `listTypes` for this work; only the connector fetch (`getBulk`/`_mget`) count. Don't introduce it.

## Evidence (all local, PR on `localhost:5605` vs main on `localhost:5607`, single run each, APM `Elasticsearch: POST /_mget` per request)

Import (create/update, 1,000 rules, one shared connector; earlier bench):

| Scenario | PR | main |
|---|---:|---:|
| #9 import create | 17 | 1,358 (lower bound, span cap) |
| #12 import overwrite | 18 | 1,717 (lower bound) |

Bulk edit (1,000 enabled rules via `_bulk_action`):

| Scenario | PR | main |
|---|---:|---:|
| `add_tags` | 13 | 1,089 |
| `set_rule_actions` (1 connector) | 13 | 3,077 |
| `set_investigation_fields` (bulkEditRuleParams) | 13 | 1,035 |
| `set_rule_actions` + cases system action | 13 | 2,991 (lower bound) |

- The call-count goal (3N → ~1 per batch/page) is clearly met everywhere.
- **Wall-clock is NOT yet demonstrated.** Local import runs: first run showed no meaningful difference (19.2s vs 20.2s, 19.9s vs 20.1s); a second run showed 15.2s vs 39.7s and 29.1s vs 37.8s but was confounded (cold restart, both stacks on one laptop, main's trace capped). Bulk edit local gap was 1–2.5s (not conclusive; API-key generation dominates). The issue's acceptance criterion says wall-clock must be verified, so be honest about this. Another agent is about to run 3x benches on ECH (PR image vs main); see handoff `kibana-knowledge/handoff/handoff-2026-12-15-1314-ech-bulk-edit-bench.md`. Results may change what the issue can claim.
- Side effect observed: `_has_privileges` calls also drop (inferred from the saved-objects security check per `getBulk`).
- Separate per-rule connector lookup found in the import route, **outside this PR**: `migrateLegacyActionsIds` → `swapActionIds` does one saved-objects `find` per action per rule (~1,000 `_search` + ~1,000 `_has_privileges` for 1,000 rules with a shared connector). Not covered by #273680 as written; might deserve a follow-up issue (Steven's call).
- Unexplained: PR shows 11 `getBulk` for 1,000 rules at 100/page (expected 10), and 13 `_mget` total. Possibly an OCC conflict retry; unverified.

## Current state

- PR #311244 is a draft on `sdesalas/kibana` branch `rule-bulk-actions`, HEAD `436a9f01288b35c5d298bf8d445f7fac13ea47f8`; description updated to cover create/update/edit and the local bench; labels added (`ci:build-cloud-image`, `performance`, `technical debt`, `release_note:skip`, `Team: SecuritySolution`, `Team:Detection Engineering`, `Feature:Rule Management`, `Feature:Alerting`). Title still says "bulk rule create/update" (too narrow).
- Issue #273680 is untouched. Its labels: `performance`, `technical debt`, `Team:ResponseOps`, `Team: SecuritySolution`, `Feature:Rule Management`, `Feature:Alerting/RulesManagement`, `Team:Detection Engineering`. The issue comments are only team-ping bots.
- The tradeoff doc in `kibana-knowledge` is a historical analysis (Options A–E); the PR is Option D-like. Whether to update the doc, link it, or leave it as history is an open question.

## Next session focus

Have a conversation with Steven on how to rewrite #273680. Things worth raising (as questions, not decisions):

- Retitle and reframe: from "Add `bulkValidateActions`" to the problem ("reduce connector lookups in bulk rule operations") with the implemented approach as the chosen solution, vs keeping the issue as the original proposal and documenting the divergence in a comment.
- How candidly to treat the "Prior art ... messier architecture" paragraph, given the shipped design is that pattern (plus fallback semantics and a per-page prefetch in the OCC loop).
- Correcting scope (bulkEdit any op, bulkEditRuleParams benefit, bulkEnable excluded, `listTypes` not in scope).
- Rewriting acceptance criteria to be measurable: `_mget` count per request (what the evidence actually proves) vs wall-clock (pending ECH runs).
- Whether to split out follow-ups (import's `migrateLegacyActionsIds` per-rule lookup, API-key churn on bulk edit/enable #273675, `untrackRuleAlerts` per rule #264895).
- Whether the epic #264906 also needs an update.

Keep it conversational: short options, Steven decides. Use `gh issue view` (not `gh api`) for reads; ask before any mutation.

## Suggested skills

- `/kbn-github` — `gh` conventions for issues/PRs in the Kibana repo.
- `/pr-review` — only if Steven wants to re-read what the PR does before wording the issue.
- `/roast` — optional: sanity-check the rewritten issue's claims against the code.

## Artifacts

- Issue: https://github.com/elastic/kibana/issues/273680 · epic https://github.com/elastic/kibana/issues/264906 · epic comment https://github.com/elastic/kibana/issues/264906#issuecomment-6688284635
- PR: https://github.com/elastic/kibana/pull/311244 (commit `436a9f01288b35c5d298bf8d445f7fac13ea47f8`)
- Tradeoff doc: `/Users/sdesalas/Code/sdesalas/kibana-knowledge/reports/bulk-create-rules/2026-06-17.bulk-validate-actions-tradeoffs.md`
- Plans: `/Users/sdesalas/Code/sdesalas/kibana-5th/.knowledge/plans/2026-11-13.273680-bulk-validate-actions.md`, `/Users/sdesalas/Code/sdesalas/kibana-knowledge/plans/2026-11-13.273680-bulk-edit-page-prefetch.md`
- Import bench: `/Users/sdesalas/Code/sdesalas/kibana-5th/.knowledge/benchmarks/2026-12-15T0944.local-bench-main-vs-pr311244-forced-txn/SUMMARY.md`
- Bulk edit bench: `/Users/sdesalas/Code/sdesalas/kibana-5th/.knowledge/benchmarks/2026-12-15T1145.local-bench-bulk-edit-main-vs-pr311244/SUMMARY.md`
- ECH bench handoff: `/Users/sdesalas/Code/sdesalas/kibana-knowledge/handoff/handoff-2026-12-15-1314-ech-bulk-edit-bench.md`
- Implementation (in `kibana-5th`, `x-pack/platform/plugins/shared/alerting/server/`): `rules_client/lib/prefetch_connectors.ts`, `rules_client/common/bulk_edit/bulk_edit_rules_occ.ts`, `application/rule/methods/bulk_edit/bulk_edit_rules.ts`
