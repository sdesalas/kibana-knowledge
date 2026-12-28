## Rule bulk actions on 1 GB ECH: `main` vs PR #312706 (batching + streamed response)

Setup: two Elastic Cloud Hosted deployments in `gcp-us-west2`, each with a 1 GB Kibana (V8 heap limit 824 MB) and the same plan.

| Stack | Deployment | Kibana build |
|---|---|---|
| `main` | `main-at-544dfcf` | [`544dfcf10386`](https://github.com/elastic/kibana/commit/544dfcf103869a13be24bcd4292821abcf4c024d) |
| PR | `sdesalas.pr.312706.bulk-batch` | [PR #312706](https://github.com/elastic/kibana/pull/312706) @ [`946841a92214`](https://github.com/elastic/kibana/commit/946841a92214c267b52de0922f8bdd3fa917c063) |

The PR resolves the matching rule ids first, then fetches and processes rules 1,000 at a time. It also streams the JSON response instead of building it as one string (approach B in the [response memory report](https://github.com/sdesalas/kibana-knowledge/blob/main/reports/2026-12-24.304647-bulk-delete-response-memory.md)). `main` is one day newer than the PR's base ([`f30ed5fe9de1`](https://github.com/elastic/kibana/commit/f30ed5fe9de1)), with no change to bulk actions in between.

Each step is one `POST /api/detection_engine/rules/_bulk_action` selecting rules with a KQL `query`. Rules come from the 1,000-rule fixture `1000disabled-rules.ndjson`, cycled into four parts of 2,500 disabled rules with unique `rule_id`s, imported on top of each other to climb from 2,500 to 10,000. Steps are 30 s apart.

Memory comes from Kibana's Elastic APM agent (`elastic.apm.metricsInterval: 500ms`), read from the monitoring cluster:

- **Start**: median heap in the 10 s before the step
- **Peak**: highest heap during the step (up to 2 s after the response)
- **After**: lowest heap 15–28 s after the step. On ECH there is no forced GC, so this is "what's left once GC has had a chance", not reachable heap
- **RSS**: highest resident set size during the step. The container limit is 1 GiB (1,024 MB)

Time is the client's wall time for the request. Restarts come from a `/api/status` poll every ~5 s (pid and uptime).

The run followed the [bulk action batching bench guide](https://github.com/sdesalas/kibana-knowledge/blob/main/guides/bulk_action_batching_bench.md). Run window: 2026-12-24 16:42–17:36 UTC.

### TL/DR

**The PR passed every step at every size, up to 10,000 rules, with no restarts.** Peak heap stays flat at 665–730 MB from 2,500 to 10,000 rules, against an 824 MB limit, and drops back to ~440 MB after each request. RSS is the tight spot: 1,000–1,051 MB during most 5K–10K steps.

At 2,500 rules the PR uses the same or less heap than `main`. Edit is faster and enable and disable are about the same, but **delete is 47% slower** (35.2 vs 23.9 s). `main` **crashed and restarted** on a bulk disable of 2,500 rules, which is over its 1,000-rule cap, where enable correctly returned 400.

### Part 1 — like-for-like at 2,500 rules (both stacks)

2,500 is below the ~4,000 rules where a delete takes `main` out of heap, so both stacks can be compared. P1–P3 stay within `main`'s caps (1,000 for enable/disable, 2,000 for edit). P4 and P5 go over them on purpose to record the limit change.

#### `main` @ `544dfcf`

| # | Step | Rules | HTTP | Time (s) | Start (MB) | Peak (MB) | Δ Peak | After (MB) | Δ After | RSS peak (MB) |
|---|------|------:|---|------:|------:|------:|------:|------:|------:|------:|
| P1 | [enable](https://github.com/elastic/kibana/blob/544dfcf103869a13be24bcd4292821abcf4c024d/x-pack/solutions/security/plugins/security_solution/server/lib/detection_engine/rule_management/api/rules/bulk_actions/route.ts#L304-L316) `tags:sub-1k` | 1,000 | 200 | 13.1 | 542 | 598 | +56 | 528 | −14 | 872 |
| P2 | [disable](https://github.com/elastic/kibana/blob/544dfcf103869a13be24bcd4292821abcf4c024d/x-pack/solutions/security/plugins/security_solution/server/lib/detection_engine/rule_management/api/rules/bulk_actions/route.ts#L317-L329) `tags:sub-1k` | 1,000 | 200 | 13.7 | 466 | 627 | +161 | 423 | −43 | 883 |
| P3 | [edit](https://github.com/elastic/kibana/blob/544dfcf103869a13be24bcd4292821abcf4c024d/x-pack/solutions/security/plugins/security_solution/server/lib/detection_engine/rule_management/api/rules/bulk_actions/route.ts#L472-L521) `add_tags` `tags:sub-2k` | 2,000 | 200 | 24.8 | 429 | 704 | +275 | 423 | −7 | 958 |
| P4 | enable all | 2,500 | **400** | 1.6 | 426 | 554 | +127 | 422 | −4 | 811 |
| P5 | disable all | 2,500 | **502, restarted** | 23.2 | 425 | 667 | +241 | – | – | 909 |
| P6 | [delete](https://github.com/elastic/kibana/blob/544dfcf103869a13be24bcd4292821abcf4c024d/x-pack/solutions/security/plugins/security_solution/server/lib/detection_engine/rule_management/api/rules/bulk_actions/route.ts#L330-L355) all | 2,500 | 200 | 23.9 | 576 ¹ | 674 | +99 | 480 | −96 | 946 |

¹ P6 started ~6 s after `main` came back from the P5 restart, so its start heap includes startup work.

#### PR @ `946841a`

| # | Step | Rules | HTTP | Time (s) | Start (MB) | Peak (MB) | Δ Peak | After (MB) | Δ After | RSS peak (MB) |
|---|------|------:|---|------:|------:|------:|------:|------:|------:|------:|
| P1 | [enable](https://github.com/elastic/kibana/blob/946841a92214c267b52de0922f8bdd3fa917c063/x-pack/solutions/security/plugins/security_solution/server/lib/detection_engine/rule_management/api/rules/bulk_actions/route.ts#L357-L368) `tags:sub-1k` | 1,000 | 200 | 14.0 | 509 | 616 | +106 | 437 | −73 | 940 |
| P2 | [disable](https://github.com/elastic/kibana/blob/946841a92214c267b52de0922f8bdd3fa917c063/x-pack/solutions/security/plugins/security_solution/server/lib/detection_engine/rule_management/api/rules/bulk_actions/route.ts#L369-L380) `tags:sub-1k` | 1,000 | 200 | 13.1 | 448 | 616 | +168 | 427 | −21 | 892 |
| P3 | [edit](https://github.com/elastic/kibana/blob/946841a92214c267b52de0922f8bdd3fa917c063/x-pack/solutions/security/plugins/security_solution/server/lib/detection_engine/rule_management/api/rules/bulk_actions/route.ts#L495-L540) `add_tags` `tags:sub-2k` | 2,000 | 200 | 21.9 | 434 | 645 | +210 | 426 | −8 | 919 |
| P4 | enable all | 2,500 | 200 | 24.9 | 431 | 683 | +252 | 445 | +14 | 959 |
| P5 | disable all | 2,500 | 200 | 29.6 | 547 | 700 | +153 | 431 | −115 | **1,005** |
| P6 | [delete](https://github.com/elastic/kibana/blob/946841a92214c267b52de0922f8bdd3fa917c063/x-pack/solutions/security/plugins/security_solution/server/lib/detection_engine/rule_management/api/rules/bulk_actions/route.ts#L381-L398) all | 2,500 | 200 | 35.2 | 438 | 642 | +203 | 432 | −6 | 912 |

#### Side by side

| # | Step | Rules | Time `main` → PR (s) | Peak `main` → PR (MB) | RSS peak `main` → PR (MB) |
|---|------|------:|---|---|---|
| P1 | enable | 1,000 | 13.1 → 14.0 | 598 → 616 | 872 → 940 |
| P2 | disable | 1,000 | 13.7 → 13.1 | 627 → 616 | 883 → 892 |
| P3 | edit | 2,000 | 24.8 → **21.9** | 704 → **645** | 958 → 919 |
| P4 | enable | 2,500 | 400 → **200** in 24.9 | 554 → 683 | 811 → 959 |
| P5 | disable | 2,500 | **crash** → **200** in 29.6 | 667 → 700 | 909 → 1,005 |
| P6 | delete | 2,500 | 23.9 → **35.2** | 674 → **642** | 946 → 912 |

**P5 on `main`.** The request was expected to fail fast with a 400 like P4, since 2,500 is over `main`'s 1,000-rule disable cap. Instead `main` loaded and processed all 2,500 rules, and Kibana went down ~20 s in: `/api/status` returned 503 from 16:47:06, then came back with uptime reset to 37 s at 16:47:45. The heap peaked at only 667 MB (limit 824 MB) and RSS at ~910 MB before the samples stopped, so it wasn't a V8 heap OOM. RSS alone doesn't explain it either: the PR went past 1,024 MB RSS several times in Part 2 and stayed up. The cause is unknown until the Kibana logs for that minute are checked.

![Part 1 heap and RSS](./heap_part1.png)


### Part 2 — limits (PR only)

`main` is left out: a delete at this size takes it out of heap. The rule count climbs by importing another 2,500 rules on top. Rules are disabled again straight after each enable, and each edit level adds a new tag so no rule is skipped as "not modified".

| # | Step | Rules | HTTP | Time (s) | Start (MB) | Peak (MB) | Δ Peak | After (MB) | Δ After | RSS peak (MB) |
|---|------|------:|---|------:|------:|------:|------:|------:|------:|------:|
| L5-1 | [enable](https://github.com/elastic/kibana/blob/946841a92214c267b52de0922f8bdd3fa917c063/x-pack/solutions/security/plugins/security_solution/server/lib/detection_engine/rule_management/api/rules/bulk_actions/route.ts#L357-L368) all | 5,000 | 200 | 48.0 | 549 | 665 | +116 | 452 | −97 | 1,018 |
| L5-2 | [disable](https://github.com/elastic/kibana/blob/946841a92214c267b52de0922f8bdd3fa917c063/x-pack/solutions/security/plugins/security_solution/server/lib/detection_engine/rule_management/api/rules/bulk_actions/route.ts#L369-L380) all | 5,000 | 200 | 60.0 | 553 | 700 | +147 | 433 | −120 | 1,010 |
| L5-3 | [edit](https://github.com/elastic/kibana/blob/946841a92214c267b52de0922f8bdd3fa917c063/x-pack/solutions/security/plugins/security_solution/server/lib/detection_engine/rule_management/api/rules/bulk_actions/route.ts#L495-L540) `add_tags` | 5,000 | 200 | 63.9 | 441 | 669 | +228 | 434 | −7 | 993 |
| L7-1 | enable all | 7,500 | 200 | 78.3 | 575 | 684 | +108 | 460 | −115 | 1,045 |
| L7-2 | disable all | 7,500 | 200 | 100.6 | 555 | 686 | +131 | 434 | −121 | 1,032 |
| L7-3 | edit `add_tags` | 7,500 | 200 | 99.8 | 439 | 696 | +257 | 437 | −2 | 1,032 |
| L10-1 | enable all | 10,000 | 200 | 103.6 | 554 | **730** | +176 | 445 | −109 | 1,041 |
| L10-2 | disable all | 10,000 | 200 | **134.2** | 518 | 694 | +176 | 440 | −78 | **1,051** |
| L10-3 | [edit dry run](https://github.com/elastic/kibana/blob/946841a92214c267b52de0922f8bdd3fa917c063/x-pack/solutions/security/plugins/security_solution/server/lib/detection_engine/rule_management/api/rules/bulk_actions/route.ts#L496) `add_tags` | 10,000 | 200 | 11.7 | 447 | 619 | +173 | 441 | −6 | 912 |
| L10-4 | edit `add_tags` | 10,000 | 200 | **132.7** | 443 | 700 | +257 | 437 | −7 | 1,005 |
| L10-5 | [delete](https://github.com/elastic/kibana/blob/946841a92214c267b52de0922f8bdd3fa917c063/x-pack/solutions/security/plugins/security_solution/server/lib/detection_engine/rule_management/api/rules/bulk_actions/route.ts#L381-L398) all | 10,000 | 200 | 98.5 | 439 | 714 | +275 | 435 | −4 | 1,035 |

Kibana kept the same pid and its uptime kept growing through every step: no restarts.

![Part 2 heap and RSS](./heap_part2.png)

### Notes

- **Δ Peak and Δ After** are relative to Start. Start isn't always a quiet baseline: right after an import or the previous step, GC may not have run yet (e.g. P5 and L7-1 start at 547–575 MB). Compare **Peak** and **After** across steps rather than the deltas alone.
- **After** settles at 422–460 MB after every PR step at every size, the same level as before the step. Nothing from a request stays on the heap afterwards.
- **Time scales linearly on the PR** at about 10 s per 1,000 rules for enable and delete, and 13 s per 1,000 for disable and edit. Steps took 100–134 s at 10,000 and all still returned 200, with no `server.socketTimeout` errors.
- **The 10K delete took 98.5 s here, against 64.6 s** in an earlier single 10K delete run (2026-12-24 12:26 UTC) on the same deployment and build. That run deleted freshly imported rules after a 60 s wait. Here the rules had just been enabled, disabled and edited twice. Peak heap was similar (714 vs 671 MB).
- **RSS went over 1,024 MB** in 7 of the 11 Part 2 steps (up to 1,051 MB) without the container being killed. The real container limit is above 1,024 MB, but by how much isn't known.
- Kibana logs for the `main` restart in P5 weren't checked.
- Raw data: `part1.*.tsv` and `*.tsv` (`steps.tsv` from `/api/status`, `apm_steps.tsv` and `apm_heap.tsv` from APM, `windows.tsv` with UTC step times), and `logs/` per step. Charts come from `plot_heap.py`.

### Takeaways

1. **The PR handles every action in this bench at 10,000 rules on a 1 GB Kibana**: enable, disable, edit (plus dry run) and delete all returned 200, with no restarts.
2. **Peak heap no longer grows with the rule count.** It stays at 665–730 MB from 2,500 to 10,000 rules because the PR only holds one batch of 1,000 rules plus the streamed response. The highest peak was 730 MB in L10-1, 89% of the 824 MB limit: inside the limit, with about 94 MB to spare.
3. **RSS, not heap, is the tight resource.** The PR sat at 1,000–1,051 MB RSS for most 5K–10K steps. If the container limit is close to that, a heavier rule set (exceptions, actions, bigger queries) could get Kibana killed with heap to spare.
4. **No heap regression against `main` at 2,500 rules.** The PR's peaks are the same or lower (P3 edit −59 MB, P6 delete −32 MB).
5. **Time is mixed at 2,500 rules.** Edit is 12% faster, enable and disable are the same, and **delete is 47% slower** (35.2 vs 23.9 s), probably from three batches of fetch-then-delete against `main`'s single call. Worth a look before merge.
6. **`main` crashed on a bulk disable of 2,500 rules** (P5) instead of rejecting it with a 400 like enable. The PR returned 200 for the same request. The cause on `main` (heap 667 MB, RSS ~910 MB) is unknown until its logs are checked.
