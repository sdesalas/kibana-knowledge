## Rule bulk actions on 1 GB ECH: `main` vs PR #312706 (batching, streamed response, stop on failed batch), 12:55 run

Setup: two Elastic Cloud Hosted deployments in `gcp-us-west2`, each with a 1 GB Kibana (V8 heap limit 824 MB) on the same plan, and Elasticsearch `9.7.0-SNAPSHOT` build `5a9caa1` on both.

| Stack | Deployment | Kibana build |
|---|---|---|
| `main` | `main-at-fd8ca63` | [`fd8ca636e8fa`](https://github.com/elastic/kibana/commit/fd8ca636e8fafd784947a3bf1a6ec43b57a1f41d) |
| PR | `sdesalas.pr.312706.bulk-batch` | [PR #312706](https://github.com/elastic/kibana/pull/312706) @ [`b072509d254d`](https://github.com/elastic/kibana/commit/b072509d254d5b02cb727edcc36bdde2ef5c4bd7) |

The PR is rebased onto exactly `fd8ca63`, so the two stacks differ only by its three commits:

1. Resolve the matching rule ids first, then fetch and process rules 1,000 at a time.
2. Stream the JSON response instead of building it as one string (approach B in the [response memory report](https://github.com/sdesalas/kibana-knowledge/blob/main/reports/2026-12-24.304647-bulk-delete-response-memory.md)).
3. If a batch throws, stop: report that batch's rules and every remaining id as errors, and keep the earlier batches in a partial-failure response.

Each step is one `POST /api/detection_engine/rules/_bulk_action` that selects rules with a KQL `query`. Rules are custom rules, imported disabled in parts of 2,500 with unique `rule_id`s. Steps are 30 s apart, with a 60 s pause after `fill_gaps` and a 30 s pause after every import. Run window: 2026-12-29 12:56–13:37 UTC, following the [bulk action batching bench guide](https://github.com/sdesalas/kibana-knowledge/blob/main/guides/bulk_action_batching_bench.md).

Memory comes from Kibana's Elastic APM agent (`elastic.apm.metricsInterval: 500ms`), read from the monitoring cluster:

- **Start**: median heap in the 10 s before the step
- **Peak**: highest heap during the step (up to 2 s after the response)
- **After**: lowest heap 15–28 s after the step. ECH has no forced GC, so this is "what's left once GC has had a chance", not reachable heap
- **RSS**: highest resident set size during the step

Time is the client's wall time for the request. Restarts come from a `/api/status` poll every ~5 s (pid and uptime). Before the run, `main` idled at 508 MB heap / 755 MB RSS, and the PR at 518 / 812 MB.

### TL/DR

**Every timed step returned 200 on both stacks, with no restart during a step.** On P1–P5 the PR matched `main`: times within 2.5 s and peak heaps within ±16 MB. The PR also passed every Part 2 step up to 10,000 rules, with peak heap at 706–751 MB (at most 91% of the 824 MB limit).

**`main` restarted during the untimed re-import of 2,500 rules before P6**, with heap at 636 MB and RSS at 997 MB in the last APM samples. Only 1,800 of the 2,500 rules were imported, and P6 started 2 s after `main` came back, so `main`'s P6 isn't comparable with the PR's.

### Part 1 — like-for-like at 2,500 rules (both stacks)

2,500 is below the ~4,000 rules where a delete takes `main` out of heap, so both stacks can be compared. Every step stays within `main`'s caps (1,000 for enable and disable, 2,000 for edit, and the UI's 100 for `fill_gaps`), and both stacks act on rules in the same state.

Part 1 imports 2,500 disabled rules. The first 100 are tagged `sub-100`, the first 1,000 `sub-1k` and the first 2,000 `sub-2k`. Before P2, three unfilled 15-minute gaps are written to the event log for each `sub-100` rule. P5 deletes a mix: 1,000 rules that were enabled and then disabled, so they have API keys and tasks (100 of them also have backfills), and 1,500 that never ran. P6 re-imports the same 2,500 rules fresh and deletes them again, so P5 minus P6 is what rule state costs on delete.

#### `main` @ `fd8ca63`

| # | Step | Rules | HTTP | Time (s) | Start (MB) | Peak (MB) | Δ Peak | After (MB) | Δ After | RSS peak (MB) |
|---|------|------:|---|------:|------:|------:|------:|------:|------:|------:|
| P1 | [enable](https://github.com/elastic/kibana/blob/fd8ca636e8fafd784947a3bf1a6ec43b57a1f41d/x-pack/solutions/security/plugins/security_solution/server/lib/detection_engine/rule_management/api/rules/bulk_actions/route.ts#L304-L316) `tags:sub-1k` | 1,000 | 200 | 12.5 | 490 | 660 | +169 | 498 | +8 | 966 |
| P2 | [fill_gaps](https://github.com/elastic/kibana/blob/fd8ca636e8fafd784947a3bf1a6ec43b57a1f41d/x-pack/solutions/security/plugins/security_solution/server/lib/detection_engine/rule_management/api/rules/bulk_actions/route.ts#L536-L562) `tags:sub-100` | 100 | 200 | 12.3 | 519 | 648 | +129 | 515 | −4 | 940 |
| P3 | [disable](https://github.com/elastic/kibana/blob/fd8ca636e8fafd784947a3bf1a6ec43b57a1f41d/x-pack/solutions/security/plugins/security_solution/server/lib/detection_engine/rule_management/api/rules/bulk_actions/route.ts#L317-L329) `tags:sub-1k` | 1,000 | 200 | 14.2 | 515 | 670 | +155 | 499 | −16 | 999 |
| P4 | [edit](https://github.com/elastic/kibana/blob/fd8ca636e8fafd784947a3bf1a6ec43b57a1f41d/x-pack/solutions/security/plugins/security_solution/server/lib/detection_engine/rule_management/api/rules/bulk_actions/route.ts#L472-L521) `add_tags` `tags:sub-2k` | 2,000 | 200 | 25.2 | 502 | 703 | +201 | 497 | −5 | 996 |
| P5 | [delete](https://github.com/elastic/kibana/blob/fd8ca636e8fafd784947a3bf1a6ec43b57a1f41d/x-pack/solutions/security/plugins/security_solution/server/lib/detection_engine/rule_management/api/rules/bulk_actions/route.ts#L330-L355) all, mixed state | 2,500 | 200 | 21.9 | 501 | 707 | +206 | 498 | −3 | **1,057** |
| P6 | delete all, never enabled | **1,800** ¹ | 200 | 14.1 | – ¹ | 633 | – | 463 | – | 946 |

¹ `main` restarted during the re-import before P6 (see below), so only 1,800 rules were there to delete, and P6 started 2 s after Kibana came back. Start is left out because the 10 s before P6 cover the restart.

#### PR @ `b072509`

| # | Step | Rules | HTTP | Time (s) | Start (MB) | Peak (MB) | Δ Peak | After (MB) | Δ After | RSS peak (MB) |
|---|------|------:|---|------:|------:|------:|------:|------:|------:|------:|
| P1 | [enable](https://github.com/elastic/kibana/blob/b072509d254d5b02cb727edcc36bdde2ef5c4bd7/x-pack/solutions/security/plugins/security_solution/server/lib/detection_engine/rule_management/api/rules/bulk_actions/route.ts#L333-L344) `tags:sub-1k` | 1,000 | 200 | 11.6 | 534 | 669 | +135 | 511 | −23 | 1,002 |
| P2 | [fill_gaps](https://github.com/elastic/kibana/blob/b072509d254d5b02cb727edcc36bdde2ef5c4bd7/x-pack/solutions/security/plugins/security_solution/server/lib/detection_engine/rule_management/api/rules/bulk_actions/route.ts#L532-L559) `tags:sub-100` | 100 | 200 | 12.1 | 540 | 648 | +108 | 514 | −26 | 917 |
| P3 | [disable](https://github.com/elastic/kibana/blob/b072509d254d5b02cb727edcc36bdde2ef5c4bd7/x-pack/solutions/security/plugins/security_solution/server/lib/detection_engine/rule_management/api/rules/bulk_actions/route.ts#L345-L356) `tags:sub-1k` | 1,000 | 200 | 16.2 | 547 | 654 | +107 | 512 | −35 | 1,007 |
| P4 | [edit](https://github.com/elastic/kibana/blob/b072509d254d5b02cb727edcc36bdde2ef5c4bd7/x-pack/solutions/security/plugins/security_solution/server/lib/detection_engine/rule_management/api/rules/bulk_actions/route.ts#L471-L516) `add_tags` `tags:sub-2k` | 2,000 | 200 | 22.7 | 519 | 695 | +176 | 511 | −8 | 980 |
| P5 | [delete](https://github.com/elastic/kibana/blob/b072509d254d5b02cb727edcc36bdde2ef5c4bd7/x-pack/solutions/security/plugins/security_solution/server/lib/detection_engine/rule_management/api/rules/bulk_actions/route.ts#L357-L374) all, mixed state | 2,500 | 200 | 24.1 | 515 | 718 | +204 | 512 | −3 | 992 |
| P6 | delete all, never enabled | 2,500 | 200 | 19.2 | 512 | 689 | +177 | 511 | −1 | 1,006 |

#### Side by side

| # | Step | Rules | Time `main` → PR (s) | Peak `main` → PR (MB) | RSS peak `main` → PR (MB) |
|---|------|------:|---|---|---|
| P1 | enable | 1,000 | 12.5 → 11.6 | 660 → 669 | 966 → 1,002 |
| P2 | fill_gaps | 100 | 12.3 → 12.1 | 648 → 648 | 940 → 917 |
| P3 | disable | 1,000 | 14.2 → 16.2 | 670 → 654 | 999 → 1,007 |
| P4 | edit | 2,000 | 25.2 → 22.7 | 703 → 695 | 996 → 980 |
| P5 | delete, mixed state | 2,500 | 21.9 → 24.1 | 707 → 718 | 1,057 → 992 |
| P6 | delete, never enabled | 1,800 / 2,500 | 14.1 → 19.2 ¹ | 633 → 689 ¹ | 946 → 1,006 ¹ |

¹ Not comparable: `main` deleted 1,800 rules on a Kibana that had just restarted.

On P1–P5 the gap is at most 2.5 s either way: the PR was faster on P1, P2 and P4 and slower on P3 and P5. Peak heaps are within ±16 MB. The PR started the run 10 MB higher on heap and 57 MB higher on RSS (518 / 812 vs 508 / 755 MB).

**The re-import before P6 on `main`.** The import of 2,500 rules (a 21 MB file) started at 13:01:50. The `/api/status` poll showed RSS at 841 MB before it, then 961–985 MB. In APM, heap reached 636 MB and RSS 997 MB at 13:02:04–05, the last samples before the restart. The import failed with a 502 ("backend closed connection") after 16.8 s; the PR imported all 2,500 in 19.6 s. `/api/status` returned 503 from 13:02:10 and was back at 13:02:37 with uptime reset to 26 s. Imports aren't timed steps, so `steps.tsv` shows no restart for P6. Kibana ran out of memory.

**Rule state on delete.** P5 − P6 is 4.9 s on the PR (24.1 − 19.2). There's no figure for `main` this run.

![Part 1 heap and RSS](./heap_part1.png)

### Part 2 — limits (PR only)

`main` is left out: a delete at these sizes takes it out of heap. Each level imports the parts it needs, then runs enable, disable (30 s after the enable finishes), edit with a new tag, and delete, which clears the rules for the next level.

| # | Step | Rules | HTTP | Time (s) | Start (MB) | Peak (MB) | Δ Peak | After (MB) | Δ After | RSS peak (MB) |
|---|------|------:|---|------:|------:|------:|------:|------:|------:|------:|
| L5-1 | [enable](https://github.com/elastic/kibana/blob/b072509d254d5b02cb727edcc36bdde2ef5c4bd7/x-pack/solutions/security/plugins/security_solution/server/lib/detection_engine/rule_management/api/rules/bulk_actions/route.ts#L333-L344) all | 5,000 | 200 | 55.9 | 514 | 731 | +218 | 518 | +4 | 1,041 |
| L5-2 | [disable](https://github.com/elastic/kibana/blob/b072509d254d5b02cb727edcc36bdde2ef5c4bd7/x-pack/solutions/security/plugins/security_solution/server/lib/detection_engine/rule_management/api/rules/bulk_actions/route.ts#L345-L356) all | 5,000 | 200 | 66.5 | 583 | 722 | +139 | 509 | −74 | 1,035 |
| L5-3 | [edit](https://github.com/elastic/kibana/blob/b072509d254d5b02cb727edcc36bdde2ef5c4bd7/x-pack/solutions/security/plugins/security_solution/server/lib/detection_engine/rule_management/api/rules/bulk_actions/route.ts#L471-L516) `add_tags` | 5,000 | 200 | 66.8 | 515 | 715 | +200 | 509 | −5 | 1,012 |
| L5-4 | [delete](https://github.com/elastic/kibana/blob/b072509d254d5b02cb727edcc36bdde2ef5c4bd7/x-pack/solutions/security/plugins/security_solution/server/lib/detection_engine/rule_management/api/rules/bulk_actions/route.ts#L357-L374) all | 5,000 | 200 | 54.3 | 513 | 712 | +199 | 510 | −3 | 1,015 |
| L7-1 | enable all | 7,500 | 200 | 81.0 | 513 | 745 | +232 | 520 | +7 | 1,041 |
| L7-2 | disable all | 7,500 | 200 | 98.2 | 578 | 718 | +140 | 513 | −65 | 1,034 |
| L7-3 | edit `add_tags` | 7,500 | 200 | 97.9 | 519 | 732 | +213 | 512 | −7 | 1,031 |
| L7-4 | delete all | 7,500 | 200 | 83.0 | 516 | 740 | +223 | 512 | −4 | 1,033 |
| L10-1 | enable all | 10,000 | 200 | 114.3 | 513 | 740 | +227 | 524 | +12 | **1,051** |
| L10-2 | disable all | 10,000 | 200 | 134.1 | 590 | 741 | +151 | 515 | −75 | 1,036 |
| L10-3 | [edit dry run](https://github.com/elastic/kibana/blob/b072509d254d5b02cb727edcc36bdde2ef5c4bd7/x-pack/solutions/security/plugins/security_solution/server/lib/detection_engine/rule_management/api/rules/bulk_actions/route.ts#L472-L477) `add_tags` | 10,000 | 200 | 10.1 | 521 | 706 | +184 | 562 | +40 | 993 |
| L10-4 | edit `add_tags` | 10,000 | 200 | 133.0 | 540 | **751** | +211 | 511 | −29 | 1,039 |
| L10-5 | delete all | 10,000 | 200 | 102.3 | 514 | 746 | +232 | 527 | +13 | 1,036 |

#### By action and size (PR)

Time (s), with peak heap (MB) in brackets. The 2,500 column is the PR's Part 1 delete of never-enabled rules (P6); Part 1 runs enable, disable and edit within `main`'s caps, so those have no 2,500 point.

| Action | 2,500 | 5,000 | 7,500 | 10,000 |
|---|---:|---:|---:|---:|
| enable | – | 55.9 (731) | 81.0 (745) | 114.3 (740) |
| disable | – | 66.5 (722) | 98.2 (718) | 134.1 (741) |
| edit | – | 66.8 (715) | 97.9 (732) | 133.0 (751) |
| delete | 19.2 (689) | 54.3 (712) | 83.0 (740) | 102.3 (746) |

![Part 2 heap and RSS](./heap_part2.png)

### Compared with the 12:13 run

Same bench, same deployments and builds, finished a minute before this one started.

| | 12:13 run (12:14–12:54 UTC) | This run (12:56–13:37 UTC) |
|---|---|---|
| `main`: Part 1 steps | ❌ P4 (edit 2,000) restarted | ✅ all 200 |
| `main`: restart outside a step | – | ❌ re-import before P6 |
| Part 1: largest time gap, `main` vs PR (both passed) | 1.0 s | 2.5 s |
| Part 1: P5 − P6 on `main` / PR (s) | 1.3 / 2.2 | – / 4.9 |
| PR: Part 2 steps | ❌ L7-1 (enable 7,500) restarted | ✅ all 200 |
| PR 10K enable / disable / edit / delete (s) | 107.5 / 135.4 / 133.9 / 106.8 | 114.3 / 134.1 / 133.0 / 102.3 |
| PR highest peak heap (MB, limit 824) | 749 (10K disable) | 751 (10K edit) |
| PR highest RSS (MB) | 1,078 (5K edit) | 1,051 (10K enable) |

### Notes

- **Δ Peak and Δ After** are relative to Start. Start isn't always a quiet baseline: disable runs 30 s after enable, while the rules that just ran are still being collected, so it starts higher (L5-2 at 583 MB, L7-2 at 578, L10-2 at 590). Compare **Peak** and **After** across steps rather than the deltas alone.
- **After** settles at 497–515 MB after every `main` step from P1 to P5, and at 509–527 MB after every PR step except L10-3 (562 MB). L10-3 is an 8 s dry run, and the next step starts 30 s after it, so the GC may not have caught up yet. Nothing builds up from one request to the next.
- **Time grows linearly from 5,000 to 10,000 rules**: about 10 s per 1,000 rules for delete, 11.5 s for enable, and 13–13.5 s for disable and edit.
- **RSS doesn't predict a restart on its own.** `main` survived P5 with RSS at 1,057 MB, and the PR survived L10-1 at 1,051 MB. `main` restarted during the re-import with RSS at 997 MB in its last APM sample. As in the 12:13 run, APM has a gap of several seconds right before the restart, so the real peak is likely higher than what was sampled.
- **Imports are a memory event too.** The re-import is untimed, but on `main` it peaked as high as any timed step before restarting. The 30 s pause after each import keeps the next step from starting on top of it; it doesn't protect the import itself.
- **No socket timeouts**: steps of up to 134 s all returned 200.
- Raw data: `apm_steps.tsv` and `apm_heap.tsv` (APM), `steps.tsv` and `heap.tsv` (`/api/status`), `windows.tsv` (UTC step times), `timings.tsv`, and `logs/` per step and per import. Charts come from `plot_heap.py`.

### Takeaways

1. **No regression against `main` at 2,500 rules and below.** On P1–P5 the PR is within 2.5 s and ±16 MB peak heap of `main`, faster on three steps and slower on two.
2. **`main` passed the 2,000-rule edit this time**, at 25.2 s and 703 MB peak heap. It restarted on the same step in the 12:13 run.
3. **`main` restarted on a 2,500-rule import**, outside any timed step, with heap at 636 MB and RSS at 997 MB in the last samples. The PR imported the same file in 19.6 s.
4. **The PR passed every Part 2 step**, including all five 10,000-rule steps at 102–134 s each. In the 12:13 run it restarted once, on the 7,500 enable.
5. **Peak heap stays flat as the rule count grows.** 648–751 MB from 100 to 10,000 rules, at most 91% of the 824 MB limit.
6. **Nothing is retained.** Heap drops back to ~510 MB after every PR request, at every size.
7. **RSS is tight on 1 GB on both stacks**, reaching 1,035–1,057 MB on several steps, but both stacks have passed steps above the RSS level where they restarted elsewhere.
8. **Rule state costs 4.9 s on delete on the PR** this run, for 1,000 rules with API keys and tasks (100 with backfills), against 2.2 s in the 12:13 run. There's no figure for `main`.
