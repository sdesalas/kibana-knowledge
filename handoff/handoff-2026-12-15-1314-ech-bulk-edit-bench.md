# Handoff: deploy PR #311244 + main to ECH via /qaf, run 3x bulk-edit bench

## Context

Steven (Kibana Security Solution / detection rules) is optimizing alerting bulk endpoints (issue #273680, epic #264906). [PR #311244](https://github.com/elastic/kibana/pull/311244) (branch `rule-bulk-actions`, checkout `/Users/sdesalas/Code/sdesalas/kibana-5th`) prefetches connectors once per batch/page (`prefetchConnectors` → `ConnectorsById`) for bulkCreate, bulkUpdate, **bulkEdit** and **bulkEditRuleParams** instead of one `actionsClient.getBulk` (ES `_mget`) per rule.

This session added the bulkEdit/bulkEditRuleParams prefetch, built a bulk-edit benchmark, ran it once locally (PR vs main), and pushed. The next agent deploys the PR image and a `main` image to ECH with `/qaf` and runs the bench 3 times on each.

## Original dialog (user instructions that still apply)

- "I care ONLY about number of Elasticsearch calls to fetch connectors (`getBulk`/`_mget`), NOT `listTypes`. Less noise please." — the metric is `Elasticsearch: POST /_mget` count per request transaction; wall-clock is secondary.
- "Notify me between steps please." — speak a notification after every step (`/Users/sdesalas/.claude/skills/notify-when-done/scripts/notify.sh "<msg mentioning kibana-5th>"`, run outside sandbox, absolute path). `run_bench.sh` already does this per step.
- "The 3 runs will be later when I'm happy with the code, we push it to the PR and deploy an ECH instance (and another for main)." — this is that later step. Code is pushed.
- Scenarios kept: **E1, E2, E3, E6**. Dropped by the user: E4 (no-actions control; "the control is running the same tests vs main") and E5 (scaling).
- bulkEnable / bulkDisable / bulkDelete are out of scope.
- Style: casual, short, honest. No code comments unless non-obvious. Don't rename things. Ask before commit/push/PR edits (user approved those only when explicitly requested).
- "Less noise": report the numbers, not process.

## Conclusions

- Local single run (1,000 enabled rules, `POST /api/detection_engine/rules/_bulk_action`, PR on `localhost:5605` vs main on `localhost:5607`, both stacks in parallel), APM `_mget` per request:

  | Scenario | PR | main |
  |---|---:|---:|
  | E1 `add_tags` | 13 | 1,089 |
  | E2 `set_rule_actions` (1 connector) | 13 | 3,077 |
  | E3 `set_investigation_fields` (bulkEditRuleParams) | 13 | 1,035 |
  | E6 `set_rule_actions` + cases system action | 13 | 2,991 (lower bound: span cap hit, 508 dropped) |

- Wall-clock gap was only 1–2.5s (PR faster) and **not conclusive** (single run, parallel on one laptop; ~1,000 `createAPIKey` grants dominate). That is why 3 clean runs on ECH are wanted.
- `_has_privileges` also drops on the PR (e.g. E2 main 3,100 → PR below 900), inferred from the saved-objects security check per `getBulk`/`_mget`.
- PR shows 11 `getBulk` for 1,000 rules at `perPage: 100` (10 pages expected) and 13 `_mget` vs 11 `getBulk`. Not investigated (possible OCC conflict retry).
- E3 on the PR still has ~2,100 `_has_privileges`, 1,045 space-doc GETs, 1,042 `resolve capabilities`. These are per-rule and unrelated to connectors.
- Verification done: Jest 7 suites / 145 tests + `prefetch_connectors.test.ts` (11 tests) pass; alerting `tsc` clean; oxfmt + oxlint clean (use `cat files | xargs node scripts/oxfmt`; zsh does not word-split `$VAR`).
- Fixtures used (no new fixtures were needed): `1000enabled.rules+connector-serverlog.ndjson` (1 `.server-log` connector, no secrets — the smtp one has empty secrets and breaks `set_rule_actions`) and `1000enabled.rules+2connectors-serverlog-cases.ndjson` (server-log + `system-connector-.cases` per rule; E6 is "2 connectors per rule", not "spread across rules").
- `_bulk_action` already produces a clean root APM transaction named `POST /api/detection_engine/rules/_bulk_action` (a wrapper txn `POST /{basePath}/{kbnPath*}` also exists; ignore it). No forced-txn patch is needed.

## Current state

- Branch `rule-bulk-actions`, HEAD **`436a9f01288b35c5d298bf8d445f7fac13ea47f8`**, pushed to `origin` (`sdesalas/kibana`), PR #311244 (draft) head matches. PR body updated with bulk edit scope + local bench table. PR title still says "bulk rule create/update" (too narrow); #273680 checklist not updated.
- **Uncommitted, local-only, do NOT commit and do NOT build from it:** `src/core/packages/http/server-internal/src/http_server.ts` (forced APM txn for `_import`) in both `kibana-5th` and `kibana-7th`. ECH images come from CI, so this does not affect them.
- Both local Kibanas (5605 PR, 5607 main) and their ES (9204, 9206) are up; rules wiped after the run.
- Bench dir (local run): `/Users/sdesalas/Code/sdesalas/kibana-5th/.knowledge/benchmarks/2026-12-15T1145.local-bench-bulk-edit-main-vs-pr311244/` with `run_bench.sh`, `env.local.sh`, `apm_counts.py`, `SUMMARY.md`, `timings.tsv`, `windows.tsv`, `logs/`, and archived aborted attempts.
- Not done: no ECH deployments exist for this yet; `getActionIds` follow-up questions from reviewers not yet seen.

## Next session focus

Deploy two ECH clusters with `/qaf`, then run the bulk-edit bench 3 times against each and report medians + `_mget` counts. Follow the /qaf rules: **auth is Steven's job** (if a command 401s, tell him the Auth steps and wait), **ask before resolving images**, **ask before cleanup**.

### 1. Resolve images (ask Steven to confirm each before create)

- **PR image:** `docker.elastic.co/kibana-ci/kibana-cloud-pr:<stack>-<sha>` (note `-pr` repo). The tag SHA is whatever Buildkite built, which can lag head. Target commit is `436a9f01288b`; get the real image string from the PR's Buildkite cloud step (`bk` CLI) and `docker manifest inspect` it. If the cloud image for `436a9f01288b` is not built yet, say so and wait; do not construct a `kibana-cloud` + head SHA tag.
- **main image:** latest snapshot from the Artifacts API (`kibana-cloud:<SNAP>-<sha>`, see /qaf §4). Train is `9.7.0-SNAPSHOT` (local indices are `.kibana_9.7.0`); confirm with the API. Use the same stack version for both deployments.
- **Fairness:** same plan, region, stack version, autoscaling/SSO flags for both; only name and image differ. The PR image's base `main` commit is `c759e4d6dc09`; the main image will be newer. Mention that drift in the summary.

### 2. Create deployments

- Plan on disk: `~/.qaf/config/cloud_plans/sdesalas3_security_oom_testing.yml`. Already has `elastic.apm.*` pointing at the monitoring cluster `monitoring-cluster-for-local-kibana-develop-d7b1ce` (us-west2, the same one used locally), `transactionMaxSpans: 15000`, `environment: {{ deployment_name }}`. Re-confirm the `serverUrl` is still live.
- Use `--environment production --region gcp-us-west2 --no-autoscaling --no-sso` and add `--no-snapshot-repo` if Vault is not logged in. Suggested names: `bulkedit-pr311244-436a9f0` and `bulkedit-main-<shortsha>`. The name becomes `service.environment` in APM.
- After create: `describe` each, check the build hash matches the image.
- ECH Kibana has **no `/kbn` base path**; use the URL from `describe`.

### 3. Point the bench at ECH

- Copy the bench dir pattern: create `kibana-5th/.knowledge/benchmarks/<UTC stamp>.ech-bench-bulk-edit-main-vs-pr311244/`, copy `run_bench.sh` from the local bench dir, change `BENCH_LABEL`, keep `export PARALLEL_ENV_FILE="${RESULTS}/env.ech.sh"`.
- Write `env.ech.sh` with `TARGETS=( "elastic:<password>|https://<pr-kibana-url>" "elastic:<password>|https://<main-kibana-url>" )`. Get credentials from `qaf elastic-cloud deployments describe <name> --show-credentials` in the terminal; **never commit or paste passwords**, never invent them. Keep `env.ech.sh` out of git.
- Check both are up: `PARALLEL_ENV_FILE=… kibana-knowledge/scripts/bulk-primitives/check_instances.sh`.
- Run 3 times: `RUN=r1 ./run_bench.sh`, then `r2`, `r3`. Use a **new results dir per run** (or make `RESULTS` per-run) so `timings.tsv`/`windows.tsv` aren't overwritten. `RUN` is baked into the edits (`RUN_ID=${RUN}-<step>`) so edits are never no-ops. Each run does: wipe → seed serverlog fixture → E1/E2/E3 → seed 2-connector fixture → E6 → wipe. Notifies after every step.
- Both clusters are independent, so running PR and main in parallel (as the scripts do) is fine on ECH. Keep the 5s gap between steps so APM transactions don't overlap per cluster.
- Check E-step logs: HTTP 200 and `"success":true,"rules_count":1000` in the response preview. If a step fails, stop and tell Steven.

### 4. APM analysis (monitoring cluster, creds in `~/config/apm.creds`, read-only `agent` user; the local ES on 9204/9206 has no APM data)

- Skill: `/Users/sdesalas/Code/sdesalas/kibana-knowledge/skills/apm-investigation/SKILL.md`. Scripts in its `scripts/` dir (`es_api.py` loads creds).
- `apm_counts.py` in the local bench dir has **hard-coded trace IDs**; generalize it to find transactions by `service.environment == <deployment name>`, `transaction.name == "POST /api/detection_engine/rules/_bulk_action"` and the `windows.tsv` windows (`find_transactions.py --path _bulk_action --environment <name> --from … --to …` also works). Report per scenario and run: txn duration, `span_count.started/dropped`, count of `Elasticsearch: POST /_mget`, `actionsClient.getBulk`, `_has_privileges`.
- Warn on dropped spans (>100) per side; E6 main hit the 10,000 cap locally. Plan cap is 15,000 which may still be tight for E6 main (~10k+ spans).
- Expected: PR ≈ 13 `_mget` constant, main ≈ 1,000–3,000. If PR deviates (esp. 11 vs 10 `getBulk`), look at the trace for OCC retries.

### 5. Deliver

- `SUMMARY.md` in the new bench dir, modeled on `.../2026-12-15T1145.local-bench-bulk-edit-main-vs-pr311244/SUMMARY.md`: wall-clock table (3 runs + median per scenario/side), `_mget` table, caveats (image drift, dropped spans, ECH noisy neighbours).
- Wall-clock: only claim a speedup if the median beats run-to-run spread; otherwise say inconclusive.
- Then **ask Steven** before: updating the PR description with ECH numbers, posting to #273680, or removing deployments (`remove` shuts down ECH and stops billing; `deregister` only forgets). Do not clean up unprompted.

## Suggested skills

- `/qaf` — create/describe/remove ECH deployments, image resolution, auth guidance.
- `/apm-investigation` (kibana-knowledge skill) — find the `_bulk_action` transactions and rank/compare spans.
- `/notify-when-done` — spoken notification between steps (already wired into `run_bench.sh`).
- `/kbn-github` — `gh`/`bk` use for the PR's Buildkite cloud image and any PR/issue edits (prefer `gh pr view`/`gh issue view` over `gh api`).

## Artifacts

- PR: https://github.com/elastic/kibana/pull/311244 · issue https://github.com/elastic/kibana/issues/273680 · epic note https://github.com/elastic/kibana/issues/264906#issuecomment-6688284635
- Commit: `436a9f01288b35c5d298bf8d445f7fac13ea47f8` on `sdesalas/kibana` `rule-bulk-actions`
- Local bench dir: `/Users/sdesalas/Code/sdesalas/kibana-5th/.knowledge/benchmarks/2026-12-15T1145.local-bench-bulk-edit-main-vs-pr311244/` (`SUMMARY.md`, `run_bench.sh`, `apm_counts.py`)
- Earlier import bench (B1/B2, same stacks): `/Users/sdesalas/Code/sdesalas/kibana-5th/.knowledge/benchmarks/2026-12-15T0944.local-bench-main-vs-pr311244-forced-txn/SUMMARY.md`
- Bench scripts: `/Users/sdesalas/Code/sdesalas/kibana-knowledge/scripts/bulk-primitives/` (`parallel_bulk_edit.sh` with `SCENARIO=E1|E2|E3|E6`, `parallel_bulk_action.sh`, `parallel_import_rules.sh`, `check_instances.sh`)
- Fixtures: `/Users/sdesalas/Code/sdesalas/kibana-knowledge/data/rules-import/` (`1000enabled.rules+connector-serverlog.ndjson`, `1000enabled.rules+2connectors-serverlog-cases.ndjson`)
- Runbook: `/Users/sdesalas/Code/sdesalas/kibana-knowledge/guides/detection_rule_wall_bench.md`
- Tradeoff doc: `/Users/sdesalas/Code/sdesalas/kibana-knowledge/reports/bulk-create-rules/2026-06-17.bulk-validate-actions-tradeoffs.md`
- Implementation: `x-pack/platform/plugins/shared/alerting/server/rules_client/lib/prefetch_connectors.ts` and `rules_client/common/bulk_edit/bulk_edit_rules_occ.ts` (in `kibana-5th`)
- QAF plan: `~/.qaf/config/cloud_plans/sdesalas3_security_oom_testing.yml`; APM creds `~/config/apm.creds`

