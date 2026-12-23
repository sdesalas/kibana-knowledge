# PR Review: #311933 — [Security Solution][Alerts] Limit query-based alert assignment to `10k` alerts and report failed alerts

**PR:** [elastic/kibana#311933](https://github.com/elastic/kibana/pull/311933) by @ashokaditya
**Created Date: 2026-12-18**
**PR status:** still a draft as of 2026-12-21, head `23ce53a4`.

**Scale:** Substantive. +1,799 / −451 over 23 files, but roughly half is generated OpenAPI output and tests moved from one file to another.

---

### Context / Motivation

The PR is part of the epic [security-team#20774](https://github.com/elastic/security-team/issues/20774), "Bulk assign and unassign alerts beyond the 100-alert limit". Today assign and unassign only act on explicitly selected rows, so the page size caps them at 100 alerts, and both actions are disabled once an analyst selects all matching alerts. Status changes already run as a query over the full selection. The epic, raised from two customer requests, makes assign and unassign work the same way.

| Sub-issue | What it covers |
| --- | --- |
| [#21148](https://github.com/elastic/security-team/issues/21148) (closed) | `query` option on the assignees route |
| [#21149](https://github.com/elastic/security-team/issues/21149) | Limits and response. **This PR.** |
| [#21366](https://github.com/elastic/security-team/issues/21366) | Report only the alerts a bulk update changed |
| [#21570](https://github.com/elastic/security-team/issues/21570) | Report a partial update on the unified alerts and attacks assignee routes |
| [#21150](https://github.com/elastic/security-team/issues/21150) | Decide scope for tags, Attacks and v2 alerting routes |
| #21151 to #21154 | UX: enable select-all, result feedback, over-limit message, telemetry |

Two points from the epic matter for this review:

- The epic lists "Is there a technical ceiling on query-based updates?" as an open question, and it has no answer on record. The PR picks 10k.
- Partial updates on the unified alerts and attacks routes have their own sub-issue, #21570. Changes to the shared `updateAlertsAssignees` helper that affect those routes fit better there.

This follows [#309461](https://github.com/elastic/kibana/pull/309461), merged 2026-12-11, which added a `query` selector to `POST /api/detection_engine/signals/assignees`. The linked issue [security-team#21149](https://github.com/elastic/security-team/issues/21149) asks for:

> - The response has the number of updated alerts.
> - The response lists failed alerts with an error for each one.
> - A partial failure does not hide the alerts that succeeded.
> - The route applies the platform limit for query-based bulk updates.
> - A selection over the limit returns a clear error code. The UI can use this code.
> - API tests cover success, partial failure and a selection over the limit.

Dev note from the issue: *"Use the v2 `_bulk_assign` response (`affected_count`, `errors`) as a model."*

### Summary

When a request uses `query`, the route now counts the matching alerts first. If more than 10,000 match, it returns a 400 with `attributes.code: ALERT_SELECTION_OVER_LIMIT` and changes nothing. Every 200 response (for both `ids` and `query`) now adds `affected_count` and `errors` on top of the raw Elasticsearch body. When some alerts fail on a `query` request, the route now returns a 200 that lists the failed alerts. Before, it returned the Elasticsearch error status. The `ids` path still returns the error.

That covers the issue. The PR also changes how partial failures are audit-logged in the shared `updateAlertsAssignees` helper, which affects two other routes. It also refactors how the query is built across the prefetch and the update, and moves all the query tests into a new file. None of that is needed for the issue (more below). Revised 2026-12-21: the shared query builder and the test move are accepted, see activities 7 and 11.

### Files touched

- **Core of the fix:** `set_alert_assignees_route.ts` (limit check, 200-on-partial, response builder), `alerts_query_selection.ts` (new: count + shared query builder), `partial_alerts_update.ts` (new: pulls the result out of the thrown ES error), `build_alert_assignees_response.ts` (new: adds `affected_count`/`errors`), `constants.ts`, `translations.ts`.
- **API contract (mostly generated):** `set_alert_assignees_route.schema.yaml` plus its `.gen.ts`, the two bundled schemas, the two `oas_docs/output` files, and three generated API clients.
- **Shared helpers changed along the way:** `update_alerts_assignees.ts` (audit change + selection refactor), `prefetch_changed_list_fields.ts` (uses the shared builder), `prefetch_previous_statuses.ts` (pulls out `getTotalHitsCount`, which the status route also uses).
- **Tests:** new `set_alert_assignees_by_query_route.test.ts` (595 lines, mostly moved), `set_alert_assignees_route.test.ts` (−313), `partial_alerts_update.test.ts`, `update_alerts_assignees.test.ts`, FTR `assignments.ts`.

### Flow trace — `query` request

1. `validateBody` picks the `query` branch, then the existing assignee array and count validators run.
2. `capAssigneesForEvent` (pulled out of the handler, logic unchanged) caps the assignee lists for the event payload.
3. `exceedsAlertSelectionLimit` runs `search` with `size: 0`, `track_total_hits: 10001`, and the same filter and `runtime_mappings` as the update. It throws if the search timed out or a shard failed. If more than 10,000 alerts match, the route returns `response.customError(400, { message, attributes: { code, limit } })`.
4. If there's an `eventBus`, the prefetch runs. If it fails, the error is swallowed and no event is sent.
5. `updateAssignees` calls `updateAlertsAssignees`, which calls `updateByQuery`. When some docs fail, ES responds with an error status and the client throws a `ResponseError` that carries the full result body. `updateAlertsAssignees` writes one bulk audit failure and rethrows. On the `query` path only, `.catch(recoverPartialUpdate)` turns that error back into a normal result.
6. The event is sent only when `failures` is empty. The query path already sent no event on partial failure, because it used to throw, so behaviour here doesn't change.
7. `response.ok(buildAlertAssigneesResponse(result))` sets `affected_count = updated` and `errors = failures` (keeping only entries that have both `id` and `cause`).
8. Anything that throws goes through `transformError` and `siemResponse.error`.

### Does it go beyond the scope of the fix?

Yes, in a few places. The core fix is tight, but there's a fair bit of extra work on top.

| Change | Needed for the issue? | Note |
| --- | --- | --- |
| Count + 400 over the limit | Yes | |
| `affected_count` / `errors` in the 200 | Yes | |
| Partial failure → 200 (query only) | Yes | "A partial failure does not hide the alerts that succeeded" |
| Audit change in `updateAlertsAssignees` | **No** | Affects other routes too, see below |
| `buildAlertsQuerySelection` + `narrow` param, `buildChangedOnlyQuery` → `buildChangedOnlyClauses` | ~~Partly~~ Yes | ~~The count needs the same filter. Rewriting the prefetch and the update to share it is extra~~ Revised 2026-12-21: justified. The PR description says the count, the prefetch and the update match the same alerts by construction |
| `getTotalHitsCount` in `prefetch_previous_statuses.ts` | No | Small DRY cleanup in the status-route helper |
| Pulling out `capAssigneesForEvent` / `prefetchChangedAlerts`, dropping `withSiemErrorHandling` | Partly | One `try` around count, prefetch and update is reasonable. The cap extraction is just moving code. Revised 2026-12-21: the extractions likely keep the handler under the lint complexity limit of 20 |
| Moving 18 query tests into a new file | **No** | About 300 lines of diff noise. I checked: all 18 tests made it across by name, so no coverage was lost. Accepted 2026-12-21, see activity 7 |

**The audit change is the one that matters.** `updateAlertsAssignees` is shared with `unified_alerts/set_alert_assignees_route.ts` and `attacks/set_attacks_assignees_route.ts`. Both are `ids`-only ~~and already released~~. Before this PR, a partial failure logged a failure event for **every** id, which also blamed alerts that did succeed. Now it logs **one bulk event with no alert ids**. The per-id intent events are still written, but the failure record no longer says which alerts failed. The fix is arguably right in spirit, but it's a behaviour change to the audit log for three routes~~, and it really belongs in its own PR~~. A better version would log one failure for each id in `failures`. Revised 2026-12-21: the PR description and the code comment state the reason for the change. What stays open is that the new event does not say which alerts failed.

The `prefetch_changed_list_fields.ts` change is safe for the tags routes. They only call `prefetchChangedListFieldIds` (the ids version), which this PR doesn't touch.

### Is the new error output shape necessary as a schema change?

**Short version:** a machine-readable code is required (the issue asks for one), and the runtime side is fine. The new named schema is more than the issue needs.

- **Runtime:** `response.customError({ statusCode: 400, body: { message, attributes } })` is the standard Kibana core pattern, and core adds `statusCode`/`error` to the body by itself. `siemResponse.error` can only carry `message` + `status_code`, so stepping away from it for this one error makes sense.
  - The catch is that the route now returns **two 400 shapes**: SIEM `{ message, status_code }` for the in-handler validation errors, and platform `{ statusCode, error, message, attributes }` for the over-limit error. Route-level `badRequest` already comes back platform-shaped, so this mess already existed, but the PR adds to it.
- **Schema:** the new `AlertSelectionOverLimitError` component repeats `statusCode`/`error`/`message` from `PlatformErrorResponse` and adds `attributes`. Because it overlaps `PlatformErrorResponse` (which doesn't set `additionalProperties: false`), a body can match both, which breaks `oneOf`. So the PR switches to `anyOf`. That switch is a symptom of the duplicate schema.
- **What the generated type is used for:** only a `satisfies Pick<AlertSelectionOverLimitError, 'message' | 'attributes'>` on a 5-line object in the route. Nothing validates against it at runtime.
- **`code` is an enum with one value.** Adding a second code later means another schema change anyway.
- **Leaner option:** leave `oneOf` alone and document the code in the route description plus the `selectionOverLimit` example. Both are already in the PR. That's enough for a UI to switch on `attributes.code`, with no component, no `anyOf`, and no codegen churn. Adding an optional `attributes` to the shared `PlatformErrorResponse` would be the "typed" option, but it touches a lot more.
- The bot reported **no breaking changes** in the public OAS surface.

On the **200 schema**: making `affected_count`/`errors` required fields is fine, since the server always sets them. But the `errors` item shape differs from the v2 model the issue pointed to. v2 uses `{ id, error: { code, message, details? } }`, while this PR uses `{ id, status_code, message }`. That may be on purpose (ES gives an HTTP status, not a domain code), but the PR doesn't say.

### Other slop / overengineering

- **The `errors` description is 7 sentences of ES internals** (version conflicts, abort at first failure, shard failures), copied into 6 files (the YAML, `.gen.ts`, 2 bundled schemas, 2 `oas_docs` outputs). One sentence is enough. The caveats belong in the route description or in docs.
- ~~**`partial_alerts_update.ts`** exports two functions and has its own test file for about 10 lines of logic. `recoverPartialUpdate` is used in one place, a `.catch` in the route. It could be one function.~~ Dropped 2026-12-21: both functions have a caller. `getPartialUpdateResult` serves the audit path and `recoverPartialUpdate` serves the route.
- **The `updateAssignees` wrapper** is typed as `Parameters<typeof updateAlertsAssignees>[0]` only to decide whether to add `.catch`. That decision could be made inline, but inlining it pushes the route handler to a complexity of 21, and lint warns above 20. The wrapper is fine as it is.
- ~~**The `narrow` param on `buildAlertsQuerySelection`** is a general-purpose hook with one caller.~~ Dropped 2026-12-21: `narrow` is how the prefetch adds its changed-only clauses on top of the shared filter.
- **`MAX_ALERTS_PER_QUERY_REQUEST = 10_000`** is a new literal, but a route comment depends on it being equal to `MAX_ALERTS_PER_TRIGGER`. Either define one from the other or drop the comment, or the comment will go stale quietly.
- **Too many comments:** lots of multi-line comments that restate the code or the PR description, in a stiff style (e.g. 3 new lines above the event guard, 3 above `updateAssignees`, a "why" comment on nearly every test).
- **The FTR over-limit test bulk-writes 10,001 docs** into the alerts index on every CI run. The unit test already covers the 400 logic, but the issue asks for an API test of a selection over the limit, so it stays.
- **The PR description** is very long, with a bullet for almost every implementation detail. It's thorough, but the decisions get lost in it.

### Assumptions

- When some docs fail, ES `_update_by_query` responds with a non-2xx status and the full result body, and the JS client throws a `ResponseError` that carries that body. The FTR test checks this on ESS only.
- ES stops at the first bulk failure, so `errors` will usually be short, and `affected_count` vs `total` is the only way to tell that some alerts were never processed.
- No released client uses the `query` path yet (it merged 2026-12-11), so returning a 200 on partial failure there doesn't break anyone.
- The count and the update see the same alerts. The race window between the two requests is accepted.
- 10k is "what the Alerts table can select", according to the PR. Checked 2026-12-21: a select-all in the shared alerts table covers every alert that matches the query, and no 10k cap was found in the table code. The check did not trace where the total comes from.

### Risks

1. ~~**Audit log on 3 routes loses which alerts failed.** A partial failure on an `ids` request (signals, unified alerts, attacks) now writes one bulk failure event with no ids. Audit consumers can't tell which alerts failed anymore. Medium.~~ [Asked to author](https://github.com/elastic/kibana/pull/311933#discussion_r4999239126).
2. ~~**A 200 with a non-empty `errors` looks like success to today's UI**, which shows the success toast on any 200. If the UI starts sending `query` before the follow-up UI task reads `errors`, partial failures will look like full success. Medium, and it depends on what ships first.~~ Crossed out 2026-12-21: the UI only sends `ids` today, and the epic tracks the result feedback as its own task, [security-team#21152](https://github.com/elastic/security-team/issues/21152).
3. **Two 400 shapes on one route.** A client that only parses `status_code` will miss the over-limit case. Low–medium.
4. **An incomplete count throws a plain `Error`, so the caller gets a 500 with no code.** The UI can't tell it apart from a real failure or know it's worth retrying. Low.
5. **One extra search per `query` request**, which also runs any runtime-mapping scripts. The cost is capped by `track_total_hits: 10001`. Low.
6. **Serverless isn't verified locally.** The partial-failure test is `@skipInServerless`, and the over-limit write path wasn't checked on serverless. CI did go green.
7. **Failures at the count stage leave no audit event.** The audit intent and failure events are written inside `updateAlertsAssignees`, which runs after the count. A `query` request that fails at the count (malformed query, Elasticsearch 403, incomplete count) or is rejected over the limit returns before any audit call. Before this PR the same malformed query reached the update and logged an intent and a failure. `auditAlertUpdatePreOperationFailure` exists for failures before the update. Low–medium. See activity #9.
8. **A 200 with `errors: []` does not prove a full success.** A recovered partial update whose `failures` holds a shard search failure returns 200 with an empty `errors`, because `buildAlertAssigneesResponse` keeps only entries with an `id` and a `cause`. `total` only counts what the search found, so comparing it with `affected_count` does not reveal it either. Only the raw `failures` does. A unit test pins this, so it is deliberate. Low–medium. See activity #9.
9. **Partial-update handling now differs between sibling helpers.** `partial_alerts_update.ts` sits in `common/operations` as a generic module, but only `updateAlertsAssignees` uses it. `update_alerts_tags.ts` and the workflow status helper still log a failure for every id when Elasticsearch throws for a partial update. The same failure is now audited two different ways depending on the action. Low. See activity #10.

### Open questions

- ~~Why change the audit behaviour for every caller of `updateAlertsAssignees` in this PR?~~ Answered 2026-12-21: the PR description and the code comment give the reason. On a partial failure the old code logged a failure for every id, including the ids that succeeded. The description also says the change applies to all the routes that use the helper.
- Would logging one failure per id in `failures` be better than one bulk event?
- ~~Does the UI need a generated type for the over-limit error? Or would the description + example be enough, so `oneOf` stays and the new component goes away?~~ [Asked to author](https://github.com/elastic/kibana/pull/311933#discussion_r4999239115).
- Why `{ id, status_code, message }` instead of the v2 `{ id, error: { code, message } }` the issue pointed to?
- Should `MAX_ALERTS_PER_QUERY_REQUEST` be defined as `MAX_ALERTS_PER_TRIGGER`, since the code depends on them being equal?
- ~~Where does the 10k limit come from? The issue asks to confirm the platform limit, and whether the update runs in one request or as a background task. Neither question has an answer on record.~~ [Asked to author](https://github.com/elastic/kibana/pull/311933#discussion_r4999239158).
- Should an incomplete count return a 503 or carry a code, instead of a plain 500?
- Should a request rejected over the limit, or a count that fails, write an audit event with `auditAlertUpdatePreOperationFailure`?
- Should a partial update with a shard search failure be a 200 with an empty `errors`, or should the caller get a signal in the new fields?
- Should the tags and workflow status helpers get the same partial-update audit handling, or is that left to [security-team#21150](https://github.com/elastic/security-team/issues/21150)?

### Notes for your codebase map

- When some docs fail, ES `_update_by_query` responds with an **error status**, so the JS client throws a `ResponseError` whose `body` is the full result. That's easy to mistake for a total failure.
- `_count` doesn't accept `runtime_mappings`. To count with runtime fields, use `search` with `size: 0` and `track_total_hits: N + 1`.
- `siemResponse.error` can't carry a machine-readable code. `response.customError({ body: { message, attributes } })` is the core way to do it.
- `updateAlertsAssignees` is shared by the signals, unified alerts and attacks assignee routes, so any change there affects all three.
- In the Security OAS schemas, two `oneOf` variants that can match the same body are invalid, because the shared error schemas don't set `additionalProperties: false`. That's why this PR uses `anyOf`.

### Follow-up Review Activities

1. **2026-12-18, 16:45 CET: replied to the author in the Slack review-request thread.** Said the PR is more than can be pushed through the same day, and listed the main concerns: the named `AlertSelectionOverLimitError` schema, unnecessary refactors, helpers that could be inlined, verbose error descriptions, unnecessary comments, changes beyond the stated purpose, and the audit logic change. Asked to pick it up after their PTO. The author agreed to resume in early January 2027.
2. **Drafted the inline comments for when the review resumes.** One light top-level comment and six inline comments, kept locally in `drafts/prs/311933/feedback.md`. Nothing was posted to GitHub at that point.
3. **2026-12-21: checked this review against the PR head.** The head was unchanged, and the main claims held: the audit change on the `ids` path of three routes, the callers of `updateAlertsAssignees`, the 18 moved tests, the schema overlap, and the line numbers of the draft comments. Corrections made above: the `errors` description is 7 sentences, the issue has 6 acceptance criteria, and the PR is still a draft. Two more findings:
   - The switch to `anyOf` was a response to a review bot, which flagged the `oneOf` overlap and offered `anyOf` as one of two fixes.
   - "Already released" is not confirmed for the attacks route, which landed behind a feature flag in May 2026. The draft comment no longer says it.
4. **2026-12-21: read the linked issue in full.** The sixth acceptance criterion asks for API tests of success, partial failure and a selection over the limit, so the 10,001-doc FTR test is required and the question about it is dropped. The issue's two open questions (the technical ceiling for query-based updates, and one request or a background task) have no answer on record, so a question about the origin of the 10k limit was added to the draft comments.
5. **2026-12-21: revised the draft comments.** Fixed the facts in the audit, `errors` description and comment-trimming comments. The schema comment now mentions that `common` already exports `ALERT_SELECTION_OVER_LIMIT_ERROR_CODE`. The top-level comment now says the limit check and the new response fields look right.
6. **2026-12-21: applied the feedback to a local copy of the PR to see the end state.** The diff against main goes from 23 files (+1,799 / −451) to 19 files (+1,499 / −403), and the five affected unit test suites pass. `update_alerts_assignees.ts`, its test, `prefetch_changed_list_fields.ts` and `prefetch_previous_statuses.ts` drop out of the diff. What this showed:
   - Inlining `updateAssignees` pushes the route handler over the lint complexity limit, so that draft comment is crossed out and the wrapper stays.
   - Reverting `getTotalHitsCount` leaves a third copy of the same one-line total-hits expression, in the count. Keeping that small helper would be reasonable.
   - The `oas_docs` outputs were edited by hand, because their generator needs a snapshot from a running Kibana.
   - A type check of the plugin was inconclusive. It stopped on 51 errors in unrelated packages, none of them in the changed files.
7. **2026-12-21: compared the bodies of the 18 moved tests.** 15 are identical. Two were rewritten to use a new `mockSearches` helper, because the route now runs a count search before the prefetch. One could not be compared cleanly. Decision: the test move is acceptable, and no comment will be posted about it.
8. **2026-12-21: posted the feedback on the PR.** One [comment-only review](https://github.com/elastic/kibana/pull/311933#pullrequestreview-6437759838), which neither approves nor requests changes, with the top-level comment and four inline comments:
   - `AlertSelectionOverLimitError` schema: asks to drop the component and keep the code documented in the route description and the example.
   - Audit change in `updateAlertsAssignees`: points out that the bulk event no longer says which alerts failed, and asks about the reasoning.
   - Code comments: asks for a one-liner above the event guard, and fewer comments that restate the code.
   - 10k limit: asks for performance figures on an update of that size.
9. **2026-12-21: focused review pass on error handling**, over the PR head `23ce53a4`.
   - Raised as Risk #7: a failure or rejection at the count stage (`set_alert_assignees_route.ts` lines 214-224) writes no audit event.
   - Raised as Risk #8: a 200 with `errors: []` can hide a shard search failure (`build_alert_assignees_response.ts` lines 27-28, `partial_alerts_update.ts` lines 10-18).
   - Risk #4 confirmed and unchanged: an incomplete count throws a plain `Error` (`alerts_query_selection.ts` lines 51-53), so the caller gets a 500 with no code.
   - Nit: a `query` update where every alert fails (`updated` is 0) is not recovered. The caller gets the failure status, such as 403 or 429, with the Elasticsearch body as a string in `message`, so the structured `errors` list is missing exactly when everything failed.
   - Nit: `errors[].id` drops the `index` of the failure. The same `_id` can exist in more than one backing index, and only the raw `failures` says which one failed.
   - Checked and clean: `recoverPartialUpdate` rethrows everything that is not a real partial result, with its status intact. The count is awaited inside the `try`. A prefetch failure is swallowed on purpose and only suppresses the event. The `hasFailures` guard stops the event on a partial update. An over-limit request changes nothing.
   - Noted as deliberate: a partial failure on an `ids` request still returns the error status although some alerts changed. The PR documents and tests it.
10. **2026-12-21: focused review pass on architecture**, over the PR head `23ce53a4`.
    - Raised as Risk #9: the partial-update handling is generic in name and placement but applied to assignees only (`update_alerts_assignees.ts` lines 79-90 against `update_alerts_tags.ts` lines 51-57).
    - Nit: the thrown Elasticsearch error is interpreted in two layers. The helper reads it for the audit event (`update_alerts_assignees.ts` line 81) and the route reads it again for the response (`set_alert_assignees_route.ts` line 118). The unified alerts and attacks routes therefore get the audit half of the behaviour without the response half. Related to Risk #1.
    - Nit: `alerts_query_selection.ts` line 10 imports `getTotalHitsCount` from `prefetch_previous_statuses.ts`, so a generic selection module depends on the status prefetch module for a one-line helper. `prefetch_changed_list_fields.ts` already does the same.
    - Nit: `buildAlertsQuerySelection` covers the assignee requests only. The status route still builds the same shape by hand (`open_close_signals_route.ts` line 322, `prefetch_previous_statuses.ts` line 307).
    - Nit: the route no longer uses `withSiemErrorHandling`, which six sibling routes use, and has its own `try`/`catch` (lines 211-258). The wrapper cannot return a custom 400 from inside, so the divergence has a reason.
    - Nit: `MAX_ALERTS_PER_QUERY_REQUEST` has a generic name but lives under `alert_assignees`, and the status route has no such limit.
    - Nit: the route handler sits at the lint complexity ceiling of 20. Three extractions keep it there, so the next branch will need a restructure.
    - Checked and clean: dependency direction (server imports from `common`, no cycles), the count helper in `common/operations` with the limit policy in the route, and the response builder kept local to the route.
11. **2026-12-21: reassessed the shared query builder.**
    - The PR description explains `buildAlertsQuerySelection`: the count, the prefetch and the update must select the same alerts, and one builder makes them match by construction.
    - The limit check depends on it. If the count built a different query from the update, it would count the wrong set of alerts.
    - The review comment that asked for the count to build its own query was withdrawn from the PR before anyone replied.
    - The scope table and the slop list above are revised to match.
