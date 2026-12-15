# Connector prefetch: main vs PR #311244 on Elastic Cloud Hosted (ECH)

Compares `main` against PR [#311244](https://github.com/elastic/kibana/pull/311244) on two ECH deployments. The same six requests were run 3 times against each. Ticket: [#273680](https://github.com/elastic/kibana/issues/273680).

## Background

When many detection rules are created, updated or edited in one request, Kibana loads each rule's action connectors (for example the email or server-log connector a rule notifies through) once per rule, up to 3 times per rule, via `actionsClient.getBulk`. Each call is one Elasticsearch `POST /_mget`, so 1,000 rules sharing a connector cost 1,000-3,000 identical lookups in a single request.

The PR loads the connectors once per batch (imports) or once per 100-rule page (bulk edit) and reuses them for every rule.

## What is measured

- **`_mget`:** number of `Elasticsearch: POST /_mget` spans in the request's Elastic APM transaction. This is the number of connector fetches, and it is what the PR targets. Median of 3 runs.
- **Wall-clock:** how long the request took end to end, measured by curl (`time_total`). Secondary: it may not move much even when lookups drop. Median of 3 runs, range in brackets.

## Scenarios

Each scenario is one request touching 1,000 detection rules, sent to both deployments at the same time.

| # | Scenario |
|---|---|
| 1 | Import → Create 1,000 enabled rules + 1 connector. |
| 2 | Import → Overwrite the same 1,000 rules, now with 2 actions each (connector + cases). |
| 3 | Bulk edit 1,000 rules → add a tag. |
| 4 | Bulk edit 1,000 rules → set the rules' actions to 1 shared connector (`set_rule_actions`). |
| 5 | Bulk edit 1,000 rules → set investigation fields (`set_investigation_fields`, a rule parameter, not actions). |
| 6 | Bulk edit 1,000 rules → set 2 actions: the shared connector + the built-in Cases action (`set_rule_actions`). |

| Endpoint | Scenarios | `RulesClient` method changed by the PR |
|---|---|---|
| `POST /api/detection_engine/rules/_import?overwrite=true&overwrite_exceptions=true&overwrite_action_connectors=true` | 1, 2 | `bulkCreateRules` (1), `bulkUpdateRules` (2) |
| `POST /api/detection_engine/rules/_bulk_action` with `action: edit` | 3, 4, 5, 6 | `bulkEditRules` (3, 4, 6), `bulkEditRuleParams` (5) |

- Scenarios 3 and 5 don't change actions, but the rules already have one, so connectors are still loaded when each rule is rebuilt.
- The run number (r1, r2, r3) is put in the tag, field name and action message of every edit, so each edit really changes the rules and is never a no-op.

## Starting state and fixtures

Rule files are in the `kibana-knowledge` repo under [`data/rules-import/`](https://github.com/sdesalas/kibana-knowledge/tree/main/data/rules-import), 1,000 enabled rules each. Each file also contains the connector its rules use.

| File | Used for | Actions per rule |
|---|---|---|
| [`1000enabled.rules+connector-email-smtp.ndjson`](https://github.com/sdesalas/kibana-knowledge/blob/main/data/rules-import/1000enabled.rules%2Bconnector-email-smtp.ndjson) | 1 (the import itself) | email |
| [`1000enabled.rules+2connectors-email-smtp-cases.ndjson`](https://github.com/sdesalas/kibana-knowledge/blob/main/data/rules-import/1000enabled.rules%2B2connectors-email-smtp-cases.ndjson) | 2 (the import itself) | email + cases |
| [`1000enabled.rules+connector-serverlog.ndjson`](https://github.com/sdesalas/kibana-knowledge/blob/main/data/rules-import/1000enabled.rules%2Bconnector-serverlog.ndjson) | loaded as the starting rules for 3-5 | server-log |
| [`1000enabled.rules+2connectors-serverlog-cases.ndjson`](https://github.com/sdesalas/kibana-knowledge/blob/main/data/rules-import/1000enabled.rules%2B2connectors-serverlog-cases.ndjson) | loaded as the starting rules for 6 | server-log + cases |

The edit scenarios start from server-log rules because the email connector in the scenario 1 and 2 files has empty secrets, which bulk edit rejects when validating actions. Loading the starting rules is not timed.

Order within each run: delete all rules and exception lists, scenarios 1 and 2, load the starting rules for 3-5 (deleting existing rules first), scenarios 3, 4 and 5, load the starting rules for 6 over them, scenario 6, delete all rules. Steps are 5s apart so their APM transactions don't overlap.

## Setup

| Side | Deployment | Kibana build |
|---|---|---|
| PR | `sdesalas-pr-311244-bulk-prefetch-connectors` | PR head `b2631e12f64d` (image `kibana-cloud-pr:9.7.0-SNAPSHOT-b2631e12…`) |
| main | `main-at-0acd4dd` | `main` at `0acd4dd2ad0f`, committed 2026-12-14 21:38 UTC (image `kibana-cloud:9.7.0-SNAPSHOT-0acd4dd2…`) |

- Same size and settings: region `gcp-us-west2`, stack `9.7.0-SNAPSHOT`, no autoscaling, no SSO. Only the name and the Kibana image differ.
- Both deployments send Elastic APM traces to one shared monitoring cluster, tagged with the deployment name (`service.environment`). APM drops spans beyond `transactionMaxSpans` (15,000 here; never reached). Spans can also fail to reach Elasticsearch: every trace is complete except scenario 2 on main, where 361-822 of about 10,500 spans (3-8%) were never indexed in each run. Main's scenario 2 `_mget` count is therefore a lower bound.
- Every request in every run returned HTTP 200 with the expected result: scenario 1 created 1,000 rules, scenario 2 updated 1,000, each edit changed 1,000, none failed.

## Results

| # | Scenario | PR (s) | main (s) | Faster by | `_mget` PR | `_mget` main |
|---:|---|---:|---:|---|---:|---:|
| 1 | Import: create 1,000 | 19.3 (17.4-19.8) | 21.3 (20.9-22.4) | 1.9s (9%) | 17 | 2,012 |
| 2 | Import: overwrite 1,000 | 38.1 (36.2-40.8) | 41.8 (41.7-41.8) | 3.6s (9%) | 20 | 1,916 (lower bound) |
| 3 | Edit: add tag | 20.1 (19.1-23.4) | 20.9 (20.0-21.4) | noise | 13 | 1,031 |
| 4 | Edit: set 1 action | 22.6 (22.2-24.9) | 30.7 (29.0-31.2) | 8.0s (26%) | 13 | 3,218 |
| 5 | Edit: investigation fields | 28.3 (27.7-33.0) | 30.0 (29.7-30.4) | noise | 13 | 1,066 |
| 6 | Edit: set 2 actions | 25.3 (25.0-26.3) | 33.8 (33.1-35.2) | 8.5s (25%) | 13 | 3,239 |

"Faster by" is only filled in when the PR's slowest run beats main's fastest run. Otherwise the gap is inside the run-to-run spread and is shown as "noise".

## Reading

- **Clear win:** setting actions on 1,000 rules (scenarios 4 and 6). About 8s faster (25%), in every run.
- **Small but consistent:** imports (scenarios 1 and 2), 2-4s (9%). Scenario 1's margin is thin: the PR's slowest run was 19.8s, main's fastest 20.9s.
- **No claim:** adding a tag (scenario 3) and editing investigation fields (scenario 5). The gaps (0.7s and 1.7s) are inside the spread; one scenario 5 run on the PR took 33.0s.
- **Why wall-clock moves less than `_mget`:** connector lookups no longer scale with the number of rules (1,000-3,000 calls on main, 13-20 on the PR), but each request still creates one API key per rule (about 1,000 per request) and does other per-rule work this PR doesn't touch, such as privilege checks (`POST /_security/user/_has_privileges`, still 1,080 in scenario 1 and 2,176 in scenario 5 on the PR).

## APM waterfalls (run 3)

Static copies of the Elastic APM trace for each request in run 3, as timelines of every span (Elasticsearch calls, API-key creation, and so on). They open in any browser and don't need access to the monitoring cluster. Filter by span name (e.g. `_mget`) to see where connectors are fetched. Index of all pages: [kibana-knowledge on GitHub Pages](https://sdesalas.github.io/kibana-knowledge/benchmarks/published/2026-12-15T1513.ech-bench-bulk-edit-main-vs-pr311244/index.html).

All Δ = PR − main. Negative = fewer spans on the PR. **Spans** = `transaction.span_count.started`. Each `trace.id` links to the transaction in the [monitoring Kibana](https://monitoring-cluster-for-local-kibana-develop-d7b1ce.kb.us-west2.gcp.elastic-cloud.com) (needs access); 📊 opens a static waterfall.

| # | Step | main spans | PR spans | Δ spans | main `trace.id` | PR `trace.id` | main 📊 | PR 📊 |
|---|---|---:|---:|---:|---|---|---|---|
| 1 | Import: create 1,000 | 8,282 | 4,302 | **−3,980** | [`37abed0e8cc8a4b0176fb30fac043790`](https://monitoring-cluster-for-local-kibana-develop-d7b1ce.kb.us-west2.gcp.elastic-cloud.com/app/apm/services/kibana/transactions/view?anomalyThreshold=major&comparisonEnabled=true&environment=ENVIRONMENT_ALL&kuery=&latencyAggregationType=avg&offset=1d&rangeFrom=2026-12-15T15%3A50%3A00.000Z&rangeTo=2026-12-15T16%3A05%3A00.000Z&serviceGroup=&showCriticalPath=&transactionType=request&transactionName=POST+%2Fapi%2Fdetection_engine%2Frules%2F_import&traceId=37abed0e8cc8a4b0176fb30fac043790&transactionId=086169550f2ddfb1) | [`c9f9e5832e17a5e1e32fe0ec0eb87b4f`](https://monitoring-cluster-for-local-kibana-develop-d7b1ce.kb.us-west2.gcp.elastic-cloud.com/app/apm/services/kibana/transactions/view?anomalyThreshold=major&comparisonEnabled=true&environment=ENVIRONMENT_ALL&kuery=&latencyAggregationType=avg&offset=1d&rangeFrom=2026-12-15T15%3A50%3A00.000Z&rangeTo=2026-12-15T16%3A05%3A00.000Z&serviceGroup=&showCriticalPath=&transactionType=request&transactionName=POST+%2Fapi%2Fdetection_engine%2Frules%2F_import&traceId=c9f9e5832e17a5e1e32fe0ec0eb87b4f&transactionId=6de4ec73783f9d0c) | [📊](https://sdesalas.github.io/kibana-knowledge/benchmarks/published/2026-12-15T1513.ech-bench-bulk-edit-main-vs-pr311244/apm/01-b1-import-create.main.html) | [📊](https://sdesalas.github.io/kibana-knowledge/benchmarks/published/2026-12-15T1513.ech-bench-bulk-edit-main-vs-pr311244/apm/01-b1-import-create.pr.html) |
| 2 | Import: overwrite 1,000 | 10,512¹ | 5,467 | **−5,045** | [`6cedd5ab64cb821feb241c6665f2bf67`](https://monitoring-cluster-for-local-kibana-develop-d7b1ce.kb.us-west2.gcp.elastic-cloud.com/app/apm/services/kibana/transactions/view?anomalyThreshold=major&comparisonEnabled=true&environment=ENVIRONMENT_ALL&kuery=&latencyAggregationType=avg&offset=1d&rangeFrom=2026-12-15T15%3A50%3A00.000Z&rangeTo=2026-12-15T16%3A05%3A00.000Z&serviceGroup=&showCriticalPath=&transactionType=request&transactionName=POST+%2Fapi%2Fdetection_engine%2Frules%2F_import&traceId=6cedd5ab64cb821feb241c6665f2bf67&transactionId=fef9188a780505b2) | [`dc3554da887c2e0c039af511b720a3fa`](https://monitoring-cluster-for-local-kibana-develop-d7b1ce.kb.us-west2.gcp.elastic-cloud.com/app/apm/services/kibana/transactions/view?anomalyThreshold=major&comparisonEnabled=true&environment=ENVIRONMENT_ALL&kuery=&latencyAggregationType=avg&offset=1d&rangeFrom=2026-12-15T15%3A50%3A00.000Z&rangeTo=2026-12-15T16%3A05%3A00.000Z&serviceGroup=&showCriticalPath=&transactionType=request&transactionName=POST+%2Fapi%2Fdetection_engine%2Frules%2F_import&traceId=dc3554da887c2e0c039af511b720a3fa&transactionId=624b6563468080ca) | [📊](https://sdesalas.github.io/kibana-knowledge/benchmarks/published/2026-12-15T1513.ech-bench-bulk-edit-main-vs-pr311244/apm/02-b2-import-overwrite.main.html) | [📊](https://sdesalas.github.io/kibana-knowledge/benchmarks/published/2026-12-15T1513.ech-bench-bulk-edit-main-vs-pr311244/apm/02-b2-import-overwrite.pr.html) |
| 3 | Edit: add tag | 4,213 | 2,190 | **−2,023** | [`e33ab4d9236a4d59fb05991da3382f70`](https://monitoring-cluster-for-local-kibana-develop-d7b1ce.kb.us-west2.gcp.elastic-cloud.com/app/apm/services/kibana/transactions/view?anomalyThreshold=major&comparisonEnabled=true&environment=ENVIRONMENT_ALL&kuery=&latencyAggregationType=avg&offset=1d&rangeFrom=2026-12-15T15%3A50%3A00.000Z&rangeTo=2026-12-15T16%3A05%3A00.000Z&serviceGroup=&showCriticalPath=&transactionType=request&transactionName=POST+%2Fapi%2Fdetection_engine%2Frules%2F_bulk_action&traceId=e33ab4d9236a4d59fb05991da3382f70&transactionId=c12e91e7c3b5baa3) | [`58a1f6b69d82e8e474cf2c349fb972a2`](https://monitoring-cluster-for-local-kibana-develop-d7b1ce.kb.us-west2.gcp.elastic-cloud.com/app/apm/services/kibana/transactions/view?anomalyThreshold=major&comparisonEnabled=true&environment=ENVIRONMENT_ALL&kuery=&latencyAggregationType=avg&offset=1d&rangeFrom=2026-12-15T15%3A50%3A00.000Z&rangeTo=2026-12-15T16%3A05%3A00.000Z&serviceGroup=&showCriticalPath=&transactionType=request&transactionName=POST+%2Fapi%2Fdetection_engine%2Frules%2F_bulk_action&traceId=58a1f6b69d82e8e474cf2c349fb972a2&transactionId=aae6ad6c59a8bdda) | [📊](https://sdesalas.github.io/kibana-knowledge/benchmarks/published/2026-12-15T1513.ech-bench-bulk-edit-main-vs-pr311244/apm/03-e1-edit-add-tag.main.html) | [📊](https://sdesalas.github.io/kibana-knowledge/benchmarks/published/2026-12-15T1513.ech-bench-bulk-edit-main-vs-pr311244/apm/03-e1-edit-add-tag.pr.html) |
| 4 | Edit: set 1 action | 8,690 | 2,191 | **−6,499** | [`73a8243d0d70a5bd340bc1c8b41952e0`](https://monitoring-cluster-for-local-kibana-develop-d7b1ce.kb.us-west2.gcp.elastic-cloud.com/app/apm/services/kibana/transactions/view?anomalyThreshold=major&comparisonEnabled=true&environment=ENVIRONMENT_ALL&kuery=&latencyAggregationType=avg&offset=1d&rangeFrom=2026-12-15T15%3A50%3A00.000Z&rangeTo=2026-12-15T16%3A05%3A00.000Z&serviceGroup=&showCriticalPath=&transactionType=request&transactionName=POST+%2Fapi%2Fdetection_engine%2Frules%2F_bulk_action&traceId=73a8243d0d70a5bd340bc1c8b41952e0&transactionId=52059e20b4752928) | [`d2dc379b9f0845235fd0557bde57b487`](https://monitoring-cluster-for-local-kibana-develop-d7b1ce.kb.us-west2.gcp.elastic-cloud.com/app/apm/services/kibana/transactions/view?anomalyThreshold=major&comparisonEnabled=true&environment=ENVIRONMENT_ALL&kuery=&latencyAggregationType=avg&offset=1d&rangeFrom=2026-12-15T15%3A50%3A00.000Z&rangeTo=2026-12-15T16%3A05%3A00.000Z&serviceGroup=&showCriticalPath=&transactionType=request&transactionName=POST+%2Fapi%2Fdetection_engine%2Frules%2F_bulk_action&traceId=d2dc379b9f0845235fd0557bde57b487&transactionId=7e9ef181341576be) | [📊](https://sdesalas.github.io/kibana-knowledge/benchmarks/published/2026-12-15T1513.ech-bench-bulk-edit-main-vs-pr311244/apm/04-e2-edit-set-1-action.main.html) | [📊](https://sdesalas.github.io/kibana-knowledge/benchmarks/published/2026-12-15T1513.ech-bench-bulk-edit-main-vs-pr311244/apm/04-e2-edit-set-1-action.pr.html) |
| 5 | Edit: investigation fields | 6,479 | 4,408 | **−2,071** | [`8326b381b7ab025364c3a630fae1cc15`](https://monitoring-cluster-for-local-kibana-develop-d7b1ce.kb.us-west2.gcp.elastic-cloud.com/app/apm/services/kibana/transactions/view?anomalyThreshold=major&comparisonEnabled=true&environment=ENVIRONMENT_ALL&kuery=&latencyAggregationType=avg&offset=1d&rangeFrom=2026-12-15T15%3A50%3A00.000Z&rangeTo=2026-12-15T16%3A05%3A00.000Z&serviceGroup=&showCriticalPath=&transactionType=request&transactionName=POST+%2Fapi%2Fdetection_engine%2Frules%2F_bulk_action&traceId=8326b381b7ab025364c3a630fae1cc15&transactionId=46dd724730771242) | [`e5fb0d4b3343ad99430a9213f960f76e`](https://monitoring-cluster-for-local-kibana-develop-d7b1ce.kb.us-west2.gcp.elastic-cloud.com/app/apm/services/kibana/transactions/view?anomalyThreshold=major&comparisonEnabled=true&environment=ENVIRONMENT_ALL&kuery=&latencyAggregationType=avg&offset=1d&rangeFrom=2026-12-15T15%3A50%3A00.000Z&rangeTo=2026-12-15T16%3A05%3A00.000Z&serviceGroup=&showCriticalPath=&transactionType=request&transactionName=POST+%2Fapi%2Fdetection_engine%2Frules%2F_bulk_action&traceId=e5fb0d4b3343ad99430a9213f960f76e&transactionId=6964e12feef6926e) | [📊](https://sdesalas.github.io/kibana-knowledge/benchmarks/published/2026-12-15T1513.ech-bench-bulk-edit-main-vs-pr311244/apm/05-e3-edit-investigation-fields.main.html) | [📊](https://sdesalas.github.io/kibana-knowledge/benchmarks/published/2026-12-15T1513.ech-bench-bulk-edit-main-vs-pr311244/apm/05-e3-edit-investigation-fields.pr.html) |
| 6 | Edit: set 2 actions | 10,887 | 3,272 | **−7,615** | [`c3fad00d1bf6c1e4fb8e605330238080`](https://monitoring-cluster-for-local-kibana-develop-d7b1ce.kb.us-west2.gcp.elastic-cloud.com/app/apm/services/kibana/transactions/view?anomalyThreshold=major&comparisonEnabled=true&environment=ENVIRONMENT_ALL&kuery=&latencyAggregationType=avg&offset=1d&rangeFrom=2026-12-15T15%3A50%3A00.000Z&rangeTo=2026-12-15T16%3A05%3A00.000Z&serviceGroup=&showCriticalPath=&transactionType=request&transactionName=POST+%2Fapi%2Fdetection_engine%2Frules%2F_bulk_action&traceId=c3fad00d1bf6c1e4fb8e605330238080&transactionId=1853f40f10924e5a) | [`13b1913ce7b17b03cd552491de79ffeb`](https://monitoring-cluster-for-local-kibana-develop-d7b1ce.kb.us-west2.gcp.elastic-cloud.com/app/apm/services/kibana/transactions/view?anomalyThreshold=major&comparisonEnabled=true&environment=ENVIRONMENT_ALL&kuery=&latencyAggregationType=avg&offset=1d&rangeFrom=2026-12-15T15%3A50%3A00.000Z&rangeTo=2026-12-15T16%3A05%3A00.000Z&serviceGroup=&showCriticalPath=&transactionType=request&transactionName=POST+%2Fapi%2Fdetection_engine%2Frules%2F_bulk_action&traceId=13b1913ce7b17b03cd552491de79ffeb&transactionId=3287e8f53d377324) | [📊](https://sdesalas.github.io/kibana-knowledge/benchmarks/published/2026-12-15T1513.ech-bench-bulk-edit-main-vs-pr311244/apm/06-e4-edit-set-2-actions.main.html) | [📊](https://sdesalas.github.io/kibana-knowledge/benchmarks/published/2026-12-15T1513.ech-bench-bulk-edit-main-vs-pr311244/apm/06-e4-edit-set-2-actions.pr.html) |

¹ Main's scenario 2 trace is missing 523 spans that were started but never indexed (see Setup); the page shows a warning banner.

Durations are on the pages themselves. They are server-side APM times, so they run 1-2s under the curl times above.

## Caveats

- The two deployments ran at the same time, so noisy neighbours on ECH are possible. 3 runs is a small sample.
- The `main` build is 9 commits older than the commit the PR branch is based on (`c759e4d6dc09`). One of those commits touches connector specs, unrelated to this change.

## Reproducing

Scripts are in the `kibana-knowledge` repo under `scripts/bulk-primitives/`: `parallel_import_rules.sh` (scenarios 1, 2), `parallel_bulk_edit.sh` with `SCENARIO=E1`, `E2`, `E3` or `E6` for scenarios 3, 4, 5 and 6, `parallel_bulk_action.sh` (deletes). Each sends the same request to every Kibana listed in its env file.
