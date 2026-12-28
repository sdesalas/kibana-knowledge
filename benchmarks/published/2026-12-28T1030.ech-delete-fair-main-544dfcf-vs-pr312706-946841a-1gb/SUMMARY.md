## Like-for-like rule `delete` on 1 GB ECH: `main` vs PR #312706

In the [bulk action batching bench](https://github.com/sdesalas/kibana-knowledge/blob/main/guides/bulk_action_batching_bench.md), step P6 deletes 2,500 rules on both stacks, and the PR took 35–36 s against 20–24 s on `main`. That comparison wasn't like for like. Earlier steps enable then disable all 2,500 rules on the PR, but `main` rejects (P4) or crashes on (P5) those requests, so only 1,000 of its rules were ever enabled.

That matters because of what a delete has to clean up:

- A rule imported disabled and never enabled has no API key and no scheduled task: `resolveRuleAPIKey` returns no key when `enabled` is false.
- Enabling a rule mints an API key and schedules a task. Disabling keeps both (`apiKey` is left as is, and `scheduledTaskId` stays when it equals the rule id).
- Deleting a rule with a key marks the key for invalidation, removes its task, and reads the task to untrack its alerts (`untrackRuleAlerts` returns early when there's no `scheduledTaskId`).

This run deletes rules in the same state on both stacks.

| Stack | Deployment | Kibana build |
|---|---|---|
| `main` | `main-at-544dfcf` | [`544dfcf10386`](https://github.com/elastic/kibana/commit/544dfcf103869a13be24bcd4292821abcf4c024d) |
| PR | `sdesalas.pr.312706.bulk-batch` | [PR #312706](https://github.com/elastic/kibana/pull/312706) @ [`946841a92214`](https://github.com/elastic/kibana/commit/946841a92214c267b52de0922f8bdd3fa917c063) |

Both are 1 GB Kibanas (V8 heap limit 824 MB) in `gcp-us-west2`, on the same plan. Each step is one `POST /api/detection_engine/rules/_bulk_action` with an empty `query` (all rules), sent to both stacks at the same time. Run window: 2026-12-28 10:30–10:35 UTC. Heap and RSS come from Kibana's APM agent every 500 ms (Start: median heap in the 10 s before; Peak: highest during the step; RSS: highest during the step). The span breakdown comes from the APM trace of each request.

### TL/DR

**`delete` takes the same time on `main` and the PR when the rules are in the same state**: 17.1 vs 17.3 s for 2,500 never-enabled rules, and 16.6 vs 16.6 s for 1,000 rules that were enabled then disabled. The traces match too. The gap in the bench's P6 came from the PR deleting rules with API keys and tasks, while most of `main`'s rules had none.

### Results

| # | Step | Rules | Time `main` → PR (s) | Peak heap `main` → PR (MB) | RSS peak `main` → PR (MB) |
|---|------|------:|---|---|---|
| T1 | `delete` all, never enabled | 2,500 | 17.1 → 17.3 | 686 → 666 | 955 → 937 |
| T2a | `enable` all | 1,000 | 12.8 → 11.9 | 661 → 649 | 941 → 945 |
| T2b | `disable` all | 1,000 | 15.3 → 13.7 | 670 → 617 | 964 → 917 |
| T2 | `delete` all, enabled then disabled | 1,000 | 16.6 → 16.6 | 643 → 663 | 927 → 928 |

Every request returned 200, with the expected rule count, and neither Kibana restarted.

### Where the time goes (APM traces)

| | T1 `main` | T1 PR | T2 `main` | T2 PR |
|---|---|---|---|---|
| Request (server side) | 16.0 s | 15.8 s | 15.2 s | 15.2 s |
| Fetching rules | 0.9 s, one query | 1.5 s, 3 batches by id | 0.6 s | 0.6 s |
| Alerting `bulkDeleteRules` calls | 5.1 + 4.9 + 2.0 s | 4.6 + 4.4 + 2.6 s | 13.3 s | 13.2 s |
| Of which: mark API keys for invalidation | – | – | 2.1 s | 2.3 s |
| Of which: untrack alerts (1,000 task reads) | – | – | 3.4 s | 3.4 s |

Both stacks make one alerting delete call per 1,000 rules: `main` already splits deletes into chunks of 1,000 in `bulk_delete_rules.ts`, which the PR doesn't change. The PR fetches each batch by id instead of all rules at once, which adds ~0.6 s in total here.

### Takeaways

1. **No `delete` slowdown in the PR.** With rules in the same state, time, heap and the trace breakdown match `main`.
2. **Rule state drives `delete` time.** 1,000 rules with keys and tasks take as long to delete as 2,500 rules without: ~13 ms per rule against ~5 ms. Most of the extra goes on API key invalidation and untracking alerts.
3. **The bench's P6 overstates the PR's delete time.** It compares rules with keys on the PR against mostly key-less rules on `main`. Read P6 as a pass/fail and memory step, not a timing comparison.

Raw data: `steps.tsv`, `heap.tsv`, `windows.tsv`, `timings.tsv`, `apm_steps.tsv`, `apm_heap.tsv` and `logs/`.
