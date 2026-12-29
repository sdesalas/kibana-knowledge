## Rule bulk actions on 1 GB ECH: `main` vs PR #312706 (batching, streamed response, stop on failed batch), 13:38 run

Setup: two Elastic Cloud Hosted deployments in `gcp-us-west2`, each with a 1 GB Kibana (V8 heap limit 824 MB) on the same plan, and Elasticsearch `9.7.0-SNAPSHOT` build `5a9caa1` on both.

| Stack | Deployment | Kibana build |
|---|---|---|
| `main` | `main-at-fd8ca63` | [`fd8ca636e8fa`](https://github.com/elastic/kibana/commit/fd8ca636e8fafd784947a3bf1a6ec43b57a1f41d) |
| PR | `sdesalas.pr.312706.bulk-batch` | [PR #312706](https://github.com/elastic/kibana/pull/312706) @ [`b072509d254d`](https://github.com/elastic/kibana/commit/b072509d254d5b02cb727edcc36bdde2ef5c4bd7) |

The PR is rebased onto exactly `fd8ca63`, so the two stacks differ only by its three commits:

1. Resolve the matching rule ids first, then fetch and process rules 1,000 at a time.
2. Stream the JSON response instead of building it as one string (approach B in the [response memory report](https://github.com/sdesalas/kibana-knowledge/blob/main/reports/2026-12-24.304647-bulk-delete-response-memory.md)).
3. If a batch throws, stop: report that batch's rules and every remaining id as errors, and keep the earlier batches in a partial-failure response.

Each step is one `POST /api/detection_engine/rules/_bulk_action` that selects rules with a KQL `query`. Rules are custom rules, imported disabled in parts of 2,500 with unique `rule_id`s. Steps are 30 s apart, with a 60 s pause after `fill_gaps` and a 30 s pause after every import. Run window: 2026-12-29 13:39–14:29 UTC, following the [bulk action batching bench guide](https://github.com/sdesalas/kibana-knowledge/blob/main/guides/bulk_action_batching_bench.md).

Memory comes from Kibana's Elastic APM agent (`elastic.apm.metricsInterval: 500ms`), read from the monitoring cluster:

- **Start**: median heap in the 10 s before the step
- **Peak**: highest heap during the step (up to 2 s after the response)
- **After**: lowest heap 15–28 s after the step. ECH has no forced GC, so this is "what's left once GC has had a chance", not reachable heap
- **RSS**: highest resident set size during the step

Time is the client's wall time for the request. Restarts come from a `/api/status` poll every ~5 s (pid and uptime). Before the run, `main` idled at 471 MB heap / 799 MB RSS, and the PR at 548 / 876 MB.

### TL/DR

**`main` restarted on P6, a bulk delete of 2,500 never-enabled rules**, 15 s into the request, with heap at 669 MB and RSS at 1,039–1,056 MB in the last APM samples. Every other Part 1 step passed on both stacks. On P1–P5 the PR matched `main` on time (within 0.8 s) and peaked 11–39 MB higher on heap; it started the run 77 MB higher.

**The PR passed every step, with no restart.** But the 10,000-rule steps took up to 2.9 times as long as in the earlier runs today (L10-2, disable 10,000, took 389.6 s). APM shows Elasticsearch calls 3–5 times slower during that stretch, for the bulk request and for background rule runs alike, so the slowdown came from Elasticsearch, not from Kibana's memory. Peak heap stayed between 667 and 751 MB on every PR step, at most 91% of the 824 MB limit.

### Part 1 — like-for-like at 2,500 rules (both stacks)

2,500 is below the ~4,000 rules where a delete takes `main` out of heap, so both stacks can be compared. Every step stays within `main`'s caps (1,000 for enable and disable, 2,000 for edit, and the UI's 100 for `fill_gaps`), and both stacks act on rules in the same state.

Part 1 imports 2,500 disabled rules. The first 100 are tagged `sub-100`, the first 1,000 `sub-1k` and the first 2,000 `sub-2k`. Before P2, three unfilled 15-minute gaps are written to the event log for each `sub-100` rule. P5 deletes a mix: 1,000 rules that were enabled and then disabled, so they have API keys and tasks (100 of them also have backfills), and 1,500 that never ran. P6 re-imports the same 2,500 rules fresh and deletes them again, so P5 minus P6 is what rule state costs on delete.

#### `main` @ `fd8ca63`

| # | Step | Rules | HTTP | Time (s) | Start (MB) | Peak (MB) | Δ Peak | After (MB) | Δ After | RSS peak (MB) |
|---|------|------:|---|------:|------:|------:|------:|------:|------:|------:|
| P1 | [enable](https://github.com/elastic/kibana/blob/fd8ca636e8fafd784947a3bf1a6ec43b57a1f41d/x-pack/solutions/security/plugins/security_solution/server/lib/detection_engine/rule_management/api/rules/bulk_actions/route.ts#L304-L316) `tags:sub-1k` | 1,000 | 200 | 11.6 | 472 | 655 | +183 | 485 | +12 | 955 |
| P2 | [fill_gaps](https://github.com/elastic/kibana/blob/fd8ca636e8fafd784947a3bf1a6ec43b57a1f41d/x-pack/solutions/security/plugins/security_solution/server/lib/detection_engine/rule_management/api/rules/bulk_actions/route.ts#L536-L562) `tags:sub-100` | 100 | 200 | 11.5 | 603 | 630 | +28 | 487 | −116 | 916 |
| P3 | [disable](https://github.com/elastic/kibana/blob/fd8ca636e8fafd784947a3bf1a6ec43b57a1f41d/x-pack/solutions/security/plugins/security_solution/server/lib/detection_engine/rule_management/api/rules/bulk_actions/route.ts#L317-L329) `tags:sub-1k` | 1,000 | 200 | 14.2 | 512 | 667 | +155 | 478 | −34 | 993 |
| P4 | [edit](https://github.com/elastic/kibana/blob/fd8ca636e8fafd784947a3bf1a6ec43b57a1f41d/x-pack/solutions/security/plugins/security_solution/server/lib/detection_engine/rule_management/api/rules/bulk_actions/route.ts#L472-L521) `add_tags` `tags:sub-2k` | 2,000 | 200 | 23.6 | 482 | 684 | +202 | 477 | −5 | 1,009 |
| P5 | [delete](https://github.com/elastic/kibana/blob/fd8ca636e8fafd784947a3bf1a6ec43b57a1f41d/x-pack/solutions/security/plugins/security_solution/server/lib/detection_engine/rule_management/api/rules/bulk_actions/route.ts#L330-L355) all, mixed state | 2,500 | 200 | 21.0 | 481 | 697 | +216 | 479 | −2 | 1,046 |
| P6 | delete all, never enabled | 2,500 | **502, restarted** | 14.6 | 481 | 687 | +206 | – | – | **1,056** |

#### PR @ `b072509`

| # | Step | Rules | HTTP | Time (s) | Start (MB) | Peak (MB) | Δ Peak | After (MB) | Δ After | RSS peak (MB) |
|---|------|------:|---|------:|------:|------:|------:|------:|------:|------:|
| P1 | [enable](https://github.com/elastic/kibana/blob/b072509d254d5b02cb727edcc36bdde2ef5c4bd7/x-pack/solutions/security/plugins/security_solution/server/lib/detection_engine/rule_management/api/rules/bulk_actions/route.ts#L333-L344) `tags:sub-1k` | 1,000 | 200 | 11.4 | 577 | 671 | +95 | 515 | −62 | 1,013 |
| P2 | [fill_gaps](https://github.com/elastic/kibana/blob/b072509d254d5b02cb727edcc36bdde2ef5c4bd7/x-pack/solutions/security/plugins/security_solution/server/lib/detection_engine/rule_management/api/rules/bulk_actions/route.ts#L532-L559) `tags:sub-100` | 100 | 200 | 12.2 | 539 | 667 | +128 | 521 | −18 | 966 |
| P3 | [disable](https://github.com/elastic/kibana/blob/b072509d254d5b02cb727edcc36bdde2ef5c4bd7/x-pack/solutions/security/plugins/security_solution/server/lib/detection_engine/rule_management/api/rules/bulk_actions/route.ts#L345-L356) `tags:sub-1k` | 1,000 | 200 | 14.7 | 529 | 706 | +177 | 515 | −14 | 1,022 |
| P4 | [edit](https://github.com/elastic/kibana/blob/b072509d254d5b02cb727edcc36bdde2ef5c4bd7/x-pack/solutions/security/plugins/security_solution/server/lib/detection_engine/rule_management/api/rules/bulk_actions/route.ts#L471-L516) `add_tags` `tags:sub-2k` | 2,000 | 200 | 23.2 | 546 | 695 | +149 | 511 | −35 | 1,041 |
| P5 | [delete](https://github.com/elastic/kibana/blob/b072509d254d5b02cb727edcc36bdde2ef5c4bd7/x-pack/solutions/security/plugins/security_solution/server/lib/detection_engine/rule_management/api/rules/bulk_actions/route.ts#L357-L374) all, mixed state | 2,500 | 200 | 21.8 | 514 | 708 | +193 | 512 | −2 | 1,004 |
| P6 | delete all, never enabled | 2,500 | 200 | 21.2 | 513 | 730 | +217 | 512 | −1 | 1,041 |

#### Side by side

| # | Step | Rules | Time `main` → PR (s) | Peak `main` → PR (MB) | RSS peak `main` → PR (MB) |
|---|------|------:|---|---|---|
| P1 | enable | 1,000 | 11.6 → 11.4 | 655 → 671 | 955 → 1,013 |
| P2 | fill_gaps | 100 | 11.5 → 12.2 | 630 → 667 | 916 → 966 |
| P3 | disable | 1,000 | 14.2 → 14.7 | 667 → 706 | 993 → 1,022 |
| P4 | edit | 2,000 | 23.6 → 23.2 | 684 → 695 | 1,009 → 1,041 |
| P5 | delete, mixed state | 2,500 | 21.0 → 21.8 | 697 → 708 | 1,046 → 1,004 |
| P6 | delete, never enabled | 2,500 | **502** → 21.2 | 687 → 730 | **1,056** → 1,041 |

Times on P1–P5 are within 0.8 s. The PR's peak heap is 11–39 MB higher on P1–P5, in line with its higher idle heap before the run (548 vs 471 MB). Its RSS is higher on P1–P4 and lower on P5.

**P6 on `main`.** The re-import before P6 passed on both stacks. P6 started at 13:45:17. The `/api/status` poll showed RSS at 844 MB just before the step, then 985, 1,032 and 1,038 MB. In APM, RSS reached 1,056 MB at 13:45:29, and the last sample before the restart was at 13:45:31 (heap 669 MB, RSS 1,039 MB). The request failed with a 502 ("backend closed connection") after 14.6 s. `/api/status` returned 503 from 13:45:36 and was back at 13:46:03 with uptime reset to 26 s. Heap was 137 MB under the V8 limit at its highest. Kibana ran out of memory.

**Rule state on delete.** P5 − P6 is 0.6 s on the PR (21.8 − 21.2). There's no figure for `main` this run.

![Part 1 heap and RSS](./heap_part1.png)

### Part 2 — limits (PR only)

`main` is left out: a delete at these sizes takes it out of heap. Each level imports the parts it needs, then runs enable, disable (30 s after the enable finishes), edit with a new tag, and delete, which clears the rules for the next level.

| # | Step | Rules | HTTP | Time (s) | Start (MB) | Peak (MB) | Δ Peak | After (MB) | Δ After | RSS peak (MB) |
|---|------|------:|---|------:|------:|------:|------:|------:|------:|------:|
| L5-1 | [enable](https://github.com/elastic/kibana/blob/b072509d254d5b02cb727edcc36bdde2ef5c4bd7/x-pack/solutions/security/plugins/security_solution/server/lib/detection_engine/rule_management/api/rules/bulk_actions/route.ts#L333-L344) all | 5,000 | 200 | 51.8 | 514 | 725 | +211 | 519 | +5 | 1,017 |
| L5-2 | [disable](https://github.com/elastic/kibana/blob/b072509d254d5b02cb727edcc36bdde2ef5c4bd7/x-pack/solutions/security/plugins/security_solution/server/lib/detection_engine/rule_management/api/rules/bulk_actions/route.ts#L345-L356) all | 5,000 | 200 | 63.6 | 582 | 709 | +127 | 512 | −70 | 1,002 |
| L5-3 | [edit](https://github.com/elastic/kibana/blob/b072509d254d5b02cb727edcc36bdde2ef5c4bd7/x-pack/solutions/security/plugins/security_solution/server/lib/detection_engine/rule_management/api/rules/bulk_actions/route.ts#L471-L516) `add_tags` | 5,000 | 200 | 64.2 | 521 | 714 | +193 | 520 | −1 | 996 |
| L5-4 | [delete](https://github.com/elastic/kibana/blob/b072509d254d5b02cb727edcc36bdde2ef5c4bd7/x-pack/solutions/security/plugins/security_solution/server/lib/detection_engine/rule_management/api/rules/bulk_actions/route.ts#L357-L374) all | 5,000 | 200 | 52.7 | 542 | 726 | +184 | 517 | −25 | 1,003 |
| L7-1 | enable all | 7,500 | 200 | 85.0 | 597 | 737 | +141 | 536 | −60 | 1,043 |
| L7-2 | disable all | 7,500 | 200 | 100.6 | 588 | 731 | +143 | 515 | −73 | 1,022 |
| L7-3 | edit `add_tags` | 7,500 | 200 | 103.0 | 522 | **751** | +229 | 516 | −6 | 1,039 |
| L7-4 | delete all | 7,500 | 200 | 77.0 | 519 | **751** | +232 | 514 | −4 | 1,041 |
| L10-1 | enable all | 10,000 | 200 | **172.6** ¹ | 514 | 729 | +215 | 525 | +11 | 1,042 |
| L10-2 | disable all | 10,000 | 200 | **389.6** ¹ | 556 | 738 | +183 | 520 | −36 | **1,053** |
| L10-3 | [edit dry run](https://github.com/elastic/kibana/blob/b072509d254d5b02cb727edcc36bdde2ef5c4bd7/x-pack/solutions/security/plugins/security_solution/server/lib/detection_engine/rule_management/api/rules/bulk_actions/route.ts#L472-L477) `add_tags` | 10,000 | 200 | **20.9** ¹ | 542 | 681 | +139 | 516 | −26 | 1,039 |
| L10-4 | edit `add_tags` | 10,000 | 200 | **260.3** ¹ | 535 | 749 | +215 | 515 | −20 | 1,038 |
| L10-5 | delete all | 10,000 | 200 | **256.3** ¹ | 547 | 749 | +202 | 666 ² | +119 | 1,039 |

¹ Elasticsearch was slow during these steps; see below.
² L10-5 is the last step. "After" is still read 15–28 s later, but nothing follows to make the GC run, so this one isn't comparable.

**Slow 10,000-rule steps.** L5 and L7 took about as long as in the earlier runs today, but every L10 step took 1.5–2.9 times as long (L10-2: 389.6 s against 135.4 and 134.1 s). Kibana didn't restart, and heap and RSS stayed in the same range as before. APM traces for L10-2 point at Elasticsearch:

| L10-2 (disable 10,000) | 12:55 run | This run |
|---|---:|---:|
| Request time (s) | 134.1 | 389.6 |
| Elasticsearch spans in the request | 786 | 795 |
| Their total time (s) | 77.8 | 376.3 |
| Their p50 / p95 (ms) | 38 / 387 | 111 / 1,999 |
| Background rule runs during the step | 1,216 in 135 s | 1,401 in 391 s |
| Their total time (s) | 608 | 1,935 |
| Task-manager polling, total time (s) | 25 | 297 |

The request made the same Elasticsearch calls, but each took ~3–5 times as long, and every other workload on the same Kibana slowed by a similar factor. The PR deployment's Elasticsearch is a single node; right after L10-2 it was `yellow` (expected with one node) at 58% CPU. What slowed it down (CPU throttling, merges, or the 10,000 enabled rules writing alerts and event logs) wasn't established.

#### By action and size (PR)

Time (s), with peak heap (MB) in brackets. The 2,500 column is the PR's Part 1 delete of never-enabled rules (P6); Part 1 runs enable, disable and edit within `main`'s caps, so those have no 2,500 point.

| Action | 2,500 | 5,000 | 7,500 | 10,000 ¹ |
|---|---:|---:|---:|---:|
| enable | – | 51.8 (725) | 85.0 (737) | 172.6 (729) |
| disable | – | 63.6 (709) | 100.6 (731) | 389.6 (738) |
| edit | – | 64.2 (714) | 103.0 (751) | 260.3 (749) |
| delete | 21.2 (730) | 52.7 (726) | 77.0 (751) | 256.3 (749) |

![Part 2 heap and RSS](./heap_part2.png)

### Compared with the 12:13 and 12:55 runs

Same bench, same deployments and builds, run back to back.

| | 12:13 run | 12:55 run | This run (13:38) |
|---|---|---|---|
| `main`: Part 1 | ❌ P4 (edit 2,000) restarted | ✅ all 200 ¹ | ❌ P6 (delete 2,500) restarted |
| `main`: restart outside a step | – | ❌ re-import before P6 | – |
| PR: Part 1 | ✅ all 200 | ✅ all 200 | ✅ all 200 |
| PR: Part 2 | ❌ L7-1 (enable 7,500) restarted | ✅ all 200 | ✅ all 200 (L10 slow) |
| Part 1 P1–P5: largest time gap, `main` vs PR (both passed) | 1.0 s | 2.5 s | 0.8 s |
| PR 10K enable / disable / edit / delete (s) | 107.5 / 135.4 / 133.9 / 106.8 | 114.3 / 134.1 / 133.0 / 102.3 | 172.6 / 389.6 / 260.3 / 256.3 |
| PR highest peak heap (MB, limit 824) | 749 | 751 | 751 |
| `main` highest peak heap in Part 1 (MB) | 694 | 707 | 697 |

¹ `main`'s P6 ran on only 1,800 rules, 2 s after the restart during the re-import.

### Notes

- **Δ Peak and Δ After** are relative to Start. Start isn't always a quiet baseline: disable runs 30 s after enable, while the rules that just ran are still being collected, so it starts higher (L5-2 at 582 MB, L7-2 at 588, L10-2 at 556). `main`'s P2 starts at 603 MB, inflated by the gap seeding just before it. Compare **Peak** and **After** across steps rather than the deltas alone.
- **After** settles at 477–487 MB after every `main` step from P1 to P5, and at 511–536 MB after every PR step except the last. Nothing builds up from one request to the next.
- **Time at 5,000 and 7,500 rules** grows at about 10–13 s per 1,000 rules, as in the earlier runs. The 10,000-rule times in this run reflect the slow Elasticsearch, not the PR's scaling.
- **RSS doesn't predict a restart on its own.** `main` restarted on P6 with RSS at 1,039–1,056 MB, but it passed P5 at 1,046 MB, and the PR passed L10-2 at 1,053 MB. As in the earlier runs, APM has a gap of several seconds right before the restart, so the real peak is likely higher than what was sampled.
- **No socket timeouts**: steps of up to 390 s all returned 200.
- Raw data: `apm_steps.tsv` and `apm_heap.tsv` (APM), `steps.tsv` and `heap.tsv` (`/api/status`), `windows.tsv` (UTC step times), `timings.tsv`, and `logs/` per step and per import. Charts come from `plot_heap.py`. The Elasticsearch span figures come from the `traces-apm*` data on the same monitoring cluster.

### Takeaways

1. **`main` restarted in each of the three runs, at a different point each time**: the 2,000-rule edit (12:13), the 2,500-rule re-import (12:55) and the 2,500-rule delete of never-enabled rules (this run). Each time heap was ~140 MB under the limit and RSS was near or past 1,000 MB.
2. **The PR passed every Part 1 step in all three runs**, at the same speed as `main` (within 0.8 s here) and with peak heap 11–39 MB higher, in line with a higher starting heap.
3. **The PR passed every Part 2 step in this run**, including all five 10,000-rule steps, though Elasticsearch made them slow. In the three runs, its one failure was a 7,500-rule enable (12:13).
4. **Peak heap stays flat as the rule count grows.** 667–751 MB on every PR step from 100 to 10,000 rules, at most 91% of the 824 MB limit, in all three runs.
5. **Nothing is retained.** Heap drops back to ~510–535 MB after every PR request, at every size.
6. **On 1 GB, RSS is the tight margin, not heap.** Every restart across the three runs happened with heap to spare and RSS around 1,000–1,066 MB, but steps at the same RSS also passed. Each restart was an OOM.
7. **Elasticsearch speed matters at 10,000 rules.** With Elasticsearch calls 3–5 times slower, the PR's 10,000-rule steps took up to 390 s but still returned 200, with the same heap profile.
8. **Rule state costs 0.6 s on delete on the PR** this run (2.2 and 4.9 s in the earlier runs), for 1,000 rules with API keys and tasks (100 with backfills). The figure moves a lot between runs, so it's within noise at this size.
