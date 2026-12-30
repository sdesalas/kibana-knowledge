# Agent runbook: rule bulk action batching bench, with `main` at the large sizes (main vs PR #312706, 1 GB ECH)

A one-off variant of the [bulk action batching bench](./bulk_action_batching_bench.md). The standard bench runs Part 2 (5,000 to 10,000 rules) on the PR alone. This variant sends `main` the same Part 2 requests, to show how it refuses or crashes at those sizes. It adds `safe_wipe` and `wait_ready` to the driver so the run survives `main`'s restarts. Use the standard guide for regular runs.

Self-contained. An agent with only this file can deploy (or reuse) two 1 GB ECH Kibanas, generate the fixtures, run every scenario, and write `SUMMARY.md`. Every script it needs is in this file as a template.

Do **not** invent credentials. Do **not** commit `env.*.sh`, passwords or raw logs.

Shell against ECH / QAF: request Cursor tool permission **`all`** (the sandbox blocks cloud).

---

## Goal

[PR #312706](https://github.com/elastic/kibana/pull/312706) (issue [#304647](https://github.com/elastic/kibana/issues/304647)) changes `POST /api/detection_engine/rules/_bulk_action` to resolve rule ids first and then process rules in batches of 1,000. On `main`, a bulk delete of ~4,000+ rules runs a 1 GB Kibana out of heap and restarts it.

This bench answers two questions:

1. **No regression:** at sizes `main` can handle, is the PR as fast as `main`, and does it use no more heap?
2. **New limits:** how far can the PR go (5,000 → 7,500 → 10,000 rules) on 1 GB before it slows down badly, times out or runs out of heap? `main` runs the same steps, so each size shows what `main` does with the same request: reject it, restart, or survive.

Per step it records wall time, HTTP status, rule count, whether Kibana restarted, and heap and RSS from Kibana's APM agent sampled every 500 ms (heap before, peak heap, heap after and peak RSS).

Expect ~15 minutes for Part 1 and ~55–80 minutes for Part 2 on ECH (seeding a 2,500-rule part takes ~20 s; the 10,000-rule steps take ~100–135 s each; `main`'s restarts and chunked wipes add the rest).

---

## Scenarios — what we measure and why

### Limits this PR changes

| Action | Limit on `main` | Limit with the PR |
|---|---|---|
| `delete` | 10,000, but OOMs on 1 GB from ~4,000 | 10,000 |
| `enable` / `disable` | 1,000 (alerting rejects more ids in one call) | 10,000 (alerting gets ≤ 1,000 per batch) |
| `edit` | 2,000 | 10,000 |

All actions select rules with a `query`. Requests with `ids` are capped at 1,000 ids for every action, so they can't test these sizes. `duplicate`, `export` and `run` are left out: their limits didn't change, and `duplicate` grows the rule set, which makes the `main` side crash on cleanup. `fill_gaps` runs once, in Part 1, on 100 rules: the UI refuses to fill gaps for more than 100 enabled rules at once.

### Part 1 — like-for-like at 2,500 rules (both stacks)

2,500 is below where `main` runs out of heap on delete (~4,000), so both stacks survive and can be compared. Every step stays within `main`'s caps (1,000 for enable and disable, 2,000 for edit), and both stacks act on rules in the same state, so time and heap compare like for like.

Rule state matters most for delete. A rule imported disabled and never enabled has no API key and no scheduled task. Enabling it creates both, and disabling keeps both. Deleting a rule that has them also marks the key for invalidation, removes the task and reads it to untrack alerts, which a never-enabled rule skips. A filled gap adds a backfill to the rule, which delete also removes. P5 deletes a realistic mix: 1,000 rules that were enabled (100 of them with gaps filled), and 1,500 that never ran. P6 deletes the same 2,500 rules re-imported fresh, so P5 minus P6 is the cost of rule state.

| # | Step | Rules | Why it exists |
|---|---|---|---|
| – | Import part 1, disabled, then wait 30 s | 2,500 | Untimed. The first 100 rules are tagged `sub-100`, the first 1,000 `sub-1k`, the first 2,000 `sub-2k`. |
| P1 | Enable (`tags:sub-1k`) | 1,000 | Largest enable `main` accepts. Compares enable speed and heap. Creates an API key and task per rule. |
| – | Seed gaps (`tags:sub-100`), `GAPS_PER_RULE=3` | 100 | Untimed. Writes three unfilled 15-minute gaps per rule, ~24 h back, to the event log. |
| P2 | `fill_gaps` (`tags:sub-100`), now−26 h to now−23 h | 100 | Largest gap fill the UI allows. Compares gap-fill speed and heap. Every rule is enabled and has gaps, so each gets a backfill. Pause is 60 s so the backfills can run before the next step. |
| P3 | Disable (`tags:sub-1k`) | 1,000 | Compares disable speed and heap. The rules keep their keys and tasks, and 100 keep their backfills. |
| P4 | Edit `add_tags: ["bench-2k"]` (`tags:sub-2k`) | 2,000 | Largest edit `main` accepts. Compares edit speed and heap. Editing disabled rules creates no keys. |
| P5 | Delete all | 2,500 | Mixed state: 1,000 rules with keys and tasks (100 with backfills), 1,500 never enabled. Closest to production. |
| – | Re-import part 1, disabled, then wait 30 s | 2,500 | Untimed. The same 2,500 rules, fresh: no keys, tasks or backfills. An import leaves heap and RSS ~150 MB higher for a while, so the wait keeps P6 from starting on top of it. |
| P6 | Delete all | 2,500 | Delete of never-enabled rules only. The cheapest delete, and the baseline for P5. |

### Part 2 — limits (both stacks)

Both stacks get the same requests in parallel, as in Part 1. Above its caps `main` is expected to reject the request (enable, edit) or run out of memory and restart (disable, delete); either is a result. Rules are disabled again straight after each enable, so thousands of enabled rules don't keep running and skew the next step.

`main` can drift from the PR: a delete that restarts part-way leaves some rules behind. So before each level, `main` is wiped in chunks of 500 rules (`safe_wipe`, untimed), which it survives, and both stacks are seeded with the same parts. Before every step and seed, the driver waits until both Kibanas answer `/api/status` with 200, so a step never starts against a Kibana that is still restarting.

| # | Step | Rules | Why it exists |
|---|---|---|---|
| L5-1 | Enable all | 5,000 | Enable above the old 1,000 cap. |
| L5-2 | Disable all | 5,000 | Disable above the old cap; stops the rules running. |
| L5-3 | Edit `add_tags: ["bench-5k"]` | 5,000 | Edit above the old 2,000 cap. |
| L5-4 | Delete all | 5,000 | Delete above `main`'s ~4,000 OOM point. |
| L7-1 | Enable all | 7,500 | Next size up. |
| L7-2 | Disable all | 7,500 | |
| L7-3 | Edit `add_tags: ["bench-7.5k"]` | 7,500 | |
| L7-4 | Delete all | 7,500 | |
| L10-1 | Enable all | 10,000 | Largest size the route accepts. |
| L10-2 | Disable all | 10,000 | |
| L10-3 | Edit dry run `add_tags` | 10,000 | The UI always runs a dry run before a bulk edit. Should be cheap: it keeps counts only. |
| L10-4 | Edit `add_tags: ["bench-10k"]` | 10,000 | |
| L10-5 | Delete all | 10,000 | The issue's action at the largest size. |

Each level's edit uses a new tag, so no rule is skipped as "not modified".

Every level runs every action, delete included, so each action gets a time and heap curve across sizes. A pass at 10,000 doesn't say how time grows in between, and delete is the action this PR most needs to measure. Delete runs last in each level because it removes the rules. The next level then re-imports every part it needs (e.g. parts 1–3 for 7,500) rather than importing one more part on top.

### What "pass" means

- HTTP 200, with a rule count that matches the step's size.
- No Kibana restart during the step: same `pid`, and `uptime` keeps growing.
- Part 1: PR wall time and peak heap are within noise of `main`, or better.

A curl error such as `Empty reply from server` at ~120 s, with no restart, is Kibana's `server.socketTimeout` (120 s by default), not running out of memory. Record it as a timeout.

### What to look for in heap

**Where the memory goes.** `main` loads every matched rule in full up front and keeps it for the whole request. Alerting then returns a second full copy of every processed rule, and the response adds an API-shaped copy plus one JSON string of the whole body. The PR keeps only one batch of 1,000 full rules at a time, and streams the response: it serialises the body with empty rule lists, then writes the rules out one at a time, so the full JSON never exists as one string. What still grows with the rule count is the API-shaped results held for the response (~13 KB per rule for delete).

**Baseline from the issue.** [This comment](https://github.com/elastic/kibana/issues/304647#issuecomment-7160807489) measured a delete of 4,000 rules on `main`: local dev mode, 900 MB heap cap, a 100 ms in-process sampler, and a forced GC at each step. Per rule, the up-front fetch and the accumulated deleted rules each retain about 13–15 KB. Retained heap grew ~115 MB over 4,000 rules. Each 1,000-rule chunk peaked 135–230 MB above that retained heap. This bench can't reproduce those numbers: ECH has no forced GC, and APM samples every 500 ms rather than 100 ms. Use them for the scale of things, not as figures to compare against.

**Expected, Part 1 (`main` vs PR):**

| Step | Expectation | Why |
|---|---|---|
| P1, P3 (1,000) | Same heap and time on both | A single batch. The PR only adds an ids-only search. |
| P2 (100) | Same heap and time on both, ~10 s | A single batch. Most of the time is one event-log gap search and one backfill schedule per rule, inside alerting (~100 ms per rule). |
| P4 (2,000) | PR the same or a bit lower | `main` holds all 2,000 full rules. The PR holds 1,000 at a time. |
| P5 (2,500) | Same time on both, and the slowest delete in Part 1 | Same calls as P6, plus a key, a task and alert untracking for 1,000 rules, and a backfill for 100. |
| P6 (2,500) | Same time on both, ~17 s. PR peak heap the same or lower. | Both make one alerting delete call per 1,000 rules: `main` already chunks deletes by 1,000. The PR fetches each batch by id, adding well under 1 s. |

At 2,500 rules, the per-batch spike (~150–250 MB) is similar on both stacks and can hide the difference. A PR that matches `main` is a pass. A PR clearly **slower or higher** than `main` on any step is a red flag.

`main` can't run actions over its caps in Part 1: an `enable` of more than 1,000 rules returns 400, and a `disable` of more than 1,000 isn't rejected but has restarted a 1 GB Kibana. Neither belongs in a like-for-like comparison, so Part 1 doesn't send them.

**Expected, Part 2 (`main`):**

| Step | Expectation | Why |
|---|---|---|
| Enable (L*-1) | 400, or a restart before it answers | `main` loads every matched rule in full, then alerting rejects more than 1,000 ids in one call. Loading 5,000+ rules may already run it out of memory. |
| Disable (L*-2) | Restart | No cap. `main` loads every rule and sends them all to alerting in one call. |
| Edit, dry run (L*-3, L10-3) | 400, or a restart before it answers | Over the 2,000 edit cap. |
| Delete (L*-4, L10-5) | Restart | Restarts from ~4,000 rules on 1 GB. Leaves some rules behind, which `safe_wipe` clears before the next level. |

Any `main` step that returns 200 is a surprise worth calling out: record its time, heap and RSS against the PR's.

**Expected, Part 2 (PR):**

- Peak heap stays roughly flat as the rule count grows (~650–750 MB on an 824 MB heap). The per-batch work dominates, and the streamed response adds little.
- Heap after each step drops back to the same level as before it, at every size.
- Time grows linearly: ~10–13 s per 1,000 rules on 1 GB, so the 10,000-rule steps take ~100–135 s.
- L10-3 (dry run) is far faster than L10-4: it writes nothing and returns counts only.
- RSS sits close to 1 GB during the larger steps.

**Red flags:**

- Any restart (`restarted=YES` in `steps.tsv`), or an `http=000` or `503` poll during a step.
- A peak heap within ~10% of the V8 heap limit (`heap_limit_mb`, 824 MB on 1 GB): close to crashing, even if the step passed.
- A jump in peak between sizes, much bigger than the size increase, instead of a flat line.
- Heap after creeping up from step to step: something is retained after the request ends.
- RSS peak well past ~1,050 MB. On 1 GB ECH, RSS has reached ~1,050 MB without the container being killed, but the real container limit isn't known, so the container may be killed on RSS alone with heap to spare.

**Caveats:**

- APM samples every 500 ms, so the peak is a lower bound, and steps under ~2 s get only a few samples. Compare trends across steps and sizes, not single numbers.
- Heap before can be inflated by garbage left from the previous import or step, which then gets collected during the step. Compare peak and after across steps rather than the Δ columns alone.
- Heap after isn't reachable heap: ECH has no forced GC. It's the lowest sample 15–28 s after the step, once GC has had a chance to run.

---

## Prerequisites — tell the user

- **Two ECH deployments** on the QAF plan `sdesalas3_security_oom_testing` (1 GB Kibana, `gcp-us-west2`, no autoscaling). One runs a `main` image, the other the PR image. Same plan, same size, so they compare.
- The plan's Kibana `user_settings_yaml` must include `xpack.siem.maxRuleImportPayloadBytes: 26214400` (25 MiB). A 2,500-rule fixture is ~21 MB. Without it, seeding fails.
- **APM at 500 ms (required for memory).** The plan's Kibana `user_settings_yaml` must point Kibana's APM agent at a live monitoring cluster, with `elastic.apm.metricsInterval: 500ms`. Each deployment must report a different `service.environment` (set by `elastic.apm.environment`). `~/config/apm.creds` holds the monitoring cluster's Elasticsearch URL and credentials as `APM_ES_URL=…`, `APM_ES_USER=…` and `APM_ES_PASSWORD=…`. Without APM the only memory data is `/api/status`, which Kibana refreshes every 5 s, and that misses most peaks.
- Vault OIDC + `~/.elastic/cloud.json` are the user's job. Avoid handling Cloud API keys or passwords, other than for ephemeral environments used during testing.
- Start from **fresh** deployments, or ones with few rules. The driver clears `main` with `safe_wipe` (500 rules per call) before each part, and leaves it empty at the end of Part 2.

Suggested line to the user before creating anything:

> Need Vault/Cloud auth working, and plan `sdesalas3_security_oom_testing` with the 25 MiB import limit and APM at `metricsInterval: 500ms`, plus `~/config/apm.creds` for the monitoring cluster. OK to create two fresh deployments (main + PR)?

Requires on PATH: `bash`, `curl`, `jq`, `python3`, `qaf`, `docker` (manifest inspect). Optional: `gh`.

---

## Layout (paths relative to this guide)

This file lives at `.knowledge/guides/bulk_action_batching_bench.main_at_large_sizes.md`:

```bash
GUIDE_DIR="$(cd /path/to/.knowledge/guides && pwd)"
SCRIPTS="$GUIDE_DIR/../scripts/bulk-primitives"   # existing drivers, used unchanged
DATA="$GUIDE_DIR/../data/rules-import"             # source fixture; generated parts land here
BENCH_ROOT="$GUIDE_DIR/../benchmarks"              # run output (local only, not git)
```

| What | Where |
|---|---|
| Existing drivers (used unchanged) | `$SCRIPTS/parallel_import_rules.sh`, `$SCRIPTS/parallel_bulk_action.sh`, `$SCRIPTS/parallel_seed_gaps.sh`, `$SCRIPTS/check_instances.sh` |
| Source fixture | `$DATA/1000disabled-rules.ndjson` (1,000 disabled rules) |
| Generated fixtures (§ 2) | `$DATA/2500disabled-rules.part{1..4}.ndjson` |
| Run output | `$BENCH_ROOT/<UTC>.bulk-batching-<shortsha>/` |
| Templates in this file | `gen_rule_parts.py` (§ 2), `sample_status.sh` (§ 3), `run_bench.sh` (§ 4), `apm_heap.py` and `plot_heap.py` (§ 6) |

The existing drivers read `TARGETS` from `PARALLEL_ENV_FILE`. Each entry is `"user:password|https://kibana-url"`; several entries run in parallel.

- `parallel_import_rules.sh`: `IMPORT_FILE=<ndjson>`; `DELETE=0` imports on top (`DELETE=1` deletes all rules first). Import uses `overwrite=true`.
- `parallel_bulk_action.sh`: `ACTION=enable|disable|delete|edit|fill_gaps`; `QUERY=<KQL>` (default `""` = all rules); `EDIT_BODY=<json array>` for edit; `FILL_GAPS_START` and `FILL_GAPS_END` (ISO dates) for `fill_gaps`; `DRY_RUN=true|false`. Prints `[label] <- HTTP <code> in <secs>s | <first 120 chars of body>` per target.
- `parallel_seed_gaps.sh`: `GAPS_PER_RULE=<n>` (default 3). Writes `n` unfilled 15-minute gaps per rule, 24 h back and 10 minutes apart, straight to `.kibana-event-log-ds` on the matching Elasticsearch (the Kibana URL with `.kb.` replaced by `.es.`). `QUERY=<KQL>` limits seeding to the matching rules (default: every rule in the space).

---

## 0. Deploy two Kibanas (or reuse)

Full recipe: `../skills/qaf/SKILL.md`. Minimum below.

### Pick images

```bash
# main: latest unified SNAPSHOT
SNAP=$(curl -sS https://artifacts-api.elastic.co/v1/versions | jq -r '.versions[] | select(endswith("-SNAPSHOT"))' | tail -1)
BUILD=$(curl -sS "https://artifacts-api.elastic.co/v1/versions/${SNAP}/builds" | jq -r '.builds[0]')
MAIN_SHA=$(curl -sS "https://artifacts-api.elastic.co/v1/versions/${SNAP}/builds/${BUILD}" | jq -r '.build.projects.kibana.commit_hash')
MAIN_IMAGE="docker.elastic.co/kibana-ci/kibana-cloud:${SNAP}-${MAIN_SHA}"

# PR: built by CI because the PR has the `ci:build-cloud-image` label; the tag uses the PR head commit
PR_SHA=$(gh pr view 312706 -R elastic/kibana --json headRefOid -q .headRefOid)
PR_IMAGE="docker.elastic.co/kibana-ci/kibana-cloud:${SNAP}-${PR_SHA}"

docker manifest inspect "$MAIN_IMAGE" >/dev/null && docker manifest inspect "$PR_IMAGE" >/dev/null && echo OK
```

If the PR image is missing, look up the exact tag in the PR's Buildkite cloud-image step or the bot comment. Ask the user before using any other SHA. Record both SHAs in `SUMMARY.md`: `main` may be some commits ahead of the PR's base.

### Create

```bash
qaf elastic-cloud deployments create \
  --stack-version "$SNAP" --deployment-name main-bulk-bench \
  --environment production --region gcp-us-west2 --plan sdesalas3_security_oom_testing \
  --no-autoscaling --no-sso --no-snapshot-repo --kb-docker-image "$MAIN_IMAGE"

qaf elastic-cloud deployments create \
  --stack-version "$SNAP" --deployment-name pr312706-bulk-bench \
  --environment production --region gcp-us-west2 --plan sdesalas3_security_oom_testing \
  --no-autoscaling --no-sso --no-snapshot-repo --kb-docker-image "$PR_IMAGE"
```

`--no-snapshot-repo`: without it, create can fail *after* the cluster is healthy, while attaching the GCS snapshot account.

### Credentials

```bash
qaf elastic-cloud deployments describe main-bulk-bench --show-credentials
qaf elastic-cloud deployments describe pr312706-bulk-bench --show-credentials
```

Put the Kibana URLs and `elastic` passwords into the env files in § 1. Host hashes change on every recreate.

---

## 1. Run directory and env files

```bash
STAMP_UTC=$(date -u +%Y-%m-%dT%H%M)
SHORTSHA="${PR_SHA:0:8}"
RESULTS="$BENCH_ROOT/${STAMP_UTC}.bulk-batching-${SHORTSHA}"
mkdir -p "$RESULTS/logs"
```

Write three env files into `$RESULTS` (never commit them):

```bash
# env.main.sh
TARGETS=("elastic:<main-password>|https://main-bulk-bench-<hash>.kb.us-west2.gcp.elastic-cloud.com")
# env.pr.sh
TARGETS=("elastic:<pr-password>|https://pr312706-bulk-bench-<hash>.kb.us-west2.gcp.elastic-cloud.com")
# env.both.sh — main first, PR second. Part 1 runs against both in parallel.
TARGETS=(
  "elastic:<main-password>|https://main-bulk-bench-<hash>.kb.us-west2.gcp.elastic-cloud.com"
  "elastic:<pr-password>|https://pr312706-bulk-bench-<hash>.kb.us-west2.gcp.elastic-cloud.com"
)
```

Sanity: `PARALLEL_ENV_FILE="$RESULTS/env.both.sh" "$SCRIPTS/check_instances.sh"` → both UP. On a brand-new deploy, add `INITIALIZE=1` if Security Solution isn't ready yet.

### Write the scripts from this guide

§ 2–4 and § 6 hold five templates. This copies them into `$RESULTS` exactly as written:

```bash
python3 - "$GUIDE_DIR/bulk_action_batching_bench.main_at_large_sizes.md" "$RESULTS" <<'PY'
import os, re, sys
guide, out = sys.argv[1:]
text = open(guide).read()
fence = chr(96) * 3
def block(section, start):
    body = text.split("\n" + section, 1)[1]
    for m in re.finditer(fence + r"(?:bash|python)\n(.*?)" + fence, body, re.S):
        if m.group(1).startswith(start):
            return m.group(1)
    sys.exit(f"template not found: {section}")
for name, section, start in [
    ("gen_rule_parts.py", "## 2. Fixtures", "#!/usr/bin/env python3"),
    ("sample_status.sh", "## 3. Heap and restart sampler", "#!/usr/bin/env bash"),
    ("run_bench.sh", "## 4. Driver", "#!/usr/bin/env bash"),
    ("apm_heap.py", "## 6. Memory from APM", '#!/usr/bin/env python3\n"""Pulls'),
    ("plot_heap.py", "## 6. Memory from APM", '#!/usr/bin/env python3\n"""Plots'),
]:
    path = os.path.join(out, name)
    open(path, "w").write(block(section, start))
    os.chmod(path, 0o755)
    print(path)
PY
bash -n "$RESULTS/run_bench.sh" && bash -n "$RESULTS/sample_status.sh" \
  && python3 -m py_compile "$RESULTS/apm_heap.py" "$RESULTS/plot_heap.py" \
  && grep -q 'summarize()' "$RESULTS/run_bench.sh" && echo OK
```

---

## 2. Fixtures — four parts of 2,500 rules

Import matches on `rule_id`, so importing the same file twice overwrites instead of adding. To climb from 2,500 to 10,000 without wiping, each part needs its own rule ids:

| File | Used by | Adds | Total after import |
|---|---|---|---|
| `2500disabled-rules.part1.ndjson` | Parts 1 and 2 | 2,500 | 2,500 |
| `2500disabled-rules.part2.ndjson` | Part 2 | 2,500 | 5,000 |
| `2500disabled-rules.part3.ndjson` | Part 2 | 2,500 | 7,500 |
| `2500disabled-rules.part4.ndjson` | Part 2 | 2,500 | 10,000 |

Each part cycles through `1000disabled-rules.ndjson` and rewrites `rule_id` (`bench-p<part>-<n>`) and `name`, forces `enabled: false`, and drops the saved-object `id`. Part 1 also tags its first 100 rules `sub-100`, its first 1,000 `sub-1k` and its first 2,000 `sub-2k`, so Part 1's steps can stay inside `main`'s caps.

Write `$RESULTS/gen_rule_parts.py`, then run it once. It's skipped if the files already exist.

```python
#!/usr/bin/env python3
"""Builds PARTS fixtures of SIZE disabled rules with unique rule_ids across parts."""
import json
import os
import sys

data = os.environ["DATA"]
src = os.environ.get("SRC", os.path.join(data, "1000disabled-rules.ndjson"))
size = int(os.environ.get("SIZE", "2500"))
parts = int(os.environ.get("PARTS", "4"))
subsets = {"sub-100": 100, "sub-1k": 1000, "sub-2k": 2000}

rules = [json.loads(line) for line in open(src) if line.strip()]
rules = [rule for rule in rules if "rule_id" in rule]
if not rules:
    sys.exit(f"no rules in {src}")

for part in range(1, parts + 1):
    path = os.path.join(data, f"{size}disabled-rules.part{part}.ndjson")
    with open(path, "w") as out:
        for i in range(size):
            rule = dict(rules[i % len(rules)])
            rule.pop("id", None)
            rule["rule_id"] = f"bench-p{part}-{i:05d}"
            rule["name"] = f"{rule['name']} [p{part}-{i:05d}]"
            rule["enabled"] = False
            tags = list(rule.get("tags", []))
            if part == 1:
                tags += [tag for tag, limit in subsets.items() if i < limit]
            rule["tags"] = tags
            out.write(json.dumps(rule, separators=(",", ":")) + "\n")
    print(f"{path}\t{size} rules\t{os.path.getsize(path) / 1048576:.1f} MiB")
```

```bash
ls "$DATA"/2500disabled-rules.part{1,2,3,4}.ndjson 2>/dev/null | wc -l | grep -q 4 \
  || DATA="$DATA" python3 "$RESULTS/gen_rule_parts.py"
```

Expect ~21 MiB per part. Don't commit the parts (84 MiB, regenerated in seconds).

---

## 3. Heap and restart sampler

Write `$RESULTS/sample_status.sh` and `chmod +x` it. The driver starts it in the background and stops it at the end.

It polls `GET /api/status` on every target and appends one row per target to `heap.tsv`. Its job is **restart detection**: a failed poll (`http=000` or `503`), a `pid` change or an `uptime_ms` drop means Kibana went down or restarted. It also records heap and RSS, but Kibana refreshes these every `ops.interval` (5 s by default), so they only serve as a backup. The memory figures in `SUMMARY.md` come from APM (§ 6).

```bash
#!/usr/bin/env bash
# Polls /api/status on every target until killed. Row: utc target http pid uptime_ms heap_used_mb heap_limit_mb rss_mb
set -u
OUT="${OUT:?OUT=/path/heap.tsv required}"
INTERVAL="${INTERVAL:-5}"
# shellcheck source=/dev/null
source "${PARALLEL_ENV_FILE:?}"

[[ -s "$OUT" ]] || printf 'utc\ttarget\thttp\tpid\tuptime_ms\theap_used_mb\theap_limit_mb\trss_mb\n' >"$OUT"

sample() {
  local auth="$1" url="$2" target="$3" utc="$4" tmp code
  tmp="$(mktemp -t kbn_status_XXXX)"
  code="$(curl -sS -m 10 -o "$tmp" -w '%{http_code}' -u "$auth" "${url%/}/api/status" 2>/dev/null)" || code="000"
  python3 - "$tmp" "$utc" "$target" "$code" >>"$OUT" <<'PY'
import json, sys
path, utc, target, code = sys.argv[1:]
mb = lambda b: f"{b / 1048576:.0f}"
try:
    p = json.load(open(path))["metrics"]["process"]
    heap = p["memory"]["heap"]
    row = [code, str(p["pid"]), f"{p['uptime_in_millis']:.0f}", mb(heap["used_in_bytes"]),
           mb(heap["size_limit"]), mb(p["memory"]["resident_set_size_in_bytes"])]
except Exception:
    row = [code, "-", "-", "-", "-", "-"]
print("\t".join([utc, target] + row))
PY
  rm -f "$tmp"
}

while true; do
  utc="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  for entry in "${TARGETS[@]}"; do
    url="${entry#*|}"
    target="${url#*://}"
    target="${target:0:28}"
    sample "${entry%%|*}" "$url" "${target//[^a-zA-Z0-9_-]/_}" "$utc" &
  done
  wait
  sleep "$INTERVAL"
done
```

`target` is shortened the same way `parallel_bulk_action.sh` builds its labels (first 28 chars of the host, non-alphanumerics → `_`), so the two files join on it.

---

## 4. Driver — `run_bench.sh`

Write `$RESULTS/run_bench.sh` and `chmod +x` it. It derives every path from its own location (`$RESULTS/../..` is `.knowledge/`), so nothing needs editing for ECH.

Knobs (environment variables):

| Var | Default | Meaning |
|---|---|---|
| `ENV_BOTH` | `env.both.sh` | Targets for every step and seed (main + PR) and for the heap sampler. Relative paths resolve from `$RESULTS` |
| `ENV_MAIN` | `env.main.sh` | `main` only, for `safe_wipe`. Relative paths resolve from `$RESULTS` |
| `ENV_PR` | `env.pr.sh` | PR only, for the plain wipe before Part 2. Relative paths resolve from `$RESULTS` |
| `WIPE_CHUNK` | `500` | Rules per delete call in `safe_wipe`, small enough that `main` survives |
| `READY_TIMEOUT` | `300` | Seconds `wait_ready` waits for every target's `/api/status` to return 200 before going ahead anyway |
| `RUN_PARTS` | `1 2` | Which parts to run |
| `SEED_SPLIT` | `1` | Import each 2,500-rule part in N chunks. Use `2` when the import limit is below ~22 MB (local dev default is 10–20 MiB) |
| `COOLDOWN` | `30` | Seconds to wait after each step. Heap settles, and § 6 reads "heap after" 15–28 s after the step ends, before the next step starts. P2 (`fill_gaps`) waits twice as long |
| `SEED_PAUSE` | `30` | Seconds to wait after each rule import, so heap and RSS settle before the next timed step |
| `GAPS_PER_RULE` | `3` | Gaps seeded per `sub-100` rule before P2 |

Only steps are timed. Seeds and wipes are logged but not timed. `wait_ready` runs before each step and seed, outside the timing, and logs how long it waited if a target was down. After each step the driver speaks the result for each stack (HTTP code and seconds) through `skills/notify-when-done/scripts/notify.sh` in the knowledge base, if it exists, and logs it to `driver.log` either way.

`steps.tsv` (from `summarize`) uses the `/api/status` samples: its `restarted` column is the one to trust. Its `heap_peak_mb` is the highest 5 s sample from the step's start until 5 s after it ends, which is a rough backup for the APM numbers.

```bash
#!/usr/bin/env bash
set -u
RESULTS="$(cd "$(dirname "$0")" && pwd)"
KNOWLEDGE="$(cd "$RESULTS/../.." && pwd)"
SCRIPTS="$KNOWLEDGE/scripts/bulk-primitives"
DATA="$KNOWLEDGE/data/rules-import"
NOTIFY="$KNOWLEDGE/skills/notify-when-done/scripts/notify.sh"
ENV_BOTH="$(cd "$RESULTS" && realpath "${ENV_BOTH:-env.both.sh}")"
ENV_PR="$(cd "$RESULTS" && realpath "${ENV_PR:-env.pr.sh}")"
ENV_MAIN="$(cd "$RESULTS" && realpath "${ENV_MAIN:-env.main.sh}")"
WIPE_CHUNK="${WIPE_CHUNK:-500}"
READY_TIMEOUT="${READY_TIMEOUT:-300}"
RUN_PARTS="${RUN_PARTS:-1 2}"
SEED_SPLIT="${SEED_SPLIT:-1}"
COOLDOWN="${COOLDOWN:-30}"
SEED_PAUSE="${SEED_PAUSE:-30}"
GAPS_PER_RULE="${GAPS_PER_RULE:-3}"
cd "$SCRIPTS"

log() { printf '[%s] %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$*" | tee -a "$RESULTS/driver.log"; }
notify() { log "NOTIFY: $1"; [[ -x "$NOTIFY" ]] && "$NOTIFY" "$1" || true; }

record() {
  python3 - "$1" "$2" >>"$RESULTS/timings.tsv" <<'PY'
import re, sys
step, path = sys.argv[1:]
for line in open(path):
    m = re.match(r"\[(\S+)\] <- HTTP (\d+) in ([\d.]+)s \| (.*)", line)
    if m:
        label, code, secs, body = m.groups()
        count = re.search(r'"rules_count":(\d+)', body)
        print(f"{step}\t{label}\t{code}\t{float(secs):.1f}\t{count.group(1) if count else '-'}\t{body[:80]}")
        continue
    m = re.match(r"\[(\S+)\] curl failed", line)
    if m:
        print(f"{step}\t{m.group(1)}\tERR\t-\t-\tcurl failed (timeout or Kibana down)")
PY
}

# [PAUSE=<secs>] step <id> <env file> <notes> VAR=value... → one timed parallel_bulk_action.sh run
step() {
  local id="$1" env="$2" notes="$3" from to
  shift 3
  local logfile="$RESULTS/logs/${id}.log"
  wait_ready "$env"
  from="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  log "START $id  $notes"
  env PARALLEL_ENV_FILE="$env" "$@" ./parallel_bulk_action.sh >"$logfile" 2>&1
  to="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  printf '%s\t%s\t%s\t%s\n' "$id" "$from" "$to" "$notes" >>"$RESULTS/windows.tsv"
  record "$id" "$logfile"
  log "END $id  $(grep -hE '<- HTTP|curl' "$logfile" | cut -c1-160 | tr '\n' ' ')"
  notify "$id done. $(awk -F'\t' -v s="$id" '$1 == s { stack = ($2 ~ /^main/) ? "main" : "PR"; printf "%s %s in %s seconds. ", stack, $3, $4 }' "$RESULTS/timings.tsv")"
  sleep "${PAUSE:-$COOLDOWN}"
}

# seed <fixture file name in $DATA> <env file> → import on top (DELETE=0), untimed
seed() {
  local name="$1" env="$2" file="$DATA/$1" tmp lines chunk
  local logfile="$RESULTS/logs/seed-${name%.ndjson}-$(date -u +%H%M%S).log"
  wait_ready "$env"
  log "SEED $name → $(basename "$env") (chunks=$SEED_SPLIT)"
  tmp="$(mktemp -d -t kbn_seed_XXXX)"
  lines="$(wc -l <"$file")"
  split -l $(( (lines + SEED_SPLIT - 1) / SEED_SPLIT )) "$file" "$tmp/chunk."
  for chunk in "$tmp"/chunk.*; do
    mv "$chunk" "$chunk.ndjson"
    PARALLEL_ENV_FILE="$env" DELETE=0 IMPORT_FILE="$chunk.ndjson" ./parallel_import_rules.sh \
      >>"$logfile" 2>&1
  done
  rm -rf "$tmp"
  log "SEED $name done: $(grep -hE '<- HTTP' "$logfile" | cut -c1-160 | tr '\n' ' ')"
  sleep "$SEED_PAUSE"
}

# seed_gaps <env file> <KQL> → GAPS_PER_RULE unfilled gaps per matching rule in the event log, untimed
seed_gaps() {
  local logfile="$RESULTS/logs/seed-gaps-$(date -u +%H%M%S).log"
  log "SEED gaps ($GAPS_PER_RULE per rule, $2) → $(basename "$1")"
  PARALLEL_ENV_FILE="$1" GAPS_PER_RULE="$GAPS_PER_RULE" QUERY="$2" ./parallel_seed_gaps.sh >"$logfile" 2>&1
  log "SEED gaps done: $(grep -hE 'bulk_ok|HTTP|failed|no rules' "$logfile" | cut -c1-160 | tr '\n' ' ')"
  sleep 5
}

hours_ago() { date -u -v-"$1"H +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -d "-$1 hours" +%Y-%m-%dT%H:%M:%SZ; }

wipe() {
  log "WIPE all rules → $(basename "$1")"
  PARALLEL_ENV_FILE="$1" ACTION=delete ./parallel_bulk_action.sh >>"$RESULTS/logs/wipe.log" 2>&1
  sleep 5
}

# wait_ready <env file> → until every target's /api/status returns 200, or READY_TIMEOUT
wait_ready() {
  local entry rest url code waited
  # shellcheck source=/dev/null
  local TARGETS=(); source "$1"
  for entry in "${TARGETS[@]}"; do
    rest="${entry#*|}"
    url="${rest%%|*}"
    waited=0
    while code="$(curl -s -m 10 -o /dev/null -w '%{http_code}' -u "${entry%%|*}" "${url%/}/api/status")"; [[ "$code" != "200" ]]; do
      (( waited >= READY_TIMEOUT )) && { log "READY timeout after ${waited}s on ${url#*://} (last http=$code), going ahead"; break; }
      sleep 5
      waited=$((waited + 5))
    done
    (( waited > 0 )) && log "READY ${url#*://} after ${waited}s"
  done
  return 0
}

# safe_wipe <env file> → delete every rule by ids, WIPE_CHUNK per call, so main survives; untimed
safe_wipe() {
  local call out="$RESULTS/logs/safe-wipe-$(date -u +%H%M%S).log"
  log "SAFE WIPE → $(basename "$1") ($WIPE_CHUNK rules per call)"
  for call in $(seq 1 60); do
    wait_ready "$1"
    PARALLEL_ENV_FILE="$1" ACTION=delete SELECT=ids FIND_PER_PAGE="$WIPE_CHUNK" ./parallel_bulk_action.sh \
      >"$out.tmp" 2>&1
    cat "$out.tmp" >>"$out"
    if grep -q 'no rule ids in _find response' "$out.tmp"; then
      log "SAFE WIPE done after $((call - 1)) delete calls"
      rm -f "$out.tmp"
      sleep 5
      return 0
    fi
  done
  rm -f "$out.tmp"
  log "SAFE WIPE gave up after $call calls; rules may be left: check $out"
}

summarize() {
  python3 - "$RESULTS" <<'PY'
import csv, sys
from datetime import datetime, timedelta
root = sys.argv[1]
ts = lambda s: datetime.strptime(s, "%Y-%m-%dT%H:%M:%SZ")
rows = lambda name: list(csv.DictReader(open(f"{root}/{name}"), delimiter="\t"))
windows = {w["step"]: w for w in rows("windows.tsv")}
heap = rows("heap.tsv")
lag = timedelta(seconds=5)
out = open(f"{root}/steps.tsv", "w")
cols = ["step", "target", "http", "seconds", "rules_count", "heap_before_mb", "heap_peak_mb", "heap_limit_mb", "restarted", "notes"]
print("\t".join(cols), file=out)
for t in rows("timings.tsv"):
    w = windows[t["step"]]
    start, end = ts(w["from_utc"]), ts(w["to_utc"]) + lag
    target = t["label"].rsplit("-", 1)[0]
    samples = [h for h in heap if h["target"] == target]
    before = [h for h in samples if ts(h["utc"]) < start and h["pid"] != "-"]
    during = [h for h in samples if start <= ts(h["utc"]) <= end]
    base = before[-1] if before else None
    used = [int(h["heap_used_mb"]) for h in during if h["heap_used_mb"] != "-"]
    restarted = any(
        h["http"] != "200" or (base and (h["pid"] != base["pid"] or float(h["uptime_ms"]) < float(base["uptime_ms"])))
        for h in during
    )
    limit = next((h["heap_limit_mb"] for h in reversed(samples) if h["heap_limit_mb"] != "-"), "-")
    print("\t".join([t["step"], target, t["http"], t["seconds"], t["rules_count"],
                     base["heap_used_mb"] if base else "-", str(max(used)) if used else "-",
                     limit, "YES" if restarted else "no", w["notes"]]), file=out)
out.close()
print(open(f"{root}/steps.tsv").read())
PY
}

mkdir -p "$RESULTS/logs"
: >"$RESULTS/driver.log"
printf 'step\tlabel\thttp\tseconds\trules_count\tbody\n' >"$RESULTS/timings.tsv"
printf 'step\tfrom_utc\tto_utc\tnotes\n' >"$RESULTS/windows.tsv"

OUT="$RESULTS/heap.tsv" PARALLEL_ENV_FILE="$ENV_BOTH" "$RESULTS/sample_status.sh" &
SAMPLER=$!
trap 'kill $SAMPLER 2>/dev/null' EXIT

log "RESULTS=$RESULTS  ENV_BOTH=$ENV_BOTH  ENV_MAIN=$ENV_MAIN  ENV_PR=$ENV_PR  RUN_PARTS=$RUN_PARTS  SEED_SPLIT=$SEED_SPLIT"
PARALLEL_ENV_FILE="$ENV_BOTH" ./check_instances.sh 2>&1 | tee -a "$RESULTS/driver.log"

if [[ " $RUN_PARTS " == *" 1 "* ]]; then
  notify "Starting Part 1, main versus PR at 2,500 rules."
  safe_wipe "$ENV_MAIN"
  wipe "$ENV_BOTH"
  seed 2500disabled-rules.part1.ndjson "$ENV_BOTH"
  step P1 "$ENV_BOTH" "enable 1,000 (tags:sub-1k)" ACTION=enable 'QUERY=alert.attributes.tags:"sub-1k"'
  seed_gaps "$ENV_BOTH" 'alert.attributes.tags:"sub-100"'
  PAUSE=$((COOLDOWN * 2)) step P2 "$ENV_BOTH" "fill_gaps 100 (tags:sub-100)" ACTION=fill_gaps \
    'QUERY=alert.attributes.tags:"sub-100"' "FILL_GAPS_START=$(hours_ago 26)" "FILL_GAPS_END=$(hours_ago 23)"
  step P3 "$ENV_BOTH" "disable 1,000 (tags:sub-1k)" ACTION=disable 'QUERY=alert.attributes.tags:"sub-1k"'
  step P4 "$ENV_BOTH" "edit add_tags bench-2k, 2,000 (tags:sub-2k)" ACTION=edit \
    'QUERY=alert.attributes.tags:"sub-2k"' 'EDIT_BODY=[{"type":"add_tags","value":["bench-2k"]}]'
  step P5 "$ENV_BOTH" "delete all 2,500, 1,000 previously enabled, 100 with backfills" ACTION=delete
  seed 2500disabled-rules.part1.ndjson "$ENV_BOTH"
  step P6 "$ENV_BOTH" "delete all 2,500, never enabled" ACTION=delete
fi

if [[ " $RUN_PARTS " == *" 2 "* ]]; then
  notify "Starting Part 2, main versus PR from 5,000 to 10,000 rules."
  wipe "$ENV_PR"
  # level <parts...> → main wiped in safe chunks (a restarted delete leaves rules behind), then both seeded
  level() { safe_wipe "$ENV_MAIN"; for part in "$@"; do seed "2500disabled-rules.part$part.ndjson" "$ENV_BOTH"; done; }
  level 1 2
  step L5-1 "$ENV_BOTH" "enable all 5,000" ACTION=enable
  step L5-2 "$ENV_BOTH" "disable all 5,000" ACTION=disable
  step L5-3 "$ENV_BOTH" "edit add_tags bench-5k, 5,000" ACTION=edit 'EDIT_BODY=[{"type":"add_tags","value":["bench-5k"]}]'
  step L5-4 "$ENV_BOTH" "delete all 5,000" ACTION=delete
  level 1 2 3
  step L7-1 "$ENV_BOTH" "enable all 7,500" ACTION=enable
  step L7-2 "$ENV_BOTH" "disable all 7,500" ACTION=disable
  step L7-3 "$ENV_BOTH" "edit add_tags bench-7.5k, 7,500" ACTION=edit 'EDIT_BODY=[{"type":"add_tags","value":["bench-7.5k"]}]'
  step L7-4 "$ENV_BOTH" "delete all 7,500" ACTION=delete
  level 1 2 3 4
  step L10-1 "$ENV_BOTH" "enable all 10,000" ACTION=enable
  step L10-2 "$ENV_BOTH" "disable all 10,000" ACTION=disable
  step L10-3 "$ENV_BOTH" "edit dry run add_tags, 10,000" ACTION=edit DRY_RUN=true 'EDIT_BODY=[{"type":"add_tags","value":["bench-10k"]}]'
  step L10-4 "$ENV_BOTH" "edit add_tags bench-10k, 10,000" ACTION=edit 'EDIT_BODY=[{"type":"add_tags","value":["bench-10k"]}]'
  step L10-5 "$ENV_BOTH" "delete all 10,000" ACTION=delete
  safe_wipe "$ENV_MAIN"
fi

sleep 10
summarize | tee -a "$RESULTS/driver.log"
notify "Bulk batching bench finished."
echo done >"$RESULTS/DONE.txt"
```

Outputs in `$RESULTS`:

| File | Contents |
|---|---|
| `steps.tsv` | One row per step and target: HTTP, seconds, rules count, heap limit, **restarted**, plus rough 5 s heap figures |
| `timings.tsv` | Raw per-target results parsed from each step log |
| `windows.tsv` | UTC start/end per step, which § 6 uses to pull APM samples |
| `heap.tsv` | Every `/api/status` sample |
| `logs/<step>.log`, `logs/seed-part<N>-<time>.log`, `logs/wipe.log` | Raw driver output |
| `driver.log`, `DONE.txt` | Progress; `DONE.txt` appears when finished |

---

## 5. Launch (keep-alive — required)

Do **not** `nohup ./run_bench.sh &` or `disown` from a short agent shell: the parent exits and the driver dies mid-step.

Before launching, confirm APM is sampling every 0.5 s on both deployments (§ 6, `--check`).

Run it as the agent's long-lived background command (Cursor: `block_until_ms: 0`; Claude Code: `run_in_background`), then watch `driver.log`:

```bash
cd "$RESULTS" && ./run_bench.sh 2>&1 | tee ./run.out
```

A hung step is left to finish; never kill it. Done when `DONE.txt` exists and the process exits 0. Then pull the memory numbers (§ 6).

Order matters on ECH: Part 1 first, then Part 2, both on both stacks. Part 1 stays within `main`'s caps, so neither stack should restart. If one does, the driver carries on. Part 2 is expected to restart `main` several times; the driver waits for it to come back before the next step. Note every restart in `SUMMARY.md`; it's a result too. To run one part alone, launch with `RUN_PARTS=1` or `RUN_PARTS=2`.

---

## 6. Memory from APM — `apm_heap.py` and `plot_heap.py`

Every heap and RSS figure in `SUMMARY.md` comes from Kibana's APM agent, which reports `nodejs.memory.heap.used.bytes` and `system.process.memory.rss.bytes` every 500 ms to the monitoring cluster (index `metrics-apm*`). The scripts read it from there, using `~/config/apm.creds` (see Prerequisites).

`apm_heap.py` needs each deployment's APM `service.environment` in `APM_ENV_MAIN` and `APM_ENV_PR`. List the values reporting right now with `--envs`. Then, before launching the driver, check the spacing with `--check`. The median gap must be ~0.5 s for both; if it's ~10 s or more, `metricsInterval` isn't live yet, so restart that Kibana.

```bash
cd "$RESULTS"
python3 apm_heap.py --envs                                     # service.environment values seen in the last 10 min
export APM_ENV_MAIN=<main env> APM_ENV_PR=<pr env>
python3 apm_heap.py --check                                    # median gap per deployment, want ~0.5 s
```

After `DONE.txt` appears, wait ~1 minute for the last samples to be indexed, then:

```bash
python3 apm_heap.py                                            # writes apm_steps.tsv and apm_heap.tsv
column -t -s $'\t' apm_steps.tsv
uv run --with matplotlib python3 plot_heap.py                  # writes heap_part1.png and heap_part2.png
```

For each step in `windows.tsv`, `apm_heap.py` reads samples from 45 s before to 45 s after, on both deployments.

| Column in `apm_steps.tsv` | Meaning |
|---|---|
| `heap_start_mb` | Median heap in the 10 s before the step |
| `heap_peak_mb` | Highest heap from the step's start until 2 s after the response |
| `delta_peak_mb` | Peak minus start |
| `heap_after_mb` | Lowest heap 15 s to `COOLDOWN − 2` s after the step (no forced GC on ECH) |
| `delta_after_mb` | After minus start |
| `rss_peak_mb` | Highest RSS during the step |
| `samples` | Samples during the step; ~2 per second |

`apm_heap.tsv` holds every sample (step, stack, UTC, seconds from the step's start, heap, RSS). `plot_heap.py` draws it as two charts, one per part, with heap above RSS, a dotted line at the heap limit and at 1,024 MB RSS, and each step shaded and labelled.

```python
#!/usr/bin/env python3
"""Pulls APM heap and RSS around each step in windows.tsv; writes apm_steps.tsv and apm_heap.tsv."""
import base64
import csv
import json
import os
import statistics
import sys
import urllib.request
from datetime import datetime, timedelta

root = os.path.dirname(os.path.abspath(__file__))
creds = {}
for line in open(os.path.expanduser(os.environ.get("APM_CREDS", "~/config/apm.creds"))):
    if "=" in line and not line.lstrip().startswith("#"):
        key, value = line.strip().split("=", 1)
        creds[key] = value.strip("'\"")
auth = "Basic " + base64.b64encode(f"{creds['APM_ES_USER']}:{creds['APM_ES_PASSWORD']}".encode()).decode()
pad = timedelta(seconds=45)
after_end = timedelta(seconds=int(os.environ.get("COOLDOWN", "30")) - 2)
mb = 1048576


def search(body):
    req = urllib.request.Request(
        f"{creds['APM_ES_URL'].rstrip('/')}/metrics-apm*/_search",
        data=json.dumps(body).encode(),
        headers={"content-type": "application/json", "authorization": auth},
    )
    return json.load(urllib.request.urlopen(req, timeout=60))


def ts(value):
    return datetime.fromisoformat(value.replace("Z", "+00:00"))


def samples(env, gte, lte):
    hits = search({
        "size": 2000,
        "sort": [{"@timestamp": "asc"}],
        "_source": False,
        "fields": ["@timestamp", "nodejs.memory.heap.used.bytes", "system.process.memory.rss.bytes"],
        "query": {"bool": {"filter": [
            {"term": {"service.environment": env}},
            {"exists": {"field": "nodejs.memory.heap.used.bytes"}},
            {"range": {"@timestamp": {"gte": gte, "lte": lte}}},
        ]}},
    })["hits"]["hits"]
    rows = []
    for hit in hits:
        fields = hit["fields"]
        rss = fields.get("system.process.memory.rss.bytes", [None])[0]
        rows.append((ts(fields["@timestamp"][0]), fields["nodejs.memory.heap.used.bytes"][0] / mb, rss / mb if rss else None))
    return rows


if sys.argv[1:] == ["--envs"]:
    result = search({
        "size": 0,
        "query": {"bool": {"filter": [
            {"exists": {"field": "nodejs.memory.heap.used.bytes"}},
            {"range": {"@timestamp": {"gte": "now-10m"}}},
        ]}},
        "aggs": {"envs": {"terms": {"field": "service.environment", "size": 50}}},
    })
    for bucket in result["aggregations"]["envs"]["buckets"]:
        print(f"{bucket['key']}\t{bucket['doc_count']} samples")
    sys.exit()

envs = {"main": os.environ["APM_ENV_MAIN"], "pr": os.environ["APM_ENV_PR"]}

if sys.argv[1:] == ["--check"]:
    for stack, env in envs.items():
        times = [t for t, _, _ in samples(env, "now-3m", "now")]
        gaps = [(b - a).total_seconds() for a, b in zip(times, times[1:])]
        median = f"{statistics.median(gaps):.1f}" if gaps else "-"
        print(f"{stack}\t{env}\t{len(times)} samples in 3 min\tmedian gap {median} s")
    sys.exit()

fmt = lambda v: f"{v:.0f}" if v is not None else "-"
diff = lambda a, b: f"{a - b:+.0f}" if a is not None and b is not None else "-"
series = open(f"{root}/apm_heap.tsv", "w")
print("step\tstack\tutc\tt_rel_s\theap_mb\trss_mb", file=series)
steps = open(f"{root}/apm_steps.tsv", "w")
cols = ["step", "stack", "samples", "heap_start_mb", "heap_peak_mb", "delta_peak_mb",
        "heap_after_mb", "delta_after_mb", "rss_peak_mb"]
print("\t".join(cols), file=steps)

for window in csv.DictReader(open(f"{root}/windows.tsv"), delimiter="\t"):
    step, start, end = window["step"], ts(window["from_utc"]), ts(window["to_utc"])
    for stack, env in envs.items():
        rows = samples(env, (start - pad).isoformat(), (end + pad).isoformat())
        for t, heap, rss in rows:
            print(f"{step}\t{stack}\t{t.isoformat()}\t{(t - start).total_seconds():.1f}\t{heap:.0f}\t{fmt(rss)}", file=series)
        before = [heap for t, heap, _ in rows if start - timedelta(seconds=10) <= t < start]
        during = [(heap, rss) for t, heap, rss in rows if start <= t <= end + timedelta(seconds=2)]
        after = [heap for t, heap, _ in rows if end + timedelta(seconds=15) <= t <= end + after_end]
        base = statistics.median(before) if before else None
        peak = max((heap for heap, _ in during), default=None)
        settle = min(after) if after else None
        rss_peak = max((rss for _, rss in during if rss), default=None)
        print("\t".join([step, stack, str(len(during)), fmt(base), fmt(peak), diff(peak, base),
                         fmt(settle), diff(settle, base), fmt(rss_peak)]), file=steps)

series.close()
steps.close()
print(open(f"{root}/apm_steps.tsv").read())
```

```python
#!/usr/bin/env python3
"""Plots APM heap and RSS for Part 1 (P steps) and Part 2 (L steps), each step shaded."""
import csv
import os
from datetime import datetime
from pathlib import Path

import matplotlib

matplotlib.use("Agg")
import matplotlib.pyplot as plt

HERE = Path(__file__).parent
HEAP_LIMIT = int(os.environ.get("HEAP_LIMIT", "824"))
RSS_LINE = 1024
COLORS = {"main": "#d62728", "pr": "#1f77b4"}


def ts(value):
    return datetime.fromisoformat(value.replace("Z", "+00:00"))


def rows(name):
    return list(csv.DictReader(open(HERE / name), delimiter="\t"))


def plot(prefix, title, out):
    windows = [w for w in rows("windows.tsv") if w["step"].startswith(prefix)]
    if not windows:
        return
    origin = ts(windows[0]["from_utc"])
    series = {}
    for r in rows("apm_heap.tsv"):
        if r["step"].startswith(prefix):
            series.setdefault(r["stack"], {})[r["utc"]] = r
    fig, (heap, rss) = plt.subplots(2, 1, figsize=(14, 8), sharex=True, gridspec_kw={"height_ratios": [3, 2]})
    for stack, by_utc in series.items():
        points = sorted(by_utc.values(), key=lambda r: r["utc"])
        t = [(ts(r["utc"]) - origin).total_seconds() for r in points]
        heap.plot(t, [int(r["heap_mb"]) for r in points], ".", ms=1.5, color=COLORS[stack], label=stack)
        with_rss = [(x, int(r["rss_mb"])) for x, r in zip(t, points) if r["rss_mb"] != "-"]
        if with_rss:
            rss.plot(*zip(*with_rss), ".", ms=1.5, color=COLORS[stack], label=stack)
    for w in windows:
        start = (ts(w["from_utc"]) - origin).total_seconds()
        end = (ts(w["to_utc"]) - origin).total_seconds()
        for ax in (heap, rss):
            ax.axvspan(start, end, color="grey", alpha=0.12)
        heap.text((start + end) / 2, HEAP_LIMIT - 40, w["step"], ha="center", fontsize=8)
    heap.axhline(HEAP_LIMIT, color="black", ls=":", lw=1)
    heap.text(0, HEAP_LIMIT + 6, f"V8 heap limit {HEAP_LIMIT} MB", fontsize=9)
    rss.axhline(RSS_LINE, color="black", ls=":", lw=1)
    rss.text(0, RSS_LINE + 6, f"{RSS_LINE} MB", fontsize=9)
    heap.set_ylabel("heap used (MB)")
    heap.set_title(title)
    heap.legend(loc="lower right", markerscale=6)
    heap.grid(alpha=0.3)
    rss.set_ylabel("RSS (MB)")
    rss.set_xlabel("seconds since the part's first step")
    rss.grid(alpha=0.3)
    fig.tight_layout()
    fig.savefig(HERE / out, dpi=120)
    print(HERE / out)


plot("P", "Part 1, 2,500 rules: main vs PR (APM, 500 ms samples, shaded = step in flight)", "heap_part1.png")
plot("L", "Part 2, 5,000 to 10,000 rules: main vs PR (APM, 500 ms samples, shaded = step in flight)", "heap_part2.png")
```

---

## 7. Local dry run (check the guide works before spending ECH time)

Any local Kibana works. The numbers mean nothing (dev mode, no 1 GB heap cap); the point is to catch broken steps. Part 1 + Part 2 take ~15 minutes locally.

```bash
RESULTS="$BENCH_ROOT/$(date -u +%Y-%m-%dT%H%M).bulk-batching-local-<shortsha>"
mkdir -p "$RESULTS/logs"
printf 'TARGETS=("elastic:changeme|http://localhost:5604/kbn")\n' >"$RESULTS/env.local.sh"
# write the scripts (§ 1) and fixtures (§ 2), then:
cd "$RESULTS" && ENV_BOTH=env.local.sh ENV_PR=env.local.sh ENV_MAIN=env.local.sh SEED_SPLIT=2 ./run_bench.sh 2>&1 | tee ./run.out
```

- Adjust the URL to your local Kibana (include any `server.basePath`, e.g. `/kbn`).
- `SEED_SPLIT=2` because local `xpack.securitySolution.maxRuleImportPayloadBytes` is usually 10–20 MiB, below one 21 MiB part.
- Gap seeding writes to Elasticsearch directly. Locally, add the ES URL as a third field of the target (`"elastic:changeme|http://localhost:5604/kbn|http://localhost:9200"`) or set `ES_URL`.
- Every part runs against one target locally, so there's no `main` side to compare with. `safe_wipe` runs against the same target.
- Expect every step `200` with the step's rule count, and `restarted=no`.
- There's no APM locally, so skip § 6. `steps.tsv` is enough to catch broken steps.

---

## 8. After the run — `SUMMARY.md`

Write `$RESULTS/SUMMARY.md` section by section, as the numbers come in. It must stand alone: a reader shouldn't need this guide, the conversation that produced it, or the run folder's other files.

Sources: `apm_steps.tsv` for heap and RSS, `steps.tsv` for HTTP, seconds, rule count and restarts, `windows.tsv` for the run window.

Required sections, in this order:

1. **Title** with the scope, e.g. "Rule bulk actions on 1 GB ECH: `main` vs PR #312706".
2. **Setup**: one short paragraph, plus a table of both stacks (deployment name, Kibana build SHA linked to its commit). Say what the PR changes, how rules are seeded and selected, the pause between steps, and the run window (the first and last rows of `windows.tsv`). Define each memory column (start, peak, after, RSS) as in § 6, including that "after" isn't reachable heap.
3. **TL/DR**: two or three sentences. Did every step pass, the peak heap range against the limit, `main` vs PR at 2,500 rules (heap and time), and any red flag.
4. **Part 1 results**: one table per stack (`main`, then PR), then a side-by-side table. Link each step name to the action's handler in `route.ts` (`…/rule_management/api/rules/bulk_actions/route.ts#L<from>-L<to>`) at that stack's commit.

   | # | Step | Rules | HTTP | Time (s) | Start (MB) | Peak (MB) | Δ Peak | After (MB) | Δ After | RSS peak (MB) |
   |---|------|------:|---|------:|------:|------:|------:|------:|------:|------:|

   | # | Step | Rules | Time `main` → PR (s) | Peak `main` → PR (MB) | RSS peak `main` → PR (MB) |
   |---|------|------:|---|---|---|

   Bold anything notable (a failure, a restart, a clear win or loss). If `main` restarted, add a short paragraph: when `/api/status` went down and came back, and the heap and RSS just before.
5. **Part 1 chart**: `![Part 1 heap and RSS](./heap_part1.png)`.
6. **Part 2 results**: same layout as Part 1: one table per stack (`main`, then PR), a side-by-side table, then `![Part 2 heap and RSS](./heap_part2.png)`. For each `main` step, say whether it returned 400 (cap), restarted, or survived. A `main` row after a restart reads heap from a fresh process, so mark it.
7. **Notes**: what the Δ columns are relative to and when Start is inflated; how heap after and time scale with size; restarts (which step, which stack); timeouts at ~120 s; anything retried; how RSS compared with 1,024 MB. Name the raw files (`apm_steps.tsv`, `apm_heap.tsv`, `steps.tsv`, `windows.tsv`, `logs/`).
8. **Takeaways**, numbered, one or two lines each:
   - Where's the limit? The largest size per action that passed on 1 GB, and the first failure, if any.
   - Does peak heap grow with size? Highest peak and its margin to the limit.
   - Is anything retained? Heap after across steps.
   - RSS against 1,024 MB.
   - No regression? PR vs `main` time and peak heap for P1–P6.
   - What does rule state cost on delete? P5 (1,000 previously enabled, 100 of them with backfills, 1,500 never enabled) minus P6 (all never enabled), on each stack.

Don't commit raw run folders. To check results in, copy only what the user asks for (usually `SUMMARY.md` and the charts) to `$BENCH_ROOT/published/<same-stamp>/`. Never publish `env.*.sh`, passwords or `logs/`.

---

## 9. Checklist

- [ ] Told the user what's needed (Vault/Cloud auth, plan with 25 MiB import and APM at 500 ms, `~/config/apm.creds`)
- [ ] User confirmed both image SHAs (main snapshot + PR head)
- [ ] Both deployments fresh (≤ 2,500 rules), UP via `check_instances.sh`
- [ ] `env.main.sh`, `env.pr.sh`, `env.both.sh` written in `$RESULTS` (not committed)
- [ ] Scripts written from this guide (§ 1), `bash -n` and `py_compile` OK
- [ ] Fixtures generated (§ 2): four parts, ~21 MiB each
- [ ] `APM_ENV_MAIN` / `APM_ENV_PR` set, and `apm_heap.py --check` shows ~0.5 s on both (§ 6)
- [ ] Optional: local dry run passed (§ 7)
- [ ] Launched as a background command; `DONE.txt` present
- [ ] `apm_heap.py` and `plot_heap.py` run (§ 6)
- [ ] `SUMMARY.md` written; published only if asked

---

## Anti-patterns

| Don't | Do instead |
|---|---|
| Wipe more than ~2,500 rules on `main` with one delete | `safe_wipe` (ids, 500 per call); a single delete OOMs on 1 GB above that |
| Select by `ids` in a timed step | Select by `query`; `ids` are capped at 1,000 per request (only `safe_wipe` uses them) |
| Import the same part twice to grow the set | Import a different part; the same file overwrites |
| Reuse one edit tag across levels | New tag per level, or rules are skipped as "not modified" |
| Leave thousands of rules enabled | Disable straight after each enable |
| Read a curl error at ~120 s as OOM | Check `restarted` in `steps.tsv`; no restart = socket timeout |
| `nohup … &` from a one-shot agent shell | Keep-alive background command (Cursor `block_until_ms: 0`, Claude Code `run_in_background`) |
| Report heap or RSS from `/api/status` | Use APM at 500 ms (§ 6); `/api/status` is for restarts only |
| Pull APM right after `DONE.txt` | Wait ~1 minute so the last samples are indexed |
| Commit `env.*.sh`, passwords, logs or fixtures | Keep them local |
