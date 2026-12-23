# PR Review: #311244 — [Alerting] Prefetch connectors during rule bulk operations

**PR:** [elastic/kibana#311244](https://github.com/elastic/kibana/pull/311244) by @sdesalas
**Created Date: 2026-12-16**

**Scale:** Substantive (21 files, +630/−37, shared alerting helpers used by every rule write path). Reviewed at commit `feac53982db1`.

**Ownership (team: `@elastic/security-detection-engineering`)**
- **Your team's files (0):** none.
- **Other teams' files (21):** all under `x-pack/platform/plugins/shared/alerting/server/` (`@elastic/response-ops`).
- **Unowned:** none.

The PR touches zero files owned by Detection Engineering. The accountable reviewer is ResponseOps (already requested, no reviews yet). The change is motivated by Security Solution bulk operations, so the detection team is the main consumer rather than the owner.

---

### Context / Motivation

[Issue #273680](https://github.com/elastic/kibana/issues/273680) (epic [#298281](https://github.com/elastic/kibana/issues/298281)) reports that bulk rule operations reload the same connectors once per rule:

> Importing 1000 rules that share a connector produces up to ~3000 redundant Elasticsearch `POST /_mget`s — each rule reloads the same connector via `actionsClient.getBulk`

The issue originally proposed a dedicated `bulkValidateActions` function and said an earlier optional-parameter attempt ([commit `d0483a2`](https://github.com/elastic/kibana/pull/268133/changes/d0483a20df2fa7e96cb7ecff036656185b69147f)) had been dropped as a "messier architecture". The PR goes back to that optional-parameter approach (Option D in the [tradeoffs doc](https://github.com/sdesalas/kibana-knowledge/blob/main/reports/bulk-create-rules/2026-06-17.bulk-validate-actions-tradeoffs.md)). The author's [issue comment](https://github.com/elastic/kibana/issues/273680#issuecomment-7740712243) explains why:

> `bulkValidateActions` turned out to be an extensive change that still would not have covered every `getBulk` call (`denormalizeActions` and system action authorization would have kept fetching per rule), and it would have left separate validation pathways for bulk and single-rule operations.

### Validating the issue — does this PR address it?

**The concern is technically valid. The PR addresses it for the common case, with one gap worth understanding (see Residual caveat).**

- **Where the problem manifests.** Three helpers each call `actionsClient.getBulk` with one rule's connector IDs: `validateActions` (`rules_client/lib/validate_actions.ts`), `validateAndAuthorizeSystemActions` (`lib/validate_authorize_system_actions.ts`) and `denormalizeActions` (`rules_client/lib/denormalize_actions.ts`, reached through `extractReferences`). The bulk methods call them inside a per-rule `pMap`.
- **Why the old approach was a problem.** `getBulk` does an authorization check, a saved objects `bulkGet` (ES `_mget`) and one audit event per connector, every time. For 1,000 rules sharing one connector that is 1,000–3,000 identical round trips in one request.
- **How the PR fixes it.** `prefetchConnectors` (`rules_client/lib/prefetch_connectors.ts`) unions all connector IDs, calls `getBulk` once and returns a `Map`. Each of the three helpers first asks `getConnectorsForIds(map, ids)` and only calls `getBulk` if the map is absent or does not hold every requested ID.

| | Before | After |
|---|---|---|
| bulk create / update | up to 3 `getBulk` per rule | 1 per batch |
| bulk edit / edit params | 1–3 `getBulk` per rule | 1 per 100-rule page |
| single-rule create / update | 2–3 `getBulk` | unchanged (no map passed) |

- **Residual caveat.** `actionsClient.getBulk` throws if *any* requested connector is missing (`Failed to load action <id> (404)`). The prefetch asks for the union of a whole batch or page, so a single rule pointing at a deleted connector makes the prefetch fail and every rule in that batch/page falls back to per-rule fetches. Results stay correct, but the saving is lost for those rules. The PR's test step 8 shows this (~900 fetches on both branches).

### Summary

Bulk rule create, update, edit and edit-params now fetch all the connectors they need once per batch (or once per 100-rule page for edits) and pass them to the existing validation and reference-extraction helpers as an optional map. Nothing is removed: without a map, or when the map lacks an ID, the helpers behave exactly as before. Single-rule paths do not pass a map and are unchanged.

The diff matches the PR description and the (now updated) issue. Two small gaps between description and code:

- The Approach section says the helpers fall back "if a connector is missing from [the map]". True, but in practice a missing connector fails the whole prefetch first, so the fallback applies to the entire batch/page, not just the one rule. This is only spelled out in test step 8.
- The description says unit tests cover "the map and fallback paths in each helper". `denormalizeActions` has no test file and no direct test for either path, and `bulkUpdateRules` has no test asserting the prefetch wiring.

### Files touched

- **New helper** — `rules_client/lib/prefetch_connectors.ts` (+ test): `prefetchConnectors` (one union `getBulk`, returns a map or `undefined` on failure), `getActionIds` (turns a stored rule's `actionRef`s back into connector IDs) and `getConnectorsForIds` (all-or-nothing lookup that decides map vs fetch).
- **Helpers that read connectors** — `validate_actions.ts`, `validate_authorize_system_actions.ts`, `denormalize_actions.ts`, `extract_references.ts`: each gains an optional `connectors` parameter and tries the map before `getBulk`.
- **Bulk create / update** — `bulk_create_rules.ts`, `bulk_create/utils.ts`, `bulk_create/types.ts`, `bulk_update_rules.ts`, `bulk_update/utils.ts`: prefetch at the top of `runBatch` / `putAttempt`, pass the map into `prepareRule` / `prepareUpdate`.
- **Bulk edit** — `rules_client/common/bulk_edit/bulk_edit_rules_occ.ts` (prefetch per page), `bulk_edit_rules.ts`, `types.ts`, `update_rule_in_memory.ts`, `methods/bulk_edit/bulk_edit_rules.ts`, `methods/bulk_edit_params/bulk_edit_rule_params.ts`: carry the map from the page loop to the per-rule update, and collect connector IDs named in `actions` operations.
- **Tests** — new `prefetch_connectors.test.ts`; map/fallback cases added to `validate_actions.test.ts` and `validate_authorize_system_actions.test.ts`; a "connector prefetch" block in `common/bulk_edit/bulk_edit_rules.test.ts`; one mock adjustment in `bulk_create_rules.test.ts`.

### Flow trace

Bulk edit of 1,000 rules, e.g. "add tag" from the Security rules table:

1. `bulkEditRules` (`methods/bulk_edit/bulk_edit_rules.ts`) builds the options. New: `connectorIds` = every connector ID named in an `actions` operation (empty for a tag edit).
2. `bulkEditRules` (common) → `retryIfBulkEditConflicts` → `bulkEditRulesOcc`, which pages through matching rules 100 at a time with a point-in-time finder.
3. Per page, `bulkMigrateLegacyActions` runs first. It mutates the rules in place (`rule.attributes.actions`, `rule.references`), which is why the prefetch must come after it.
4. New: `prefetchConnectors` is called with `getActionIds(rule)` for each rule on the page plus `connectorIds`. `getActionIds` uses `injectReferencesIntoActions`; if a rule has a dangling `actionRef` it returns `[]` for that rule instead of throwing.
5. `prefetchConnectors` calls `actionsClient.getBulk` once (auth check, `_mget`, audit events). On any error it logs at debug and returns `undefined`.
6. `pMap` (concurrency 50) calls `updateFn` per rule with the shared map.
7. `updateRuleAttributesAndParamsInMemory` → `updateRuleInMemory`. For `actions` operations, `getUpdatedAttributesFromOperations` runs `validateAndAuthorizeSystemActions` and `validateActions` against the operation payload, now with the map.
8. `updateRuleInMemory` calls `extractReferences` → `denormalizeActions` on the rule's final action list, now with the map. This runs for every edited rule, which is why tag edits benefit too.
9. Each helper calls `getConnectorsForIds`. All IDs present → no `getBulk`. Otherwise → `getBulk` as on `main`.
10. On an OCC conflict the retry re-enters `bulkEditRulesOcc`, so connectors are fetched again for the retried rules.

Bulk create/update is the same idea with one prefetch at the top of `runBatch` / `putAttempt` built from the incoming rule data.

### Assumptions

- **Every connector in a batch/page exists.** `getBulk` is all-or-nothing, so the optimisation only applies when no rule in the batch/page references a missing connector.
- **Connectors do not change during a batch/page.** A connector deleted, or losing its secrets, after the prefetch is not noticed until the next batch/page. On `main` the same race exists per rule, just with a much smaller window.
- **Consumers treat the shared connector objects as read-only.** One map is shared by up to 50 concurrent rule updates. The three helpers only filter/find/map over the results today; I found no mutation.
- **One authorization check is equivalent to N.** The per-rule `ensureAuthorized({ operation: 'get' })` inside `getBulk` is skipped when the map is used. Same user and request, and an unauthorized user fails the prefetch and then fails per rule as before.
- **`bulkMigrateLegacyActions` keeps mutating rules in place.** The page prefetch reads `rule.attributes.actions` and `rule.references` after migration. If that helper ever returns new objects instead, the prefetch would silently miss migrated connectors (fallback still keeps results correct).
- **Result order does not matter.** `getBulk` returns in-memory connectors first; `getConnectorsForIds` returns in requested-ID order. The helpers look up by ID, so the only visible difference would be the order of names in an "Invalid connectors: a, b" message.

### Risks

1. **One missing connector disables the optimisation for its whole batch/page, silently.** Confirmed in `actions_client.ts` `getBulk` (throws `Failed to load action … (404)` on the first missing saved object). Rules pointing at deleted connectors are not unusual in long-lived deployments, so some customers may see little or no gain, and the only trace is a debug log line (`batched connector prefetch failed`).
2. **Fewer connector audit events.** `getBulk` logs one `connector_get` audit event per connector per call. A 1,000-rule bulk edit used to emit 1,000+ such events and now emits about one per page. Probably welcome, but it is a visible change in the audit trail that ResponseOps/security should be aware of.
3. **Test coverage is thinner than the description claims.** No direct test for the map or fallback path in `denormalizeActions`; nothing asserts that `bulkUpdateRules` or `bulkCreateRules` call `getBulk` once per batch (the bulk create test change only fixes a mock). The wiring is covered for bulk edit only.
4. **Two paths per helper can drift.** Acknowledged in the PR as the cost of Option D. The fallback path is now the rarely exercised one in bulk flows, so regressions there would show up only in the degraded case from risk 1.
5. **Stale connector snapshot within a batch/page.** Low: the window is seconds and the outcome (a rule saved against a connector that just changed) can already happen on `main`.

### Open questions

- Should the prefetch tolerate missing connectors (e.g. fetch what exists and leave the missing IDs out of the map), so one bad rule does not send 99 others down the slow path? `getConnectorsForIds` already handles a partial map per rule.
- Is debug the right log level for a failed prefetch, given it is the only signal that the optimisation is not applying?
- Is ResponseOps comfortable with the drop in `connector_get` audit events for bulk operations?
- Is a direct `denormalizeActions` test (map path and fallback) and a "one `getBulk` per batch" assertion for bulk create/update worth adding before merge?
- `validateActions` and `validateAndAuthorizeSystemActions` still call `actionsClient.listTypes` once per rule. It is in-memory, and out of scope per the PR, but is a follow-up planned?
- The new helper carries multi-paragraph doc comments and a non-null assertion in `getConnectorsForIds`. Fine functionally; worth a glance against the repo's "one concise sentence" comment guideline before reviewers raise it.

### Notes for your codebase map

- Every rule write path funnels connector reads through three helpers: `validateActions`, `validateAndAuthorizeSystemActions` and `denormalizeActions` (via `extractReferences`). Anything that saves a rule runs `extractReferences`, even edits unrelated to actions.
- `actionsClient.getBulk` is all-or-nothing: it authorizes, resolves in-memory (preconfigured/system) connectors first, then `bulkGet`s the rest and throws on the first missing saved object. It also writes one audit event per connector.
- Stored rules do not hold connector IDs in their actions, only an `actionRef`. The ID lives in `references`, or inside the `actionRef` itself for preconfigured (`preconfigured:`) and system (`system_action:`) connectors. `injectReferencesIntoActions` reverses this.
- Bulk edit pages rules 100 at a time in `bulkEditRulesOcc` and runs the SIEM legacy action migration per page, mutating the fetched rules in place before the per-rule update.
- For `actions` operations, bulk edit validates the operation payload, but `extractReferences` runs on the merged, final action list. Those are two different connector ID sets.
- `validateActions` returns early when a rule has no actions, and `denormalizeActions` guards on `alertActions.length`, so rules without actions never fetch connectors. The per-rule cost is specific to rules that have actions.

### Follow-up Review Activities

1. **All-or-nothing prefetch (risk 1).** Looked again at where a missing connector takes the whole batch/page down the slow path, and drafted a self-review comment for the PR raising it as possibly not the best approach, with a fix left open for an upcoming change. The comment was posted by the author: [r4946542853](https://github.com/elastic/kibana/pull/311244/changes#r4946542853).
   - The call is `actionsClient.getBulk({ ids: [...unionIds], throwIfSystemAction: false })` at `rules_client/lib/prefetch_connectors.ts` L52 (commit `feac53982db1`).
   - `getBulk` (`actions/server/actions_client/actions_client.ts`) throws `Failed to load action <id> (<status>)` on the first saved object error and has no option to skip missing connectors. The error names only the first missing ID.
   - `getConnectorsForIds` already returns `undefined` for a rule whose IDs are not all in the map, so a partial map would limit the fallback to the rules that reference the missing connector. Those rules would still fail individually with the same error as today.
   - Next: weigh the options for tolerating missing connectors in the prefetch.
