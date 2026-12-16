# Handoff — #304647 bulk action batching (design review + perf testing)

## Context

- User: sdesalas (Kibana detection engine). Repo: `/Users/sdesalas/Code/sdesalas/kibana-3rd`. Remote `upstream` = elastic/kibana, `origin` = personal fork.
- Problem: [#304647](https://github.com/elastic/kibana/issues/304647). `POST /api/detection_engine/rules/_bulk_action` delete OOMs on a 1 GB ECH deployment at ~4k+ rules. The route loads every full rule up front and keeps them until the response is built.
- This session designed and prototyped locally a per-batch approach for **all** bulk actions. It's annotated with WARNING/INFO/TODO comments and saved as an investigation patch. **Not reviewed, not tested.** The user still has to review the design and decide whether it's what they want.

## Original dialog

Key user prompts, with notes.

- "Assess different approaches … Code solution should be elegant and easy to read. If we modify the existing architecture the new proposed solution should be modular and easily adopted by other actions. Avoid hacks and messy approaches"
  - This is the standing design bar. Partially loaded rules typed as full `RuleAlertType` were rejected twice as "a hack".
- "My thinking is more along the lines of running the query first and getting a list of ids. Retaining that list of ids for ordering purposes. Then batching the id queries … having the switch statement inside a loop."
  - This is the user's design and it's what's implemented. Batch size was later raised from 500 to 1000.
- "I didnt say I liked your "design". I like the idea."
  - Never present agent sketches as agreed. Separate the idea the user likes from any design that still needs review.
- "Why didnt you check?"
  - Verify in code before presenting options or open questions.
- "For change history, its ok to pass that in to the bulk alerting methods. … I want // WARNING or // TODO in the sections that are tricky"
- "If bulk get rules is problematic then use findRules with a list of ids in the query."
- "Hey type checks, are you following guidance in CLAUDE.md?"
  - Run the security_solution type check with `nice -n 19`. Run `source ~/.nvm/nvm.sh && nvm use` before any node script (Node v24.22.3).
- "Ah ok, there is some sense to leaving full rules per batch. We can always reduce the batch size. Make sure that calls to fetchRulesByIds error out if the count is > 1000."
  - Decision: no `fields` trimming per action. Batch size is the memory knob.
- "You keep adding info without context…" / "Dont overstep. Stick to your section dont rewrite the whole doc"
  - Notes must be self-contained, with no invented labels. Edit only your own section of `working-notes.md`.
- "Lets review approach first then deal with tests."
  - Don't write or rewrite tests until the user signs off on the design.
- "Remove previous comments + memory tracing already saved in .knowledge/patches. Its distracting me."
  - Done. The heap tracing now lives only in its own patch.
- "Yes, all need comments, feel free to temporarily rescind the CLAUDE.md guidance on commenting, this patch we're creating is for investigation purposes and comments are actually useful in it."
  - The verbose comments are intentional in the investigation patch. Condense them before any real PR.
- "Some warnings could be INFO" → the agreed split was applied (see Conclusions).
- Handoff framing: "I still need to review the design and test it see if its what I want. The implications are wide since all _bulk_actions will no longer have limits and will just take longer to process. But we have to ensure that performance is not unduly affected and because so many actions are involved it would be a lot of testing."
  - The next agent should support the review and plan/run perf + behaviour testing across every action.
  - Precise limit picture: the route caps still exist (1000 request ids, 10k query matches, 2k for edit). What goes away is the "everything in one alerting call" ceiling, so big requests take longer instead of failing.

## Conclusions

- **Design (user's):**
  - `fetchRuleIds` resolves the ids: the request ids as-is, or query → `findRules({ fields: ['id'] })`, with the gap-filter path kept.
  - `route.ts` loops `for (const batch of chunk(ids, BATCH_SIZE))` with `BATCH_SIZE = 1000`.
  - Each batch loads full rules via `fetchRulesByIds` → `findRules({ ruleIds })`, then runs the existing `switch (body.action)`.
  - Accumulators changed from `x = …` to `x.push(...)`.
- **`findRules` over `bulkGetRules`:**
  - `bulkGetRules` returns results out of order (groups of 100, 10 concurrent) and validates/looks up legacy actions per rule.
  - `findRules` is scoped to security rule types and the user's authz. The ids become a KQL OR clause, hence the 1000 cap (`MAX_IDS_PER_FETCH`, throws if exceeded).
- **Hidden batch-size dependencies fixed:**
  - Change history `bulkCount`: alerting `bulkEnableRules`/`bulkDisableRules` gained `changeTracking?: Omit<RuleChangeTracking, 'action'>`, with metadata spread `{ bulkCount: total, ...changeTracking?.metadata }`. The route passes `{ metadata: { bulkCount: ids.length } }` to enable/disable/delete/edit, and duplicate uses `bulkCount: ids.length`.
  - Fill gaps: `bulkScheduleRuleGapFilling` gained `total` (`maxGapCountPerRule = total === 1 ? 10_000 : 1000`).
  - Export: the loop only collects `params.ruleId`. `getExportByObjectIds` runs once after the loop.
- Edit's `checkAlertSuppressionBulkEditSupport` moved before the id fetch.
- `bulkEnableRules` now validates only `{ ids, filter }`, so `changeTracking` passes the schema.
- **Concerns annotated in code:**
  - WARNING:
    - `BATCH_SIZE` must stay at or under 1000.
    - The ids are a snapshot.
    - There's no rollback across batches: a throw or abort mid-loop leaves earlier batches applied. This is new for enable/disable/edit.
    - `findRules` changes how ids sent in the request are scoped (non-security or hidden ids become not found).
    - The error handling changed (findRules throwing now fails the whole request, versus the old per-id errors).
    - Ids sent in the request aren't checked up front.
  - INFO:
    - Extra round trips per batch.
    - `bulkCount` counts every targeted id.
    - Enable by query over 1000 rules failed on `main` (alerting `maxSize: 1000`) and now works. Disable depended on ES `max_clause_count`.
    - Repeated ids aren't removed (no change at today's limits; `uniq(ids)` undecided).
    - `bulkEnableRules` only validates `{ ids, filter }` now.
  - TODO:
    - The stale comments on `MAX_RULES_IDS_FOR_BULK_ACTION` and `MAX_RULES_TO_BULK_EDIT`.
    - Delete still holds every full deleted rule until `buildBulkResponse`, so the results should be converted per batch.
    - Export still loads everything at once.
    - The legacy actions lookup in `fetchRuleIds`.
- **Memory win is partial:** `deleted`/`updated`/`created` hold full rules across batches until the response is built.
- The heap tracing (`heapMark`, sampler, `[#304647]` code comments) was removed from the tree and saved as a separate patch.

## Current state

- The prototype exists only as a patch:
  - `kibana-knowledge/patches/2026-11-25.304647-bulk-action-batched-fetch.patch`
  - 11 files: 7 WARNING, 5 INFO, 5 TODO comments.
  - Base: `main` @ `d1c18f9a8f02` (2026-11-25).
- **Files in the patch:**
  - Alerting: `bulk_enable/bulk_enable_rules.ts`, `bulk_enable/types/bulk_enable_rules_types.ts`, `bulk_disable/{bulk_disable_rules.ts,index.ts,types/index.ts}`, `rules_client/rules_client.ts`.
  - Security, under `rule_management/`:
    - `api/rules/bulk_actions/route.ts`;
    - `api/rules/bulk_actions/fetch_rules_by_query_or_ids.ts` (now exports `fetchRuleIds`, `fetchRulesByIds`, `MAX_IDS_PER_FETCH`, `BulkActionRuleNotFoundError`);
    - `api/rules/bulk_actions/bulk_enable_disable_rules.ts`;
    - `api/rules/bulk_actions/bulk_schedule_rule_gap_filling.ts`;
    - `logic/bulk_actions/bulk_edit_rules.ts`.
- **Separate local-only patch:** heap tracing at `kibana-knowledge/patches/2026-11-25.304647-bulk-delete-heap-markers.patch`. Apply it on top only for heap runs. Never commit it.
  - It was cut against the earlier tree that still used `fetchRulesByQueryOrIds`, so it will likely conflict on `route.ts` and `fetch_rules_by_query_or_ids.ts`. Expect to hand-merge or only take the `heap_mark.ts`, `bulk_delete_rules.ts` and `bulk_actions_response.ts` hunks.
- **Known broken with the patch applied:**
  - `fetch_rules_by_query_or_ids.test.ts` still imports the removed `fetchRulesByQueryOrIds`. That's all 5 security_solution type-check errors. Left on purpose until the design is approved.
  - `route.ts` handler lint complexity is 25 (max 20), a warning only.
- **Not verified:**
  - The alerting type check (blocked by an unrelated core error in `src/core/packages/plugins/server-internal/src/plugin_context.ts`; possibly needs `node scripts/kbn bootstrap`).
  - No Jest run, no FTR run, no heap run with the patch.
- **Open decisions (user):**
  - Is the design acceptable?
  - Extract the `switch` into `processBatch(rules)` to cut the diff and complexity? Suggested, not answered.
  - `uniq(ids)`?
  - Convert results to the API shape per batch, to fix the partial memory win?
  - Relax the stale caps?

## Next session focus

The user is reviewing the design and wants to know whether perf is unduly affected across **every** `_bulk_action` action. Help with that; don't polish code ahead of sign-off.

1. **Apply the patch** on a fresh branch off `main` (see Current state). Don't commit the heap patch or `.knowledge/patches/2026-10-28.force-import-apm-txn.http_server.patch`.
2. **Support the design review.**
   - Walk the user through `route.ts` and `fetch_rules_by_query_or_ids.ts` using the in-code WARNING/INFO/TODO list.
   - Ask before acting on the open decisions. `processBatch` extraction is the likely first ask.
3. **Draft a perf test plan, then get the user's OK before running it.** Every action changes, so the plan needs a matrix of action × rule count × path.
   - Actions: enable, disable, delete, duplicate, export, edit (incl. dry run), run, fill_gaps.
   - Rule counts: e.g. 100 / 1,000 / 1,001 / 4,000 / 10,000. Edit is capped at 2,000.
   - Paths: query vs ids (ids ≤ 1000).
   - Measure:
     - wall time;
     - heap peak (heap patch, hand-merged);
     - ES request count per call;
     - margin against `RULE_MANAGEMENT_BULK_ACTION_SOCKET_TIMEOUT_MS`.
   - Compare against the `main` baseline already recorded in `2026-11-25.comment-baseline-results.md`.
   - Reuse `drafts/issues/304647/local_delete_oom.sh` and `chart_runs.py` where possible. Use cloud/ECH for clean APM traces (localhost APM mixes spans).
4. **Behaviour tests (after design sign-off only).**
   - Use the FTR + Jest list in `working-notes.md`, section 15:35.
   - Write them on `main` first so they pin current behaviour.
   - Expect the 1,001-rule enable test to fail on `main`. That's a known intended change (INFO comment).
5. Record any results in your own section of `working-notes.md` (self-contained, append above `<!-- next -->`).

## Suggested skills

- `/focused-review` (performance, concurrency, error handling): structured pass over the patch while the user reviews.
- `/qaf`: create ECH deployments (1 GB) to compare `main` vs the patch.
- `/ftr-testing`: when writing the behaviour-pinning FTR tests in `perform_bulk_action.ts` / `change_tracking.ts`.
- `/kibana-api`: local `kibana_curl` for seeding rules and calling `_bulk_action`.

## Artifacts

- Issue: https://github.com/elastic/kibana/issues/304647
- Prototype patch: `kibana-knowledge/patches/2026-11-25.304647-bulk-action-batched-fetch.patch`
- Heap tracing patch (local only, pre-batching base): `kibana-knowledge/patches/2026-11-25.304647-bulk-delete-heap-markers.patch`
- Working notes (design, tradeoffs, findings, test list): `kibana-knowledge/drafts/issues/304647/working-notes.md`
- Baseline heap results: `kibana-knowledge/drafts/issues/304647/2026-11-25.comment-baseline-results.md`, `2026-11-25.baseline-chart.png`
- Local repro: `kibana-knowledge/drafts/issues/304647/local_delete_oom.sh`, `chart_runs.py`, `runs/`, `2026-11-25.local-investigation.md`
- Earlier handoff: `kibana-knowledge/handoff/handoff-2026-11-25-0951-bulk-delete-oom.md`
- Task manager note: `~/taskmanager/inbox/2026-11-25-304647-bulk-delete-oom-batching.md`
