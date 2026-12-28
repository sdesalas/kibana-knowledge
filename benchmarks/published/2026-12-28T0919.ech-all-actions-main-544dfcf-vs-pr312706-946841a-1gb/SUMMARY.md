## Rule bulk actions on 1 GB ECH: `main` vs PR #312706 (batching + streamed response), run 3

Setup: two Elastic Cloud Hosted deployments in `gcp-us-west2`, each with a 1 GB Kibana (V8 heap limit 824 MB) on the same plan.

| Stack | Deployment | Kibana build |
|---|---|---|
| `main` | `main-at-544dfcf` | [`544dfcf10386`](https://github.com/elastic/kibana/commit/544dfcf103869a13be24bcd4292821abcf4c024d) |
| PR | `sdesalas.pr.312706.bulk-batch` | [PR #312706](https://github.com/elastic/kibana/pull/312706) @ [`946841a92214`](https://github.com/elastic/kibana/commit/946841a92214c267b52de0922f8bdd3fa917c063) |

The PR resolves the matching rule ids first, then fetches and processes rules 1,000 at a time. It also streams the JSON response instead of building it as one string (approach B in the [response memory report](https://github.com/sdesalas/kibana-knowledge/blob/main/reports/2026-12-24.304647-bulk-delete-response-memory.md)). `main` is one day newer than the PR's base ([`f30ed5fe9de1`](https://github.com/elastic/kibana/commit/f30ed5fe9de1)), with no change to bulk actions in between.

Each step is one `POST /api/detection_engine/rules/_bulk_action` that selects rules with a KQL `query`. Rules are disabled custom rules, imported in parts of 2,500 with unique `rule_id`s. Steps are 30 s apart. Run window: 2026-12-28 09:19–09:55 UTC, following the [bulk action batching bench guide](https://github.com/sdesalas/kibana-knowledge/blob/main/guides/bulk_action_batching_bench.md). This is the third run of the same bench on the same two deployments and builds; the first two ran on 2026-12-24 at 16:42 UTC and on 2026-12-28 at 08:34 UTC.

Memory comes from Kibana's Elastic APM agent (`elastic.apm.metricsInterval: 500ms`), read from the monitoring cluster:

- **Start**: median heap in the 10 s before the step
- **Peak**: highest heap during the step (up to 2 s after the response)
- **After**: lowest heap 15–28 s after the step. ECH has no forced GC, so this is "what's left once GC has had a chance", not reachable heap
- **RSS**: highest resident set size during the step

Time is the client's wall time for the request. Restarts come from a `/api/status` poll every ~5 s (pid and uptime). Before the run, `main` idled at 519 MB heap / 761 MB RSS, and the PR at 447 / 736 MB.

### TL/DR

**The PR passed every action at every size up to 10,000 rules, with no restarts**, as it did in the two earlier runs. Peak heap stays flat at 648–722 MB from 2,500 to 10,000 rules, against an 824 MB limit, and drops back to ~450 MB after every request. RSS peaked at 1,031 MB.

At 2,500 rules the PR's peak heap is close to `main`'s, and enable, disable and edit take about the same time. **Delete is 75% slower** (35.8 vs 20.5 s). **`main` crashed and restarted** on a bulk disable of 2,500 rules, which is over its 1,000-rule cap, for the third run out of three.

### Part 1 — like-for-like at 2,500 rules (both stacks)

2,500 is below the ~4,000 rules where a delete takes `main` out of heap, so both stacks can be compared. P1–P3 stay within `main`'s caps (1,000 for enable and disable, 2,000 for edit). P4 and P5 go over them on purpose to record the limit change.

#### `main` @ `544dfcf`

| # | Step | Rules | HTTP | Time (s) | Start (MB) | Peak (MB) | Δ Peak | After (MB) | Δ After | RSS peak (MB) |
|---|------|------:|---|------:|------:|------:|------:|------:|------:|------:|
| P1 | [enable](https://github.com/elastic/kibana/blob/544dfcf103869a13be24bcd4292821abcf4c024d/x-pack/solutions/security/plugins/security_solution/server/lib/detection_engine/rule_management/api/rules/bulk_actions/route.ts#L304-L316) `tags:sub-1k` | 1,000 | 200 | 11.9 | 544 | 664 | +120 | 491 | −53 | 939 |
| P2 | [disable](https://github.com/elastic/kibana/blob/544dfcf103869a13be24bcd4292821abcf4c024d/x-pack/solutions/security/plugins/security_solution/server/lib/detection_engine/rule_management/api/rules/bulk_actions/route.ts#L317-L329) `tags:sub-1k` | 1,000 | 200 | 12.8 | 526 | 647 | +121 | 489 | −37 | 914 |
| P3 | [edit](https://github.com/elastic/kibana/blob/544dfcf103869a13be24bcd4292821abcf4c024d/x-pack/solutions/security/plugins/security_solution/server/lib/detection_engine/rule_management/api/rules/bulk_actions/route.ts#L472-L521) `add_tags` `tags:sub-2k` | 2,000 | 200 | 24.7 | 496 | 702 | +206 | 494 | −2 | 990 |
| P4 | enable all | 2,500 | **400** | 1.5 | 497 | 632 | +136 | 497 | +1 | 925 |
| P5 | disable all | 2,500 | **502, restarted** | 17.7 | 501 | 693 | +192 | – | – | 972 |
| P6 | [delete](https://github.com/elastic/kibana/blob/544dfcf103869a13be24bcd4292821abcf4c024d/x-pack/solutions/security/plugins/security_solution/server/lib/detection_engine/rule_management/api/rules/bulk_actions/route.ts#L330-L355) all | 2,500 | 200 | 20.5 | 429 ¹ | 666 | +236 | 483 | +54 | 939 |

¹ P6 started less than a minute after `main` came back from the P5 restart, so its start heap is a freshly booted Kibana.

#### PR @ `946841a`

| # | Step | Rules | HTTP | Time (s) | Start (MB) | Peak (MB) | Δ Peak | After (MB) | Δ After | RSS peak (MB) |
|---|------|------:|---|------:|------:|------:|------:|------:|------:|------:|
| P1 | [enable](https://github.com/elastic/kibana/blob/946841a92214c267b52de0922f8bdd3fa917c063/x-pack/solutions/security/plugins/security_solution/server/lib/detection_engine/rule_management/api/rules/bulk_actions/route.ts#L357-L368) `tags:sub-1k` | 1,000 | 200 | 11.2 | 574 | 670 | +96 | 455 | −118 | 943 |
| P2 | [disable](https://github.com/elastic/kibana/blob/946841a92214c267b52de0922f8bdd3fa917c063/x-pack/solutions/security/plugins/security_solution/server/lib/detection_engine/rule_management/api/rules/bulk_actions/route.ts#L369-L380) `tags:sub-1k` | 1,000 | 200 | 12.7 | 485 | 613 | +128 | 444 | −41 | 877 |
| P3 | [edit](https://github.com/elastic/kibana/blob/946841a92214c267b52de0922f8bdd3fa917c063/x-pack/solutions/security/plugins/security_solution/server/lib/detection_engine/rule_management/api/rules/bulk_actions/route.ts#L495-L540) `add_tags` `tags:sub-2k` | 2,000 | 200 | 22.0 | 453 | 672 | +219 | 443 | −10 | 941 |
| P4 | enable all | 2,500 | 200 | 26.6 | 446 | 722 | +276 | 453 | +7 | 976 |
| P5 | disable all | 2,500 | 200 | 30.1 | 520 | 705 | +185 | 446 | −73 | 965 |
| P6 | [delete](https://github.com/elastic/kibana/blob/946841a92214c267b52de0922f8bdd3fa917c063/x-pack/solutions/security/plugins/security_solution/server/lib/detection_engine/rule_management/api/rules/bulk_actions/route.ts#L381-L398) all | 2,500 | 200 | 35.8 | 461 | 648 | +187 | 444 | −17 | 884 |

#### Side by side

| # | Step | Rules | Time `main` → PR (s) | Peak `main` → PR (MB) | RSS peak `main` → PR (MB) |
|---|------|------:|---|---|---|
| P1 | enable | 1,000 | 11.9 → 11.2 | 664 → 670 | 939 → 943 |
| P2 | disable | 1,000 | 12.8 → 12.7 | 647 → 613 | 914 → 877 |
| P3 | edit | 2,000 | 24.7 → **22.0** | 702 → 672 | 990 → 941 |
| P4 | enable | 2,500 | 400 → **200** in 26.6 | 632 → 722 | 925 → 976 |
| P5 | disable | 2,500 | **crash** → **200** in 30.1 | 693 → 705 | 972 → 965 |
| P6 | delete | 2,500 | 20.5 → **35.8** | 666 → 648 | 939 → 884 |

**P5 on `main`.** `main` rejects an enable of more than 1,000 rules up front (P4: 400 in 1.5 s), but not a disable. The disable ran for 17.7 s, then the request failed with a 502. `/api/status` returned 503 from 09:24:01 and came back at 09:24:34 with uptime reset to 32 s. Just before, heap was at 693 MB (limit 824) and RSS at 972 MB, so neither was clearly at its limit. The two earlier runs failed the same way. The cause is unknown until the Kibana logs for that minute are checked.

![Part 1 heap and RSS](./heap_part1.png)

### Part 2 — limits (PR only)

`main` is left out: a delete at these sizes takes it out of heap. Each level imports the parts it needs, then runs enable, disable (straight after, so rules don't keep running), edit with a new tag, and delete, which clears the rules for the next level.

| # | Step | Rules | HTTP | Time (s) | Start (MB) | Peak (MB) | Δ Peak | After (MB) | Δ After | RSS peak (MB) |
|---|------|------:|---|------:|------:|------:|------:|------:|------:|------:|
| L5-1 | [enable](https://github.com/elastic/kibana/blob/946841a92214c267b52de0922f8bdd3fa917c063/x-pack/solutions/security/plugins/security_solution/server/lib/detection_engine/rule_management/api/rules/bulk_actions/route.ts#L357-L368) all | 5,000 | 200 | 49.8 | 573 | 679 | +106 | 459 | −114 | 983 |
| L5-2 | [disable](https://github.com/elastic/kibana/blob/946841a92214c267b52de0922f8bdd3fa917c063/x-pack/solutions/security/plugins/security_solution/server/lib/detection_engine/rule_management/api/rules/bulk_actions/route.ts#L369-L380) all | 5,000 | 200 | 63.0 | 543 | 698 | +155 | 450 | −93 | 994 |
| L5-3 | [edit](https://github.com/elastic/kibana/blob/946841a92214c267b52de0922f8bdd3fa917c063/x-pack/solutions/security/plugins/security_solution/server/lib/detection_engine/rule_management/api/rules/bulk_actions/route.ts#L495-L540) `add_tags` | 5,000 | 200 | 66.6 | 459 | 698 | +239 | 446 | −13 | 967 |
| L5-4 | [delete](https://github.com/elastic/kibana/blob/946841a92214c267b52de0922f8bdd3fa917c063/x-pack/solutions/security/plugins/security_solution/server/lib/detection_engine/rule_management/api/rules/bulk_actions/route.ts#L381-L398) all | 5,000 | 200 | 50.6 | 456 | 676 | +220 | 443 | −13 | 953 |
| L7-1 | enable all | 7,500 | 200 | 77.8 | 550 | 710 | +160 | 461 | −89 | 971 |
| L7-2 | disable all | 7,500 | 200 | 95.0 | 548 | 709 | +162 | 449 | −99 | 1,010 |
| L7-3 | edit `add_tags` | 7,500 | 200 | 95.5 | 482 | 717 | +235 | 444 | −38 | 997 |
| L7-4 | delete all | 7,500 | 200 | 73.5 | 447 | **721** | +274 | 444 | −3 | 977 |
| L10-1 | enable all | 10,000 | 200 | 111.6 | 571 | 710 | +140 | 449 | −122 | 1,009 |
| L10-2 | disable all | 10,000 | 200 | **133.3** | 550 | 712 | +162 | 486 | −64 | **1,031** |
| L10-3 | [edit dry run](https://github.com/elastic/kibana/blob/946841a92214c267b52de0922f8bdd3fa917c063/x-pack/solutions/security/plugins/security_solution/server/lib/detection_engine/rule_management/api/rules/bulk_actions/route.ts#L496) `add_tags` | 10,000 | 200 | 9.6 | 468 | 681 | +214 | 451 | −17 | 978 |
| L10-4 | edit `add_tags` | 10,000 | 200 | **127.7** | 471 | 709 | +238 | 444 | −27 | 1,003 |
| L10-5 | delete all | 10,000 | 200 | 102.2 | 451 | 696 | +245 | 449 | −2 | 1,011 |

Kibana kept the same pid and its uptime kept growing through every step: no restarts.

#### By action and size (PR)

Time (s), with peak heap (MB) in brackets. The 2,500 column is Part 1 (P4, P5, P6), and edit's first point is 2,000 rules (P3).

| Action | 2,500 | 5,000 | 7,500 | 10,000 |
|---|---:|---:|---:|---:|
| enable | 26.6 (722) | 49.8 (679) | 77.8 (710) | 111.6 (710) |
| disable | 30.1 (705) | 63.0 (698) | 95.0 (709) | 133.3 (712) |
| edit | 22.0 (672) ² | 66.6 (698) | 95.5 (717) | 127.7 (709) |
| delete | 35.8 (648) | 50.6 (676) | 73.5 (721) | 102.2 (696) |

² 2,000 rules.

![Part 2 heap and RSS](./heap_part2.png)

### All three runs

The same bench on the same deployments and builds. The first run (2026-12-24) had no delete at 5,000 or 7,500 rules.

| | Run 1 (2026-12-24 16:42) | Run 2 (2026-12-28 08:34) | Run 3 (2026-12-28 09:19) |
|---|---|---|---|
| PR: every step 200, no restart | ✅ | ✅ | ✅ |
| PR 10K enable / disable / edit / delete (s) | 103.6 / 134.2 / 132.7 / 98.5 | 113.3 / 130.2 / 131.1 / 98.3 | 111.6 / 133.3 / 127.7 / 102.2 |
| PR highest peak heap (MB, limit 824) | 730 (10K enable) | 724 (10K disable) | 722 (2.5K enable) |
| PR heap after, range (MB) | 426–460 | 442–458 | 443–486 |
| PR highest RSS (MB) | 1,051 | 998 | 1,031 |
| Delete 2,500, `main` → PR (s) | 23.9 → 35.2 (+47%) | 21.2 → 35.9 (+69%) | 20.5 → 35.8 (+75%) |
| `main` disable 2,500 (P5) | 502, restarted | 502, restarted | 502, restarted |

### Notes

- **Δ Peak and Δ After** are relative to Start. Start isn't always a quiet baseline: right after an import, GC may not have run yet (e.g. P1 starts at 574 MB, L5-1 at 573 MB). Compare **Peak** and **After** across steps rather than the deltas alone.
- **After** settles at 443–461 MB after every PR step, except L10-2 (486 MB). It was back to 451 MB by the next step's start, so nothing was retained. On `main`, after sits at 483–497 MB.
- **Enable, disable and edit time grows linearly**, at ~10–13 s per 1,000 rules. **Delete grows more slowly per rule**: 14.3 s per 1,000 at 2,500, then ~10 s per 1,000 at 5,000–10,000. A good part of delete's time at 2,500 rules is fixed cost rather than per-rule work.
- **The dry run (L10-3) took 9.6 s**, against 127.7 s for the real edit. Its peak heap (681 MB) is close to the real edit's: it still reads the rules in batches, it just doesn't write them.
- **No socket timeouts**: steps of up to 133 s all returned 200.
- Kibana logs for the `main` restart in P5 weren't checked.
- Raw data: `apm_steps.tsv` and `apm_heap.tsv` (APM), `steps.tsv` and `heap.tsv` (`/api/status`), `windows.tsv` (UTC step times), `timings.tsv`, and `logs/` per step. Charts come from `plot_heap.py`.

### Takeaways

1. **The PR handles every action at 10,000 rules on a 1 GB Kibana, in 3 out of 3 runs**: enable, disable, edit (plus dry run) and delete all returned 200, with no restarts.
2. **Peak heap no longer grows with the rule count.** It stays at 648–722 MB from 2,500 to 10,000 rules here, and peaked at 722–730 MB across all three runs. That's at most 89% of the 824 MB limit, leaving ~95 MB of headroom.
3. **Nothing is retained.** Heap drops back to ~450 MB after every request, at every size.
4. **RSS is the tight margin.** It peaked at 1,031 MB here and at 998–1,051 MB across the three runs, against a 1 GB container. No run got the container killed.
5. **No heap regression against `main` at 2,500 rules.** The PR's peaks are close to `main`'s (within ±40 MB, except P4, where `main` rejects the request after 1.5 s), and enable, disable and edit take the same time or less.
6. **Delete is slower than `main` at 2,500 rules**: 35.8 vs 20.5 s here, +47% to +75% across the three runs. Delete's falling time per rule points at a fixed cost in the batched path. Worth a look before merge.
7. **`main` crashes on a bulk disable of 2,500 rules**, in 3 out of 3 runs, instead of rejecting it with a 400 like enable. The PR returns 200 for the same request. The cause on `main` needs its logs.
