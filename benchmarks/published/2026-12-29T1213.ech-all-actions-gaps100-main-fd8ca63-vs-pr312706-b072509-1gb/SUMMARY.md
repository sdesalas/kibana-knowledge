## Rule bulk actions on 1 GB ECH: `main` vs PR #312706 (batching, streamed response, stop on failed batch), 12:13 run

Setup: two Elastic Cloud Hosted deployments in `gcp-us-west2`, each with a 1 GB Kibana (V8 heap limit 824 MB) on the same plan, and Elasticsearch `9.7.0-SNAPSHOT` build `5a9caa1` on both.

| Stack | Deployment | Kibana build |
|---|---|---|
| `main` | `main-at-fd8ca63` | [`fd8ca636e8fa`](https://github.com/elastic/kibana/commit/fd8ca636e8fafd784947a3bf1a6ec43b57a1f41d) |
| PR | `sdesalas.pr.312706.bulk-batch` | [PR #312706](https://github.com/elastic/kibana/pull/312706) @ [`b072509d254d`](https://github.com/elastic/kibana/commit/b072509d254d5b02cb727edcc36bdde2ef5c4bd7) |

The PR is rebased onto exactly `fd8ca63`, so the two stacks differ only by its three commits:

1. Resolve the matching rule ids first, then fetch and process rules 1,000 at a time.
2. Stream the JSON response instead of building it as one string (approach B in the [response memory report](https://github.com/sdesalas/kibana-knowledge/blob/main/reports/2026-12-24.304647-bulk-delete-response-memory.md)).
3. If a batch throws, stop: report that batch's rules and every remaining id as errors, and keep the earlier batches in a partial-failure response.

Each step is one `POST /api/detection_engine/rules/_bulk_action` that selects rules with a KQL `query`. Rules are custom rules, imported disabled in parts of 2,500 with unique `rule_id`s. Steps are 30 s apart, with a 60 s pause after `fill_gaps` and a 30 s pause after every import. Run window: 2026-12-29 12:14–12:54 UTC, following the [bulk action batching bench guide](https://github.com/sdesalas/kibana-knowledge/blob/main/guides/bulk_action_batching_bench.md).

Memory comes from Kibana's Elastic APM agent (`elastic.apm.metricsInterval: 500ms`), read from the monitoring cluster:

- **Start**: median heap in the 10 s before the step
- **Peak**: highest heap during the step (up to 2 s after the response)
- **After**: lowest heap 15–28 s after the step. ECH has no forced GC, so this is "what's left once GC has had a chance", not reachable heap
- **RSS**: highest resident set size during the step

Time is the client's wall time for the request. Restarts come from a `/api/status` poll every ~5 s (pid and uptime). Before the run, `main` idled at 502 MB heap / 740 MB RSS (3 minutes after a restart), and the PR at 481 / 800 MB.

### TL/DR

**`main` restarted on P4, a bulk edit of 2,000 rules**, 22 s into the request. Its heap peaked at 681 MB in APM, but RSS reached 1,057 MB in the last `/api/status` sample before the failure. Every other Part 1 step passed on both stacks. Where both passed, the PR matched `main`: times within 1 s and peak heaps within ±36 MB.

**The PR restarted on L7-1, a bulk enable of 7,500 rules**, 55 s into the request, with heap at 683 MB and RSS at 1,060 MB just before. Every other Part 2 step returned 200, including all five 10,000-rule steps. Peak heap stayed between 632 and 749 MB on every step, at most 91% of the 824 MB limit. On both restarts heap had room to spare and RSS was past 1,050 MB.

### Part 1 — like-for-like at 2,500 rules (both stacks)

2,500 is below the ~4,000 rules where a delete takes `main` out of heap, so both stacks can be compared. Every step stays within `main`'s caps (1,000 for enable and disable, 2,000 for edit, and the UI's 100 for `fill_gaps`), and both stacks act on rules in the same state.

Part 1 imports 2,500 disabled rules. The first 100 are tagged `sub-100`, the first 1,000 `sub-1k` and the first 2,000 `sub-2k`. Before P2, three unfilled 15-minute gaps are written to the event log for each `sub-100` rule. P5 deletes a mix: 1,000 rules that were enabled and then disabled, so they have API keys and tasks (100 of them also have backfills), and 1,500 that never ran. P6 re-imports the same 2,500 rules fresh and deletes them again, so P5 minus P6 is what rule state costs on delete.

#### `main` @ `fd8ca63`

| # | Step | Rules | HTTP | Time (s) | Start (MB) | Peak (MB) | Δ Peak | After (MB) | Δ After | RSS peak (MB) |
|---|------|------:|---|------:|------:|------:|------:|------:|------:|------:|
| P1 | [enable](https://github.com/elastic/kibana/blob/fd8ca636e8fafd784947a3bf1a6ec43b57a1f41d/x-pack/solutions/security/plugins/security_solution/server/lib/detection_engine/rule_management/api/rules/bulk_actions/route.ts#L304-L316) `tags:sub-1k` | 1,000 | 200 | 12.3 | 483 | 638 | +155 | 506 | +23 | 978 |
| P2 | [fill_gaps](https://github.com/elastic/kibana/blob/fd8ca636e8fafd784947a3bf1a6ec43b57a1f41d/x-pack/solutions/security/plugins/security_solution/server/lib/detection_engine/rule_management/api/rules/bulk_actions/route.ts#L536-L562) `tags:sub-100` | 100 | 200 | 11.8 | 522 | 633 | +111 | 498 | −23 | 924 |
| P3 | [disable](https://github.com/elastic/kibana/blob/fd8ca636e8fafd784947a3bf1a6ec43b57a1f41d/x-pack/solutions/security/plugins/security_solution/server/lib/detection_engine/rule_management/api/rules/bulk_actions/route.ts#L317-L329) `tags:sub-1k` | 1,000 | 200 | 13.6 | 529 | 664 | +135 | 494 | −35 | 991 |
| P4 | [edit](https://github.com/elastic/kibana/blob/fd8ca636e8fafd784947a3bf1a6ec43b57a1f41d/x-pack/solutions/security/plugins/security_solution/server/lib/detection_engine/rule_management/api/rules/bulk_actions/route.ts#L472-L521) `add_tags` `tags:sub-2k` | 2,000 | **502, restarted** | 22.1 | 503 | 681 | +179 | – | – | **1,057** ¹ |
| P5 | [delete](https://github.com/elastic/kibana/blob/fd8ca636e8fafd784947a3bf1a6ec43b57a1f41d/x-pack/solutions/security/plugins/security_solution/server/lib/detection_engine/rule_management/api/rules/bulk_actions/route.ts#L330-L355) all, mixed state | 2,500 | 200 ² | 21.9 | 444 | 651 | +207 | 482 | +38 | 966 |
| P6 | delete all, never enabled | 2,500 | 200 | 20.6 | 486 | 694 | +208 | 485 | −1 | 982 |

¹ From the `/api/status` poll at 12:18:08. APM has no samples between 12:18:01 (heap 667 MB, RSS 921 MB) and the restart, so its own RSS peak for the step is 937 MB.
² P5 started 11 s after `main` came back from the P4 restart.

#### PR @ `b072509`

| # | Step | Rules | HTTP | Time (s) | Start (MB) | Peak (MB) | Δ Peak | After (MB) | Δ After | RSS peak (MB) |
|---|------|------:|---|------:|------:|------:|------:|------:|------:|------:|
| P1 | [enable](https://github.com/elastic/kibana/blob/b072509d254d5b02cb727edcc36bdde2ef5c4bd7/x-pack/solutions/security/plugins/security_solution/server/lib/detection_engine/rule_management/api/rules/bulk_actions/route.ts#L333-L344) `tags:sub-1k` | 1,000 | 200 | 12.3 | 463 | 634 | +170 | 467 | +4 | 1,022 |
| P2 | [fill_gaps](https://github.com/elastic/kibana/blob/b072509d254d5b02cb727edcc36bdde2ef5c4bd7/x-pack/solutions/security/plugins/security_solution/server/lib/detection_engine/rule_management/api/rules/bulk_actions/route.ts#L532-L559) `tags:sub-100` | 100 | 200 | 11.8 | 488 | 645 | +157 | 466 | −22 | 971 |
| P3 | [disable](https://github.com/elastic/kibana/blob/b072509d254d5b02cb727edcc36bdde2ef5c4bd7/x-pack/solutions/security/plugins/security_solution/server/lib/detection_engine/rule_management/api/rules/bulk_actions/route.ts#L345-L356) `tags:sub-1k` | 1,000 | 200 | 12.7 | 479 | 632 | +154 | 467 | −12 | 1,042 |
| P4 | [edit](https://github.com/elastic/kibana/blob/b072509d254d5b02cb727edcc36bdde2ef5c4bd7/x-pack/solutions/security/plugins/security_solution/server/lib/detection_engine/rule_management/api/rules/bulk_actions/route.ts#L471-L516) `add_tags` `tags:sub-2k` | 2,000 | 200 | 21.5 | 473 | 680 | +207 | 461 | −12 | 1,028 |
| P5 | [delete](https://github.com/elastic/kibana/blob/b072509d254d5b02cb727edcc36bdde2ef5c4bd7/x-pack/solutions/security/plugins/security_solution/server/lib/detection_engine/rule_management/api/rules/bulk_actions/route.ts#L357-L374) all, mixed state | 2,500 | 200 | 21.8 | 465 | 687 | +222 | 461 | −4 | 1,018 |
| P6 | delete all, never enabled | 2,500 | 200 | 19.6 | 467 | 674 | +207 | 464 | −3 | 994 |

#### Side by side

| # | Step | Rules | Time `main` → PR (s) | Peak `main` → PR (MB) | RSS peak `main` → PR (MB) |
|---|------|------:|---|---|---|
| P1 | enable | 1,000 | 12.3 → 12.3 | 638 → 634 | 978 → 1,022 |
| P2 | fill_gaps | 100 | 11.8 → 11.8 | 633 → 645 | 924 → 971 |
| P3 | disable | 1,000 | 13.6 → 12.7 | 664 → 632 | 991 → 1,042 |
| P4 | edit | 2,000 | **502** → 21.5 | 681 → 680 | **1,057** → 1,028 |
| P5 | delete, mixed state | 2,500 | 21.9 → 21.8 | 651 → 687 | 966 → 1,018 |
| P6 | delete, never enabled | 2,500 | 20.6 → 19.6 | 694 → 674 | 982 → 994 |

Times match within 1 s on every step both stacks finished. Peak heaps are within ±36 MB. The PR's RSS ran 12–52 MB higher than `main`'s on the steps both passed; it started the run 60 MB higher (800 vs 740 MB).

**P4 on `main`.** P4 ran from 12:17:51 to 12:18:14. The `/api/status` poll showed RSS at 774 MB before the step, 883–897 MB in its first 10 s, and 1,057 MB at 12:18:08 (heap 665 MB). The request failed with a 502 ("backend closed connection") at 12:18:14. `/api/status` returned 503 from 12:18:15 and was back at 12:18:42 with uptime reset to 26 s. The highest heap APM recorded during P4 was 681 MB, 143 MB under the V8 limit. Kibana ran out of memory.

**Rule state on delete.** P5 − P6 is 1.3 s on `main` (21.9 − 20.6) and 2.2 s on the PR (21.8 − 19.6). `main`'s P5 ran on a Kibana that had booted 37 s earlier.

![Part 1 heap and RSS](./heap_part1.png)

### Part 2 — limits (PR only)

`main` is left out: a delete at these sizes takes it out of heap. Each level imports the parts it needs, then runs enable, disable (30 s after the enable finishes), edit with a new tag, and delete, which clears the rules for the next level.

| # | Step | Rules | HTTP | Time (s) | Start (MB) | Peak (MB) | Δ Peak | After (MB) | Δ After | RSS peak (MB) |
|---|------|------:|---|------:|------:|------:|------:|------:|------:|------:|
| L5-1 | [enable](https://github.com/elastic/kibana/blob/b072509d254d5b02cb727edcc36bdde2ef5c4bd7/x-pack/solutions/security/plugins/security_solution/server/lib/detection_engine/rule_management/api/rules/bulk_actions/route.ts#L333-L344) all | 5,000 | 200 | 53.0 | 469 | 691 | +221 | 469 | −1 | 1,056 |
| L5-2 | [disable](https://github.com/elastic/kibana/blob/b072509d254d5b02cb727edcc36bdde2ef5c4bd7/x-pack/solutions/security/plugins/security_solution/server/lib/detection_engine/rule_management/api/rules/bulk_actions/route.ts#L345-L356) all | 5,000 | 200 | 63.3 | 543 | 678 | +135 | 465 | −79 | 1,069 |
| L5-3 | [edit](https://github.com/elastic/kibana/blob/b072509d254d5b02cb727edcc36bdde2ef5c4bd7/x-pack/solutions/security/plugins/security_solution/server/lib/detection_engine/rule_management/api/rules/bulk_actions/route.ts#L471-L516) `add_tags` | 5,000 | 200 | 64.8 | 470 | 716 | +245 | 464 | −6 | 1,078 |
| L5-4 | [delete](https://github.com/elastic/kibana/blob/b072509d254d5b02cb727edcc36bdde2ef5c4bd7/x-pack/solutions/security/plugins/security_solution/server/lib/detection_engine/rule_management/api/rules/bulk_actions/route.ts#L357-L374) all | 5,000 | 200 | 52.4 | 469 | 721 | +252 | 463 | −7 | 1,046 |
| L7-1 | enable all | 7,500 | **502, restarted** | 54.6 | 465 | 718 | +253 | – | – | **1,066** |
| L7-2 | disable all | 7,500 | 200 ¹ | 91.8 | 529 | 693 | +164 | 500 | −29 | 975 |
| L7-3 | edit `add_tags` | 7,500 | 200 | 96.8 | 502 | 719 | +217 | 501 | −1 | 963 |
| L7-4 | delete all | 7,500 | 200 | 74.1 | 505 | 729 | +224 | 505 | −0 | 972 |
| L10-1 | enable all | 10,000 | 200 | 107.5 | 508 | 741 | +233 | 525 | +17 | 1,039 |
| L10-2 | disable all | 10,000 | 200 | 135.4 | 595 | **749** | +154 | 510 | −85 | 1,049 |
| L10-3 | [edit dry run](https://github.com/elastic/kibana/blob/b072509d254d5b02cb727edcc36bdde2ef5c4bd7/x-pack/solutions/security/plugins/security_solution/server/lib/detection_engine/rule_management/api/rules/bulk_actions/route.ts#L472-L477) `add_tags` | 10,000 | 200 | 8.8 | 516 | 736 | +220 | 510 | −6 | 1,016 |
| L10-4 | edit `add_tags` | 10,000 | 200 | 133.9 | 514 | 738 | +224 | 506 | −8 | 1,058 |
| L10-5 | delete all | 10,000 | 200 | 106.8 | 509 | 741 | +232 | 510 | +1 | 1,027 |

¹ L7-2 started 35 s after the PR came back from the L7-1 restart. The rules L7-1 had enabled before the restart (how many isn't known) were running in the background.

**L7-1 on the PR.** L7-1 ran from 12:32:30 to 12:33:25. In APM, RSS moved between 943 and 1,032 MB for the last 10 s of the request, then reached 1,060 MB at 12:33:22 (heap 683 MB). The last sample before the restart was at 12:33:23 (heap 683 MB, RSS 1,018 MB). The request failed with a 502 ("backend closed connection") at 12:33:25. `/api/status` returned 503 at 12:33:29 and was back at 12:33:50 with uptime reset to 24 s. Heap was 141 MB under the V8 limit at its highest. The same step at 5,000 rules (L5-1) and 10,000 rules (L10-1) passed, with RSS peaks of 1,056 and 1,039 MB. Kibana ran out of memory.

#### By action and size (PR)

Time (s), with peak heap (MB) in brackets. The 2,500 column is the PR's Part 1 delete of never-enabled rules (P6); Part 1 runs enable, disable and edit within `main`'s caps, so those have no 2,500 point.

| Action | 2,500 | 5,000 | 7,500 | 10,000 |
|---|---:|---:|---:|---:|
| enable | – | 53.0 (691) | **502** (718) | 107.5 (741) |
| disable | – | 63.3 (678) | 91.8 (693) | 135.4 (749) |
| edit | – | 64.8 (716) | 96.8 (719) | 133.9 (738) |
| delete | 19.6 (674) | 52.4 (721) | 74.1 (729) | 106.8 (741) |

![Part 2 heap and RSS](./heap_part2.png)

### Notes

- **Δ Peak and Δ After** are relative to Start. Start isn't always a quiet baseline: disable runs 30 s after enable, while the rules that just ran are still being collected, so it starts higher (L5-2 at 543 MB, L7-2 at 529, L10-2 at 595). Compare **Peak** and **After** across steps rather than the deltas alone.
- **After** settles at 482–506 MB after every `main` step that didn't restart. On the PR it's 461–469 MB up to L5-4, and 500–525 MB from L7-2 on, after the L7-1 restart. It's flat within each stretch, so nothing builds up from one request to the next.
- **Time grows linearly from 5,000 to 10,000 rules**: about 10.5 s per 1,000 rules for enable and delete, and 13 s for disable and edit.
- **RSS is the tight margin, and it doesn't predict a restart on its own.** Both restarts came with RSS at 1,057–1,066 MB and heap 141–143 MB under the limit. But several PR steps went higher and passed: L5-2 at 1,069 MB, L5-3 at 1,078 MB and L10-4 at 1,058 MB. Between steps, RSS sits 250–400 MB above heap used; most of that gap is native memory outside the V8 heap, which grows under load.
- **No socket timeouts**: steps of up to 135 s all returned 200.
- **The APM sampler went quiet before `main`'s restart.** It has no samples for the last 13 s of P4, so its peak heap and RSS for that step are lower bounds. The `/api/status` poll filled part of the gap.
- Raw data: `apm_steps.tsv` and `apm_heap.tsv` (APM), `steps.tsv` and `heap.tsv` (`/api/status`), `windows.tsv` (UTC step times), `timings.tsv`, and `logs/` per step. Charts come from `plot_heap.py`.

### Takeaways

1. **`main` can't reliably edit 2,000 rules on 1 GB.** It restarted on P4 (`add_tags` on 2,000 disabled rules) with heap at 681 MB and RSS at 1,057 MB. The PR passed the same step in the same time (21.5 vs 22.1 s) with the same peak heap (680 MB).
2. **No regression against `main` at 2,500 rules and below.** On every step both stacks finished, times are within 1 s and peak heaps within ±36 MB.
3. **The PR restarted once, on a bulk enable of 7,500 rules** (L7-1), while the same action passed at 5,000 and 10,000. Heap peaked at 718 MB, so this isn't the V8 heap limit; RSS was at 1,060 MB just before; Kibana ran out of memory.
4. **The PR passed every 10,000-rule step**, enable, disable, edit, dry run and delete, at 107–135 s each.
5. **Peak heap grows slowly with the rule count.** 632–749 MB from 100 to 10,000 rules, at most 91% of the 824 MB limit, with the highest on L10-2.
6. **Nothing is retained.** Heap drops back to a flat level after every request, at every size.
7. **RSS is what's tight on 1 GB, on both stacks.** Every restart in this run was an OOM, with heap to spare and RSS past 1,050 MB, though some steps went past 1,050 MB and survived.
8. **Rule state costs 1–2 s on delete** for 1,000 rules with API keys and tasks (100 with backfills): 1.3 s on `main` (on a freshly restarted Kibana) and 2.2 s on the PR.
