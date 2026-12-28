## Rule bulk actions on 1 GB ECH: `main` vs PR #312706 (batching + streamed response)

Setup: two Elastic Cloud Hosted deployments in `gcp-us-west2`, each with a 1 GB Kibana (V8 heap limit 824 MB) on the same plan.

| Stack | Deployment | Kibana build |
|---|---|---|
| `main` | `main-at-544dfcf` | [`544dfcf10386`](https://github.com/elastic/kibana/commit/544dfcf103869a13be24bcd4292821abcf4c024d) |
| PR | `sdesalas.pr.312706.bulk-batch` | [PR #312706](https://github.com/elastic/kibana/pull/312706) @ [`946841a92214`](https://github.com/elastic/kibana/commit/946841a92214c267b52de0922f8bdd3fa917c063) |

The PR resolves the matching rule ids first, then fetches and processes rules 1,000 at a time. It also streams the JSON response instead of building it as one string (approach B in the [response memory report](https://github.com/sdesalas/kibana-knowledge/blob/main/reports/2026-12-24.304647-bulk-delete-response-memory.md)). `main` is one day newer than the PR's base ([`f30ed5fe9de1`](https://github.com/elastic/kibana/commit/f30ed5fe9de1)), with no change to bulk actions in between.

Each step is one `POST /api/detection_engine/rules/_bulk_action` that selects rules with a KQL `query`. Rules are disabled custom rules, imported in parts of 2,500 with unique `rule_id`s. Steps are 30 s apart. Run window: 2026-12-28 08:34–09:10 UTC, following the [bulk action batching bench guide](https://github.com/sdesalas/kibana-knowledge/blob/main/guides/bulk_action_batching_bench.md).

Memory comes from Kibana's Elastic APM agent (`elastic.apm.metricsInterval: 500ms`), read from the monitoring cluster:

- **Start**: median heap in the 10 s before the step
- **Peak**: highest heap during the step (up to 2 s after the response)
- **After**: lowest heap 15–28 s after the step. ECH has no forced GC, so this is "what's left once GC has had a chance", not reachable heap
- **RSS**: highest resident set size during the step

Time is the client's wall time for the request. Restarts come from a `/api/status` poll every ~5 s (pid and uptime).

Before the run, `main` had been up for 3.6 days and idled at 530 MB heap / 853 MB RSS. The PR idled at 447 / 751 MB.

### TL/DR

**The PR passed every action at every size up to 10,000 rules, with no restarts.** Peak heap stays flat at 690–724 MB from 2,500 to 10,000 rules, against an 824 MB limit, and drops back to ~445 MB after every request. RSS peaked at 998 MB.

At 2,500 rules the PR's peak heap is the same as `main` or lower, and enable, disable and edit take about the same time. **Delete is 69% slower** (35.9 vs 21.2 s). **`main` crashed and restarted again** on a bulk disable of 2,500 rules, which is over its 1,000-rule cap. It failed the same way in a run on 2026-12-24 on the same deployments, so this reproduces.

### Part 1 — like-for-like at 2,500 rules (both stacks)

2,500 is below the ~4,000 rules where a delete takes `main` out of heap, so both stacks can be compared. P1–P3 stay within `main`'s caps (1,000 for enable and disable, 2,000 for edit). P4 and P5 go over them on purpose to record the limit change.

#### `main` @ `544dfcf`

| # | Step | Rules | HTTP | Time (s) | Start (MB) | Peak (MB) | Δ Peak | After (MB) | Δ After | RSS peak (MB) |
|---|------|------:|---|------:|------:|------:|------:|------:|------:|------:|
| P1 | [enable](https://github.com/elastic/kibana/blob/544dfcf103869a13be24bcd4292821abcf4c024d/x-pack/solutions/security/plugins/security_solution/server/lib/detection_engine/rule_management/api/rules/bulk_actions/route.ts#L304-L316) `tags:sub-1k` | 1,000 | 200 | 12.4 | 579 | 658 | +80 | 497 | −82 | 961 |
| P2 | [disable](https://github.com/elastic/kibana/blob/544dfcf103869a13be24bcd4292821abcf4c024d/x-pack/solutions/security/plugins/security_solution/server/lib/detection_engine/rule_management/api/rules/bulk_actions/route.ts#L317-L329) `tags:sub-1k` | 1,000 | 200 | 13.9 | 530 | 699 | +169 | 504 | −26 | 941 |
| P3 | [edit](https://github.com/elastic/kibana/blob/544dfcf103869a13be24bcd4292821abcf4c024d/x-pack/solutions/security/plugins/security_solution/server/lib/detection_engine/rule_management/api/rules/bulk_actions/route.ts#L472-L521) `add_tags` `tags:sub-2k` | 2,000 | 200 | 24.5 | 517 | 704 | +186 | 501 | −16 | 934 |
| P4 | enable all | 2,500 | **400** | 1.4 | 508 | 642 | +134 | 511 | +3 | 923 |
| P5 | disable all | 2,500 | **502, restarted** | 16.5 | 518 | 712 | +194 | – | – | 978 |
| P6 | [delete](https://github.com/elastic/kibana/blob/544dfcf103869a13be24bcd4292821abcf4c024d/x-pack/solutions/security/plugins/security_solution/server/lib/detection_engine/rule_management/api/rules/bulk_actions/route.ts#L330-L355) all | 2,500 | 200 | 21.2 | 415 ¹ | 660 | +245 | 483 | +68 | 928 |

¹ P6 started less than a minute after `main` came back from the P5 restart, so its start heap is a freshly booted Kibana.

#### PR @ `946841a`

| # | Step | Rules | HTTP | Time (s) | Start (MB) | Peak (MB) | Δ Peak | After (MB) | Δ After | RSS peak (MB) |
|---|------|------:|---|------:|------:|------:|------:|------:|------:|------:|
| P1 | [enable](https://github.com/elastic/kibana/blob/946841a92214c267b52de0922f8bdd3fa917c063/x-pack/solutions/security/plugins/security_solution/server/lib/detection_engine/rule_management/api/rules/bulk_actions/route.ts#L357-L368) `tags:sub-1k` | 1,000 | 200 | 11.0 | 544 | 636 | +92 | 449 | −95 | 945 |
| P2 | [disable](https://github.com/elastic/kibana/blob/946841a92214c267b52de0922f8bdd3fa917c063/x-pack/solutions/security/plugins/security_solution/server/lib/detection_engine/rule_management/api/rules/bulk_actions/route.ts#L369-L380) `tags:sub-1k` | 1,000 | 200 | 13.7 | 478 | 603 | +125 | 442 | −36 | 890 |
| P3 | [edit](https://github.com/elastic/kibana/blob/946841a92214c267b52de0922f8bdd3fa917c063/x-pack/solutions/security/plugins/security_solution/server/lib/detection_engine/rule_management/api/rules/bulk_actions/route.ts#L495-L540) `add_tags` `tags:sub-2k` | 2,000 | 200 | 21.5 | 455 | 668 | +213 | 446 | −9 | 937 |
| P4 | enable all | 2,500 | 200 | 26.5 | 454 | 691 | +237 | 453 | −1 | 971 |
| P5 | disable all | 2,500 | 200 | 30.2 | 568 | 651 | +83 | 443 | −125 | 958 |
| P6 | [delete](https://github.com/elastic/kibana/blob/946841a92214c267b52de0922f8bdd3fa917c063/x-pack/solutions/security/plugins/security_solution/server/lib/detection_engine/rule_management/api/rules/bulk_actions/route.ts#L381-L398) all | 2,500 | 200 | 35.9 | 457 | 664 | +207 | 442 | −15 | 920 |

#### Side by side

| # | Step | Rules | Time `main` → PR (s) | Peak `main` → PR (MB) | RSS peak `main` → PR (MB) |
|---|------|------:|---|---|---|
| P1 | enable | 1,000 | 12.4 → 11.0 | 658 → 636 | 961 → 945 |
| P2 | disable | 1,000 | 13.9 → 13.7 | 699 → **603** | 941 → 890 |
| P3 | edit | 2,000 | 24.5 → **21.5** | 704 → 668 | 934 → 937 |
| P4 | enable | 2,500 | 400 → **200** in 26.5 | 642 → 691 | 923 → 971 |
| P5 | disable | 2,500 | **crash** → **200** in 30.2 | 712 → 651 | 978 → 958 |
| P6 | delete | 2,500 | 21.2 → **35.9** | 660 → 664 | 928 → 920 |

**P5 on `main`.** `main` rejects an enable of more than 1,000 rules up front (P4: 400 in 1.4 s), but not a disable. The disable ran for 16.5 s, then the request failed with a 502 and Kibana restarted: by 08:39:02 its uptime was back to 30 s. Heap peaked at 712 MB (limit 824) and RSS at 978 MB, so neither was clearly at its limit. A run on 2026-12-24 on the same deployments failed the same way (502 after ~23 s, heap 667 MB, RSS ~910 MB). The cause is unknown until the Kibana logs for that minute are checked.

![Part 1 heap and RSS](./heap_part1.png)

### Part 2 — limits (PR only)

`main` is left out: a delete at these sizes takes it out of heap. Each level imports the parts it needs, then runs enable, disable (straight after, so rules don't keep running), edit with a new tag, and delete, which clears the rules for the next level.

| # | Step | Rules | HTTP | Time (s) | Start (MB) | Peak (MB) | Δ Peak | After (MB) | Δ After | RSS peak (MB) |
|---|------|------:|---|------:|------:|------:|------:|------:|------:|------:|
| L5-1 | [enable](https://github.com/elastic/kibana/blob/946841a92214c267b52de0922f8bdd3fa917c063/x-pack/solutions/security/plugins/security_solution/server/lib/detection_engine/rule_management/api/rules/bulk_actions/route.ts#L357-L368) all | 5,000 | 200 | 49.9 | 549 | 696 | +147 | 453 | −96 | 969 |
| L5-2 | [disable](https://github.com/elastic/kibana/blob/946841a92214c267b52de0922f8bdd3fa917c063/x-pack/solutions/security/plugins/security_solution/server/lib/detection_engine/rule_management/api/rules/bulk_actions/route.ts#L369-L380) all | 5,000 | 200 | 64.9 | 525 | 697 | +172 | 448 | −77 | 991 |
| L5-3 | [edit](https://github.com/elastic/kibana/blob/946841a92214c267b52de0922f8bdd3fa917c063/x-pack/solutions/security/plugins/security_solution/server/lib/detection_engine/rule_management/api/rules/bulk_actions/route.ts#L495-L540) `add_tags` | 5,000 | 200 | 65.2 | 460 | 694 | +234 | 442 | −18 | 973 |
| L5-4 | [delete](https://github.com/elastic/kibana/blob/946841a92214c267b52de0922f8bdd3fa917c063/x-pack/solutions/security/plugins/security_solution/server/lib/detection_engine/rule_management/api/rules/bulk_actions/route.ts#L381-L398) all | 5,000 | 200 | 51.4 | 447 | 704 | +258 | 443 | −4 | 962 |
| L7-1 | enable all | 7,500 | 200 | 82.5 | 550 | 708 | +157 | 457 | −94 | 998 |
| L7-2 | disable all | 7,500 | 200 | 96.5 | 565 | 709 | +144 | 449 | −116 | 996 |
| L7-3 | edit `add_tags` | 7,500 | 200 | 95.0 | 458 | 692 | +233 | 444 | −15 | 987 |
| L7-4 | delete all | 7,500 | 200 | 68.6 | 448 | 695 | +247 | 443 | −5 | 973 |
| L10-1 | enable all | 10,000 | 200 | 113.3 | 613 | 705 | +92 | 458 | −155 | 996 |
| L10-2 | disable all | 10,000 | 200 | **130.2** | 551 | **724** | +174 | 445 | −106 | 991 |
| L10-3 | [edit dry run](https://github.com/elastic/kibana/blob/946841a92214c267b52de0922f8bdd3fa917c063/x-pack/solutions/security/plugins/security_solution/server/lib/detection_engine/rule_management/api/rules/bulk_actions/route.ts#L496) `add_tags` | 10,000 | 200 | 8.6 | 456 | 704 | +248 | 443 | −13 | 948 |
| L10-4 | edit `add_tags` | 10,000 | 200 | **131.1** | 448 | 706 | +258 | 450 | +3 | 986 |
| L10-5 | delete all | 10,000 | 200 | 98.3 | 455 | 704 | +249 | 443 | −13 | 974 |

Kibana kept the same pid and its uptime kept growing through every step: no restarts.

#### By action and size (PR)

Time (s), with peak heap (MB) in brackets. The 2,500 column is Part 1 (P4, P5, P6), and edit's first point is 2,000 rules (P3).

| Action | 2,500 | 5,000 | 7,500 | 10,000 |
|---|---:|---:|---:|---:|
| enable | 26.5 (691) | 49.9 (696) | 82.5 (708) | 113.3 (705) |
| disable | 30.2 (651) | 64.9 (697) | 96.5 (709) | 130.2 (724) |
| edit | 21.5 (668) ² | 65.2 (694) | 95.0 (692) | 131.1 (706) |
| delete | 35.9 (664) | 51.4 (704) | 68.6 (695) | 98.3 (704) |

² 2,000 rules.

![Part 2 heap and RSS](./heap_part2.png)

### Notes

- **Δ Peak and Δ After** are relative to Start. Start isn't always a quiet baseline: right after an import, GC may not have run yet (e.g. L10-1 starts at 613 MB, P5 at 568 MB). Compare **Peak** and **After** across steps rather than the deltas alone.
- **After** settles at 442–458 MB after every PR step at every size. On `main` it sits higher, at 483–511 MB, in line with its higher idle heap before the run.
- **Enable, disable and edit time grows linearly**, at ~10–13 s per 1,000 rules. **Delete grows more slowly per rule**: 14.4 s per 1,000 at 2,500, falling to ~9–10 s per 1,000 at 7,500 and 10,000. A good part of delete's time at 2,500 rules is fixed cost rather than per-rule work.
- **The dry run (L10-3) took 8.6 s**, against 131.1 s for the real edit. Its peak heap (704 MB) was the same, though: it still reads the rules in batches, it just doesn't write them.
- **No socket timeouts**: steps of up to 131 s all returned 200.
- **The same bench ran on 2026-12-24** on the same deployments and builds. Results line up: the 10K delete took 98.3 s here and 98.5 s then, and peaks are within ~30 MB of each other. RSS peaked lower this time (998 MB vs 1,051 MB).
- Kibana logs for the `main` restart in P5 weren't checked.
- Raw data: `apm_steps.tsv` and `apm_heap.tsv` (APM), `steps.tsv` and `heap.tsv` (`/api/status`), `windows.tsv` (UTC step times), `timings.tsv`, and `logs/` per step. Charts come from `plot_heap.py`.

### Takeaways

1. **The PR handles every action at 10,000 rules on a 1 GB Kibana**: enable, disable, edit (plus dry run) and delete all returned 200, with no restarts.
2. **Peak heap no longer grows with the rule count.** It stays at 690–724 MB from 2,500 to 10,000 rules, because the PR holds one batch of 1,000 rules at a time and streams the response. The highest peak was 724 MB (L10-2), 88% of the 824 MB limit, leaving ~100 MB of headroom.
3. **Nothing is retained.** Heap drops back to ~445 MB after every request, at every size.
4. **RSS is the tight margin.** It reached 998 MB here and 1,051 MB in the 2026-12-24 run, against a 1 GB container. Neither run got the container killed.
5. **No heap regression against `main` at 2,500 rules.** The PR's peaks are the same or lower, and enable, disable and edit take the same time or less.
6. **Delete is slower than `main` at 2,500 rules**: 35.9 vs 21.2 s (+69%). The 2026-12-24 run showed +47%. Delete's falling time per rule points at a fixed cost in the batched path. Worth a look before merge.
7. **`main` crashes on a bulk disable of 2,500 rules**, in 2 out of 2 runs, instead of rejecting it with a 400 like enable. The PR returns 200 for the same request. The cause on `main` (heap 712 MB, RSS 978 MB) needs its logs.
