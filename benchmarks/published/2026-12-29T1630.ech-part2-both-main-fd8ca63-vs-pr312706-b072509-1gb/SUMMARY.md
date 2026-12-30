## Rule bulk actions on 1 GB ECH, 5,000 to 10,000 rules: `main` vs PR #312706, 16:31 run

Setup: two Elastic Cloud Hosted deployments in `gcp-us-west2`, each with a 1 GB Kibana (V8 heap limit 824 MB) on the same plan, and Elasticsearch `9.7.0-SNAPSHOT` build `5a9caa1` on both.

| Stack | Deployment | Kibana build |
|---|---|---|
| `main` | `main-at-fd8ca63` | [`fd8ca636e8fa`](https://github.com/elastic/kibana/commit/fd8ca636e8fafd784947a3bf1a6ec43b57a1f41d) |
| PR | `sdesalas.pr.312706.bulk-batch` | [PR #312706](https://github.com/elastic/kibana/pull/312706) @ [`b072509d254d`](https://github.com/elastic/kibana/commit/b072509d254d5b02cb727edcc36bdde2ef5c4bd7) |

The PR is rebased onto exactly `fd8ca63`, so the two stacks differ only by its three commits:

1. Resolve the matching rule ids first, then fetch and process rules 1,000 at a time.
2. Stream the JSON response instead of building it as one string (approach B in the [response memory report](https://github.com/sdesalas/kibana-knowledge/blob/main/reports/2026-12-24.304647-bulk-delete-response-memory.md)).
3. If a batch throws, stop: report that batch's rules and every remaining id as errors, and keep the earlier batches in a partial-failure response.

This run is Part 2 of a [variant of the bulk action batching bench guide](https://github.com/sdesalas/kibana-knowledge/blob/main/guides/bulk_action_batching_bench.main_at_large_sizes.md) only (the large sizes), with `main` sent the same requests as the PR, in parallel. Part 1 (like-for-like at 2,500 rules) wasn't repeated. Each step is one `POST /api/detection_engine/rules/_bulk_action` with an empty KQL `query`, so it selects every rule. Rules are custom rules, imported disabled in parts of 2,500 with unique `rule_id`s; each level (5,000, 7,500, 10,000) starts from an empty stack and imports the parts it needs. Before each level, `main` is cleared by deleting 500 rules per call, which it survives. Steps are 30 s apart, with a 30 s pause after every import, and no step starts until both Kibanas answer `/api/status` with 200. Run window: 2026-12-29 16:33–17:06 UTC.

Memory comes from Kibana's Elastic APM agent (`elastic.apm.metricsInterval: 500ms`), read from the monitoring cluster:

- **Start**: median heap in the 10 s before the step
- **Peak**: highest heap during the step (up to 2 s after the response)
- **After**: lowest heap 15–28 s after the step. ECH has no forced GC, so this is "what's left once GC has had a chance", not reachable heap
- **RSS**: highest resident set size during the step

Time is the client's wall time for the request. Restarts come from a `/api/status` poll every ~5 s (pid and uptime).

### TL/DR

**`main` didn't complete a single step.** It rejected enable and edit up front with a 400 (over its 1,000 and 2,000 caps). It ran out of memory and restarted on every delete (5,000, 7,500, 10,000) and on the 5,000 disable. At 7,500 and 10,000, Elasticsearch rejected `main`'s disable outright: one query with every rule id has too many clauses. Each delete that restarted `main` had already deleted every rule, but the caller got a 502.

**The PR returned 200 on 12 of 13 steps.** It ran out of memory once, on the 10,000-rule enable (L10-1), and passed the rest, including every delete. Peak heap was 712–771 MB. The 771 MB on the 10,000-rule delete is 94% of the 824 MB limit, the highest seen in this bench so far. Every restart on either stack happened with heap at least 79 MB under the limit: Kibana ran out of memory on RSS.

### Results per stack

#### `main` @ `fd8ca63`

| # | Step | Rules | HTTP | Time (s) | Start (MB) | Peak (MB) | Δ Peak | After (MB) | Δ After | RSS peak (MB) |
|---|------|------:|---|------:|------:|------:|------:|------:|------:|------:|
| L5-1 | [enable](https://github.com/elastic/kibana/blob/fd8ca636e8fafd784947a3bf1a6ec43b57a1f41d/x-pack/solutions/security/plugins/security_solution/server/lib/detection_engine/rule_management/api/rules/bulk_actions/route.ts#L304-L316) all | 5,000 | 400, over cap | 2.6 | 430 | 678 | +248 | 434 | +4 | 920 |
| L5-2 | [disable](https://github.com/elastic/kibana/blob/fd8ca636e8fafd784947a3bf1a6ec43b57a1f41d/x-pack/solutions/security/plugins/security_solution/server/lib/detection_engine/rule_management/api/rules/bulk_actions/route.ts#L317-L329) all | 5,000 | **502, restarted** | 62.3 | 438 | 714 | +276 | 424 ¹ | – | 988 |
| L5-3 | [edit](https://github.com/elastic/kibana/blob/fd8ca636e8fafd784947a3bf1a6ec43b57a1f41d/x-pack/solutions/security/plugins/security_solution/server/lib/detection_engine/rule_management/api/rules/bulk_actions/route.ts#L472-L521) `add_tags` | 5,000 | 400, over cap | 1.6 | 425 | 499 | +74 | 427 | +2 | 815 |
| L5-4 | [delete](https://github.com/elastic/kibana/blob/fd8ca636e8fafd784947a3bf1a6ec43b57a1f41d/x-pack/solutions/security/plugins/security_solution/server/lib/detection_engine/rule_management/api/rules/bulk_actions/route.ts#L330-L355) all | 5,000 | **502, restarted** | 28.0 | 430 | 729 | +299 | 422 ¹ | – | 990 |
| L7-1 | enable all | 7,500 | 400, over cap | 3.7 | 424 | 680 | +256 | 432 | +8 | 950 |
| L7-2 | disable all | 7,500 | **400, too many clauses** | 3.7 | 439 | 676 | +238 | 441 | +2 | 970 |
| L7-3 | edit `add_tags` | 7,500 | 400, over cap | 1.2 | 423 | 507 | +85 | 441 | +19 | 810 |
| L7-4 | delete all | 7,500 | **502, restarted** | 41.6 | 444 | 731 | +287 | 416 ¹ | – | 1,021 |
| L10-1 | enable all | 10,000 | 400, over cap | 5.2 | 423 | 567 | +143 | 439 | +16 | 829 |
| L10-2 | disable all | 10,000 | **400, too many clauses** | 5.1 | 444 | 654 | +210 | 420 | −24 | 905 |
| L10-3 | edit dry run `add_tags` | 10,000 | 400, over cap | 1.6 | 423 | 504 | +80 | 423 | −1 | 804 |
| L10-4 | edit `add_tags` | 10,000 | 400, over cap | 1.6 | 428 | 534 | +106 | 446 | +17 | 804 |
| L10-5 | delete all | 10,000 | **502, restarted** | 55.5 | 421 | 745 | +325 | 425 ¹ | – | 1,018 |

¹ After a restart, "after" is a fresh Kibana process, so there's no Δ.

#### PR @ `b072509`

| # | Step | Rules | HTTP | Time (s) | Start (MB) | Peak (MB) | Δ Peak | After (MB) | Δ After | RSS peak (MB) |
|---|------|------:|---|------:|------:|------:|------:|------:|------:|------:|
| L5-1 | [enable](https://github.com/elastic/kibana/blob/b072509d254d5b02cb727edcc36bdde2ef5c4bd7/x-pack/solutions/security/plugins/security_solution/server/lib/detection_engine/rule_management/api/rules/bulk_actions/route.ts#L333-L344) all | 5,000 | 200 | 51.8 | 607 | 735 | +127 | 524 | −83 | 1,045 |
| L5-2 | [disable](https://github.com/elastic/kibana/blob/b072509d254d5b02cb727edcc36bdde2ef5c4bd7/x-pack/solutions/security/plugins/security_solution/server/lib/detection_engine/rule_management/api/rules/bulk_actions/route.ts#L345-L356) all | 5,000 | 200 | 67.0 | 593 | 731 | +138 | 662 | +68 | 1,054 |
| L5-3 | [edit](https://github.com/elastic/kibana/blob/b072509d254d5b02cb727edcc36bdde2ef5c4bd7/x-pack/solutions/security/plugins/security_solution/server/lib/detection_engine/rule_management/api/rules/bulk_actions/route.ts#L471-L516) `add_tags` | 5,000 | 200 | 63.9 | 668 | 713 | +46 | 619 | −49 | 1,026 |
| L5-4 | [delete](https://github.com/elastic/kibana/blob/b072509d254d5b02cb727edcc36bdde2ef5c4bd7/x-pack/solutions/security/plugins/security_solution/server/lib/detection_engine/rule_management/api/rules/bulk_actions/route.ts#L357-L374) all | 5,000 | 200 | 51.7 | 623 | 712 | +90 | 645 | +23 | 1,016 |
| L7-1 | enable all | 7,500 | 200 | 78.4 | 610 | 740 | +130 | 539 | −71 | 1,070 |
| L7-2 | disable all | 7,500 | 200 | 105.6 | 603 | 726 | +124 | 646 | +44 | 1,071 |
| L7-3 | edit `add_tags` | 7,500 | 200 | 97.1 | 654 | 719 | +65 | 602 | −52 | 1,053 |
| L7-4 | delete all | 7,500 | 200 | 79.6 | 607 | 736 | +129 | 632 | +25 | 1,071 |
| L10-1 | enable all | 10,000 | **502, restarted** | 89.1 | 523 | 738 | +215 | 420 ¹ | – | **1,070** |
| L10-2 | disable all ² | 10,000 | 200 | 132.5 | 546 | 713 | +168 | 529 | −17 | 1,027 |
| L10-3 | [edit dry run](https://github.com/elastic/kibana/blob/b072509d254d5b02cb727edcc36bdde2ef5c4bd7/x-pack/solutions/security/plugins/security_solution/server/lib/detection_engine/rule_management/api/rules/bulk_actions/route.ts#L472-L477) `add_tags` | 10,000 | 200 | 12.7 | 538 | 745 | +207 | 532 | −6 | 1,025 |
| L10-4 | edit `add_tags` | 10,000 | 200 | 129.0 | 538 | 754 | +216 | 531 | −7 | 1,055 |
| L10-5 | delete all | 10,000 | 200 | 106.8 | 534 | **771** | +236 | 532 | −2 | 1,041 |

¹ Fresh process after the restart.
² Started 13 s after the PR came back from the L10-1 restart. The rules L10-1 enabled before the restart (how many isn't known) were running in the background.

### Side by side

| # | Step | Rules | `main` | PR | Time `main` → PR (s) | Peak `main` → PR (MB) | RSS peak `main` → PR (MB) |
|---|------|------:|---|---|---|---|---|
| L5-1 | enable all | 5,000 | 400, over cap | ✅ 200 | 2.6 → 51.8 | 678 → 735 | 920 → 1,045 |
| L5-2 | disable all | 5,000 | **💥 restarted** | ✅ 200 | 62.3 → 67.0 | 714 → 731 | 988 → 1,054 |
| L5-3 | edit `add_tags` | 5,000 | 400, over cap | ✅ 200 | 1.6 → 63.9 | 499 → 713 | 815 → 1,026 |
| L5-4 | delete all | 5,000 | **💥 restarted** | ✅ 200 | 28.0 → 51.7 | 729 → 712 | 990 → 1,016 |
| L7-1 | enable all | 7,500 | 400, over cap | ✅ 200 | 3.7 → 78.4 | 680 → 740 | 950 → 1,070 |
| L7-2 | disable all | 7,500 | 400, too many clauses | ✅ 200 | 3.7 → 105.6 | 676 → 726 | 970 → 1,071 |
| L7-3 | edit `add_tags` | 7,500 | 400, over cap | ✅ 200 | 1.2 → 97.1 | 507 → 719 | 810 → 1,053 |
| L7-4 | delete all | 7,500 | **💥 restarted** | ✅ 200 | 41.6 → 79.6 | 731 → 736 | 1,021 → 1,071 |
| L10-1 | enable all | 10,000 | 400, over cap | **💥 restarted** | 5.2 → 89.1 | 567 → 738 | 829 → 1,070 |
| L10-2 | disable all | 10,000 | 400, too many clauses | ✅ 200 | 5.1 → 132.5 | 654 → 713 | 905 → 1,027 |
| L10-3 | edit dry run | 10,000 | 400, over cap | ✅ 200 | 1.6 → 12.7 | 504 → 745 | 804 → 1,025 |
| L10-4 | edit `add_tags` | 10,000 | 400, over cap | ✅ 200 | 1.6 → 129.0 | 534 → 754 | 804 → 1,055 |
| L10-5 | delete all | 10,000 | **💥 restarted** | ✅ 200 | 55.5 → 106.8 | 745 → 771 | 1,018 → 1,041 |

`main`'s times are how long it took to refuse or to go down, not to do the work.

![Part 2 heap and RSS](./heap_part2.png)

### Notes

**Restarts.** From the `/api/status` polls:

| Step | Stack | Went down | Back (uptime reset) | Heap / RSS peak before (MB) |
|---|---|---|---|---|
| L5-2 disable 5,000 | `main` | 16:36:00, ~59 s in | 16:36:32 | 714 / 988 |
| L5-4 delete 5,000 | `main` | 16:39:03, ~29 s in | 16:39:34 | 729 / 990 |
| L7-4 delete 7,500 | `main` | 16:50:17, ~42 s in | 16:50:44 | 731 / 1,021 |
| L10-1 enable 10,000 | PR | 16:56:48, ~89 s in | 16:57:13 | 738 / 1,070 |
| L10-5 delete 10,000 | `main` | 17:05:04, ~61 s in | 17:05:30 | 745 / 1,018 |

Every restart had heap 79–110 MB under the 824 MB limit. Kibana ran out of memory. Each stack was back within ~30 s, before the next step, so no step started against a Kibana that was down. APM samples thin out in the seconds before a restart, so the real RSS peaks are likely higher than the ones sampled.

**`main`'s deletes did the work, then died.** After each delete that restarted `main`, the next clear-out found 0 rules: all 5,000, 7,500 and 10,000 had been deleted. `main` deletes in chunks of 1,000 but holds every fetched and deleted rule until it builds the response, and it ran out of memory there. The caller got a 502 for a delete that had in fact succeeded.

**`main`'s 400s aren't all free.** Edit checks the rule count first and refuses in under 2 s. Enable loads every matched rule before alerting rejects more than 1,000 ids, so heap rose 143–256 MB within 2.6–5.2 s. Disable at 7,500 and 10,000 also loads every rule, then fails in Elasticsearch: `Query contains too many nested clauses; maxClauseCount is set to 13056` (from `main`'s APM errors, 16:44:54). At 5,000 the query fits and `main` runs out of memory instead.

**The PR's restart.** L10-1 (enable 10,000) went down 89 s in, with RSS at 1,070 MB. The same step passed in each earlier run of this bench ([12:13](https://github.com/sdesalas/kibana-knowledge/blob/main/benchmarks/published/2026-12-29T1213.ech-all-actions-gaps100-main-fd8ca63-vs-pr312706-b072509-1gb/SUMMARY.md), [12:54](https://github.com/sdesalas/kibana-knowledge/blob/main/benchmarks/published/2026-12-29T1254.ech-all-actions-gaps100-main-fd8ca63-vs-pr312706-b072509-1gb/SUMMARY.md), [13:37](https://github.com/sdesalas/kibana-knowledge/blob/main/benchmarks/published/2026-12-29T1337.ech-all-actions-gaps100-main-fd8ca63-vs-pr312706-b072509-1gb/SUMMARY.md)), and the 12:13 run instead restarted on the 7,500 enable. In this run the PR survived RSS of 1,070–1,071 MB on L7-1, L7-2 and L7-4. Enable is the action closest to the limit, and whether it tips over varies from run to run.

**PR heap.** Peak heap stays flat as size grows: 712–740 MB at 5,000 and 7,500, 713–771 MB at 10,000. L10-5 (delete 10,000) peaked at 771 MB, 94% of the limit, within the guide's 10% red-flag margin. The PR idled higher than `main` between steps: start heap 523–668 MB against `main`'s 421–444. ECH has no forced GC, so this can't tell garbage from retained memory. "After" is flat within each stretch (602–662 MB up to L7-4, 529–532 MB after the L10-1 restart), so nothing builds up from one step to the next.

**PR time** grows with size: ~10–14 s per 1,000 rules. Every step that completed is within 8 s of the 12:54 run's time (most within 4 s).

Raw files in the run folder: `apm_steps.tsv`, `apm_heap.tsv`, `steps.tsv`, `windows.tsv`, `logs/`.

### Takeaways

1. **`main` can't do any of these.** Each of the 13 steps either refused up front (enable, edit and dry run over the cap, disable over Elasticsearch's clause limit) or ran out of memory (disable at 5,000, every delete).
2. **On `main`, a large delete succeeds and then reports failure.** Every rule was gone, but the caller got a 502. A user would retry and find nothing to delete.
3. **The PR passes 12 of 13 steps at up to 10,000 rules**, including every delete, disable and edit. The one failure was the 10,000-rule enable.
4. **Enable is the PR's weak spot.** At 7,500+ rules, its RSS sits at ~1,070 MB, right where Kibana restarts. It has now tipped over in two of four runs, on different sizes.
5. **PR peak heap is flat but high:** 712–771 MB, and 771 MB on the 10,000 delete, 94% of the limit. On 1 GB, though, RSS runs out first.
