# Agent runbook: rule bulk action batching bench (main vs PR #312706, 1 GB ECH)

Self-contained. An agent with only this file can deploy (or reuse) two 1 GB ECH Kibanas, generate the fixtures, run every scenario, and write `SUMMARY.md`. Every script it needs is in this file as a template.

Do **not** invent credentials. Do **not** commit `env.*.sh`, passwords or raw logs.

Shell against ECH / QAF: request Cursor tool permission **`all`** (the sandbox blocks cloud).

---

## Goal

[PR #312706](https://github.com/elastic/kibana/pull/312706) (issue [#304647](https://github.com/elastic/kibana/issues/304647)) changes `POST /api/detection_engine/rules/_bulk_action` to resolve rule ids first and then process rules in batches of 1,000. On `main`, a bulk delete of ~4,000+ rules runs a 1 GB Kibana out of heap and restarts it.

This bench answers two questions:

1. **No regression:** at sizes `main` can handle, is the PR as fast as `main`, and does it use no more heap?
2. **New limits:** how far can the PR go (5,000 → 7,500 → 10,000 rules) on 1 GB before it slows down badly, times out or runs out of heap?

Per step it records wall time, HTTP status, rule counts, peak heap during the step, and whether Kibana restarted.

Expect ~15 minutes for Part 1 and ~45–65 minutes for Part 2 on ECH (seeding a 2,500-rule part takes ~20 s; the 10,000-rule steps take ~100–135 s each).

---

## Scenarios — what we measure and why

### Limits this PR changes

| Action | Limit on `main` | Limit with the PR |
|---|---|---|
| `delete` | 10,000, but OOMs on 1 GB from ~4,000 | 10,000 |
| `enable` / `disable` | 1,000 (alerting rejects more ids in one call) | 10,000 (alerting gets ≤ 1,000 per batch) |
| `edit` | 2,000 | 10,000 |

All actions select rules with a `query`. Requests with `ids` are capped at 1,000 ids for every action, so they can't test these sizes. `duplicate`, `export`, `run` and `fill_gaps` are left out: their limits didn't change, and `duplicate` grows the rule set, which makes the `main` side crash on cleanup.

### Part 1 — like-for-like at 2,500 rules (both stacks)

2,500 is below where `main` runs out of heap (~4,000), so both stacks survive and can be compared. Each step sticks to `main`'s caps, except P4 and P5, which deliberately go over them to record the limit change.

| # | Step | Rules | Why it exists |
|---|---|---|---|
| P1 | Enable (`tags:sub-1k`) | 1,000 | Largest enable `main` accepts. Compares enable speed and heap. |
| P2 | Disable (`tags:sub-1k`) | 1,000 | Same for disable. Also puts P1's rules back to disabled. |
| P3 | Edit `add_tags: ["bench-2k"]` (`tags:sub-2k`) | 2,000 | Largest edit `main` accepts. Compares edit speed and heap. |
| P4 | Enable all | 2,500 | Over `main`'s enable cap. Expect `main` to fail and the PR to succeed. |
| P5 | Disable all | 2,500 | Same for disable, and leaves every rule disabled. |
| P6 | Delete all | 2,500 | Headline comparison: the issue's action at a size `main` survives. |

### Part 2 — limits (PR stack only)

`main` is left out, because it would run out of heap and restart. Rules are disabled again straight after each enable, so thousands of enabled rules don't keep running and skew the next step.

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

**Where the memory goes.** `main` loads every matched rule in full up front and keeps it for the whole request. Alerting then returns a second full copy of every processed rule, and the response adds an API-shaped copy plus one JSON string. The PR keeps only one batch of 1,000 full rules at a time. What still grows with the rule count is the API-shaped results and the JSON string, because the response format didn't change.

**Baseline from the issue.** [This comment](https://github.com/elastic/kibana/issues/304647#issuecomment-7160807489) measured a delete of 4,000 rules on `main`: local dev mode, 900 MB heap cap, a 100 ms in-process sampler, and a forced GC at each step. Per rule, the up-front fetch and the accumulated deleted rules each retain about 13–15 KB. Retained heap grew ~115 MB over 4,000 rules. Each 1,000-rule chunk peaked 135–230 MB above that retained heap. This bench can't reproduce those numbers: it needs a patched Kibana, and it gets 5 s samples instead of 100 ms. Use them for the scale of things, not as figures to compare against.

**Expected, Part 1 (`main` vs PR):**

| Step | Expectation | Why |
|---|---|---|
| P1, P2 (1,000) | Same heap on both | A single batch. The PR only adds an ids-only search. |
| P3 (2,000) | PR the same or a bit lower | `main` holds all 2,000 full rules. The PR holds 1,000 at a time. |
| P4, P5 (2,500) | `main` fails but still spikes. PR passes, with a similar or lower peak. | `main` loads and validates all 2,500 rules before alerting rejects more than 1,000 ids. |
| P6 (2,500) | PR lower, by roughly 35–75 MB | `main` keeps the full fetch and the deleted rules (~13–15 KB per rule each, so ~35 MB each at 2,500). |

At 2,500 rules, the per-batch spike (~150–250 MB) is similar on both stacks and can hide the difference. A PR that matches `main` at P6 is still a pass. A PR clearly **higher** than `main` on any step is a red flag.

**Expected, Part 2 (PR only):**

- Peak heap grows slowly and roughly linearly with the rule count: only the API-shaped results and the JSON string scale with size, not the full rules.
- Edit and delete peaks are higher than enable and disable at the same size, because their results carry more per rule.
- L10-3 (dry run) should barely move the heap. It keeps counts only.

**Red flags:**

- Any restart (`restarted=yes`), or an `http=000` poll during a step: an out-of-memory crash.
- A peak within ~10% of `heap_limit_mb`: close to crashing, even if the step passed.
- A jump in peak between sizes, much bigger than the size increase, instead of steady growth.
- `heap_before` creeping up from step to step on either stack: something is retained after the request ends.
- `rss_mb` in `heap.tsv` approaching the container's 1 GB, even with the heap under its limit: the container can be OOM-killed on RSS alone.

**Caveats:**

- Kibana refreshes heap every 5 s, so the peak is a lower bound. Steps under ~10 s get only one or two samples. Compare trends across steps and sizes, not single numbers.
- `heap_before` can be higher than the peak when garbage from the previous import is collected during the step. That's GC timing, not a bug.
- Heap after GC (what's still reachable) can't be measured on ECH. Leave it out rather than estimate it.

---

## Prerequisites — tell the user

- **Two ECH deployments** on the QAF plan `sdesalas3_security_oom_testing` (1 GB Kibana, `gcp-us-west2`, no autoscaling). One runs a `main` image, the other the PR image. Same plan, same size, so they compare.
- The plan's Kibana `user_settings_yaml` must include `xpack.siem.maxRuleImportPayloadBytes: 26214400` (25 MiB). A 2,500-rule fixture is ~21 MB. Without it, seeding fails.
- Optional, for traces: the plan's `elastic.apm.*` block points at a live monitoring cluster, and `~/config/apm.creds` holds that cluster's ES creds. Not needed for wall time or heap: this bench reads heap from Kibana's own `/api/status`.
- Vault OIDC + `~/.elastic/cloud.json` are the user's job. Never invent Cloud API keys or passwords.
- Start from **fresh** deployments, or ones with ≤ 2,500 rules. The pre-wipe deletes every rule, and on `main` that alone OOMs above ~4,000.

Suggested line to the user before creating anything:

> Need Vault/Cloud auth working, and plan `sdesalas3_security_oom_testing` with the 25 MiB import limit. APM is optional. OK to create two fresh deployments (main + PR)?

Requires on PATH: `bash`, `curl`, `jq`, `python3`, `qaf`, `docker` (manifest inspect). Optional: `gh`.

---

## Layout (paths relative to this guide)

This file lives at `.knowledge/guides/bulk_action_batching_bench.md`:

```bash
GUIDE_DIR="$(cd /path/to/.knowledge/guides && pwd)"
SCRIPTS="$GUIDE_DIR/../scripts/bulk-primitives"   # existing drivers, used unchanged
DATA="$GUIDE_DIR/../data/rules-import"             # source fixture; generated parts land here
BENCH_ROOT="$GUIDE_DIR/../benchmarks"              # run output (local only, not git)
```

| What | Where |
|---|---|
| Existing drivers (used unchanged) | `$SCRIPTS/parallel_import_rules.sh`, `$SCRIPTS/parallel_bulk_action.sh`, `$SCRIPTS/check_instances.sh` |
| Source fixture | `$DATA/1000disabled-rules.ndjson` (1,000 disabled rules) |
| Generated fixtures (§ 2) | `$DATA/2500disabled-rules.part{1..4}.ndjson` |
| Run output | `$BENCH_ROOT/<UTC>.bulk-batching-<shortsha>/` |
| Templates in this file | `gen_rule_parts.py` (§ 2), `sample_status.sh` (§ 3), `run_bench.sh` (§ 4) |

The existing drivers read `TARGETS` from `PARALLEL_ENV_FILE`. Each entry is `"user:password|https://kibana-url"`; several entries run in parallel.

- `parallel_import_rules.sh`: `IMPORT_FILE=<ndjson>`; `DELETE=0` imports on top (`DELETE=1` deletes all rules first). Import uses `overwrite=true`.
- `parallel_bulk_action.sh`: `ACTION=enable|disable|delete|edit`; `QUERY=<KQL>` (default `""` = all rules); `EDIT_BODY=<json array>` for edit; `DRY_RUN=true|false`. Prints `[label] <- HTTP <code> in <secs>s | <first 120 chars of body>` per target.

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

§ 2–4 hold three templates. This copies them into `$RESULTS` exactly as written:

```bash
python3 - "$GUIDE_DIR/bulk_action_batching_bench.md" "$RESULTS" <<'PY'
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
]:
    path = os.path.join(out, name)
    open(path, "w").write(block(section, start))
    os.chmod(path, 0o755)
    print(path)
PY
bash -n "$RESULTS/run_bench.sh" && bash -n "$RESULTS/sample_status.sh" \
  && grep -q 'summarize()' "$RESULTS/run_bench.sh" && echo OK
```

---

## 2. Fixtures — four parts of 2,500 rules

Import matches on `rule_id`, so importing the same file twice overwrites instead of adding. To climb from 2,500 to 10,000 without wiping, each part needs its own rule ids:

| File | Adds | Total after import |
|---|---|---|
| `2500disabled-rules.part1.ndjson` | 2,500 | 2,500 |
| `2500disabled-rules.part2.ndjson` | 2,500 | 5,000 |
| `2500disabled-rules.part3.ndjson` | 2,500 | 7,500 |
| `2500disabled-rules.part4.ndjson` | 2,500 | 10,000 |

Each part cycles through `1000disabled-rules.ndjson` and rewrites `rule_id` (`bench-p<part>-<n>`) and `name`, forces `enabled: false`, and drops the saved-object `id`. Part 1 also tags its first 1,000 rules `sub-1k` and its first 2,000 `sub-2k`, so Part 1's steps can stay inside `main`'s caps.

Write `$RESULTS/gen_rule_parts.py`, then run it once. It's skipped if the parts already exist.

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
subsets = {"sub-1k": 1000, "sub-2k": 2000}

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

It polls `GET /api/status` on every target and appends one row per target to `heap.tsv`. Kibana refreshes these metrics every `ops.interval` (5 s by default), so polling faster adds nothing, and the peak heap is only accurate to ±5 s. A failed poll (`http=000`), a `pid` change or an `uptime_ms` drop means Kibana went down or restarted.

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
| `ENV_BOTH` | `env.both.sh` | Targets for Part 1 (main + PR) and for the heap sampler. Relative paths resolve from `$RESULTS` |
| `ENV_PR` | `env.pr.sh` | Target for Part 2 (PR only). Relative paths resolve from `$RESULTS` |
| `RUN_PARTS` | `1 2` | Which parts to run |
| `SEED_SPLIT` | `1` | Import each 2,500-rule part in N chunks. Use `2` when the import limit is below ~22 MB (local dev default is 10–20 MiB) |
| `COOLDOWN` | `15` | Seconds to wait after each step, so heap settles and the next step's peak isn't mixed with this one's |

Only steps are timed. Seeds and wipes are logged but not timed. A step's peak heap is the highest sample from its start until 5 s after it ends (one sampling interval).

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
RUN_PARTS="${RUN_PARTS:-1 2}"
SEED_SPLIT="${SEED_SPLIT:-1}"
COOLDOWN="${COOLDOWN:-15}"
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

# step <id> <env file> <notes> VAR=value... → one timed parallel_bulk_action.sh run
step() {
  local id="$1" env="$2" notes="$3" from to
  shift 3
  local logfile="$RESULTS/logs/${id}.log"
  from="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  log "START $id  $notes"
  env PARALLEL_ENV_FILE="$env" "$@" ./parallel_bulk_action.sh >"$logfile" 2>&1
  to="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  printf '%s\t%s\t%s\t%s\n' "$id" "$from" "$to" "$notes" >>"$RESULTS/windows.tsv"
  record "$id" "$logfile"
  log "END $id  $(grep -hE '<- HTTP|curl' "$logfile" | cut -c1-160 | tr '\n' ' ')"
  sleep "$COOLDOWN"
}

# seed <part> <env file> → import 2500disabled-rules.part<part>.ndjson on top (DELETE=0), untimed
seed() {
  local part="$1" env="$2" file="$DATA/2500disabled-rules.part$1.ndjson" tmp lines chunk
  local logfile="$RESULTS/logs/seed-part$part-$(date -u +%H%M%S).log"
  log "SEED part$part → $(basename "$env") (chunks=$SEED_SPLIT)"
  tmp="$(mktemp -d -t kbn_seed_XXXX)"
  lines="$(wc -l <"$file")"
  split -l $(( (lines + SEED_SPLIT - 1) / SEED_SPLIT )) "$file" "$tmp/chunk."
  for chunk in "$tmp"/chunk.*; do
    mv "$chunk" "$chunk.ndjson"
    PARALLEL_ENV_FILE="$env" DELETE=0 IMPORT_FILE="$chunk.ndjson" ./parallel_import_rules.sh \
      >>"$logfile" 2>&1
  done
  rm -rf "$tmp"
  log "SEED part$part done: $(grep -hE '<- HTTP' "$logfile" | cut -c1-160 | tr '\n' ' ')"
  sleep 5
}

wipe() {
  log "WIPE all rules → $(basename "$1")"
  PARALLEL_ENV_FILE="$1" ACTION=delete ./parallel_bulk_action.sh >>"$RESULTS/logs/wipe.log" 2>&1
  sleep 5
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

log "RESULTS=$RESULTS  ENV_BOTH=$ENV_BOTH  ENV_PR=$ENV_PR  RUN_PARTS=$RUN_PARTS  SEED_SPLIT=$SEED_SPLIT"
PARALLEL_ENV_FILE="$ENV_BOTH" ./check_instances.sh 2>&1 | tee -a "$RESULTS/driver.log"

if [[ " $RUN_PARTS " == *" 1 "* ]]; then
  notify "Starting Part 1, main versus PR at 2,500 rules."
  wipe "$ENV_BOTH"
  seed 1 "$ENV_BOTH"
  step P1 "$ENV_BOTH" "enable 1,000 (tags:sub-1k)" ACTION=enable 'QUERY=alert.attributes.tags:"sub-1k"'
  step P2 "$ENV_BOTH" "disable 1,000 (tags:sub-1k)" ACTION=disable 'QUERY=alert.attributes.tags:"sub-1k"'
  step P3 "$ENV_BOTH" "edit add_tags bench-2k, 2,000 (tags:sub-2k)" ACTION=edit \
    'QUERY=alert.attributes.tags:"sub-2k"' 'EDIT_BODY=[{"type":"add_tags","value":["bench-2k"]}]'
  step P4 "$ENV_BOTH" "enable all 2,500 (over main's cap)" ACTION=enable
  step P5 "$ENV_BOTH" "disable all 2,500 (over main's cap)" ACTION=disable
  step P6 "$ENV_BOTH" "delete all 2,500" ACTION=delete
fi

if [[ " $RUN_PARTS " == *" 2 "* ]]; then
  notify "Starting Part 2, PR limits from 5,000 to 10,000 rules."
  wipe "$ENV_PR"
  seed 1 "$ENV_PR"
  seed 2 "$ENV_PR"
  step L5-1 "$ENV_PR" "enable all 5,000" ACTION=enable
  step L5-2 "$ENV_PR" "disable all 5,000" ACTION=disable
  step L5-3 "$ENV_PR" "edit add_tags bench-5k, 5,000" ACTION=edit 'EDIT_BODY=[{"type":"add_tags","value":["bench-5k"]}]'
  step L5-4 "$ENV_PR" "delete all 5,000" ACTION=delete
  for part in 1 2 3; do seed "$part" "$ENV_PR"; done
  step L7-1 "$ENV_PR" "enable all 7,500" ACTION=enable
  step L7-2 "$ENV_PR" "disable all 7,500" ACTION=disable
  step L7-3 "$ENV_PR" "edit add_tags bench-7.5k, 7,500" ACTION=edit 'EDIT_BODY=[{"type":"add_tags","value":["bench-7.5k"]}]'
  step L7-4 "$ENV_PR" "delete all 7,500" ACTION=delete
  for part in 1 2 3 4; do seed "$part" "$ENV_PR"; done
  step L10-1 "$ENV_PR" "enable all 10,000" ACTION=enable
  step L10-2 "$ENV_PR" "disable all 10,000" ACTION=disable
  step L10-3 "$ENV_PR" "edit dry run add_tags, 10,000" ACTION=edit DRY_RUN=true 'EDIT_BODY=[{"type":"add_tags","value":["bench-10k"]}]'
  step L10-4 "$ENV_PR" "edit add_tags bench-10k, 10,000" ACTION=edit 'EDIT_BODY=[{"type":"add_tags","value":["bench-10k"]}]'
  step L10-5 "$ENV_PR" "delete all 10,000" ACTION=delete
fi

sleep 10
summarize | tee -a "$RESULTS/driver.log"
notify "Bulk batching bench finished."
echo done >"$RESULTS/DONE.txt"
```

Outputs in `$RESULTS`:

| File | Contents |
|---|---|
| `steps.tsv` | **The result table**: one row per step and target — HTTP, seconds, rules count, heap before, peak heap, heap limit, restarted |
| `timings.tsv` | Raw per-target results parsed from each step log |
| `windows.tsv` | UTC start/end per step (for APM digs) |
| `heap.tsv` | Every `/api/status` sample |
| `logs/<step>.log`, `logs/seed-part<N>-<time>.log`, `logs/wipe.log` | Raw driver output |
| `driver.log`, `DONE.txt` | Progress; `DONE.txt` appears when finished |

---

## 5. Launch (keep-alive — required)

Do **not** `nohup ./run_bench.sh &` or `disown` from a short agent shell: the parent exits and the driver dies mid-step.

Run it as the agent's long-lived background command (`block_until_ms: 0`), then watch `driver.log`:

```bash
cd "$RESULTS" && ./run_bench.sh 2>&1 | tee ./run.out
```

A hung step is left to finish; never kill it. Done when `DONE.txt` exists and the process exits 0.

Order matters on ECH: Part 1 first (both stacks), then Part 2 (PR only). If `main` restarts during Part 1, wait for it to come back and note it in `SUMMARY.md`. That's the issue reproducing, and is a result too.

---

## 6. Local dry run (check the guide works before spending ECH time)

Any local Kibana works. The numbers mean nothing (dev mode, no 1 GB heap cap); the point is to catch broken steps. Part 1 + Part 2 take ~15 minutes locally.

```bash
RESULTS="$BENCH_ROOT/$(date -u +%Y-%m-%dT%H%M).bulk-batching-local-<shortsha>"
mkdir -p "$RESULTS/logs"
printf 'TARGETS=("elastic:changeme|http://localhost:5604/kbn")\n' >"$RESULTS/env.local.sh"
# write the scripts (§ 1) and fixtures (§ 2), then:
cd "$RESULTS" && ENV_BOTH=env.local.sh ENV_PR=env.local.sh SEED_SPLIT=2 ./run_bench.sh 2>&1 | tee ./run.out
```

- Adjust the URL to your local Kibana (include any `server.basePath`, e.g. `/kbn`).
- `SEED_SPLIT=2` because local `xpack.securitySolution.maxRuleImportPayloadBytes` is usually 10–20 MiB, below one 21 MiB part.
- Part 1 runs against one target locally, so there's no `main` side to compare with.
- Expect every step `200` with the step's rule count, and `restarted=no`.

---

## 7. After the run — `SUMMARY.md`

Write `$RESULTS/SUMMARY.md`. It must stand alone: a reader shouldn't need this guide.

Required sections:

1. **Title** and one line of scope (main vs PR #312706, 1 GB ECH).
2. **Targets**: deployment names, Kibana hosts (no passwords), both image SHAs, plan name, heap limit from `steps.tsv`, and the run window (first and last rows of `windows.tsv`).
3. **Scenarios**: copy the Part 1 and Part 2 tables from this guide, including the "Why it exists" column.
4. **Part 1 results**: one row per step, with `main` and PR side by side.

   | # | Step | Rules | main: HTTP / s / peak heap MB | PR: HTTP / s / peak heap MB | Restart? |
   |---|---|---|---|---|---|

5. **Part 2 results**: PR only, one row per step, with the same columns minus `main`.
6. **Verdict**, one line each:
   - No regression? PR vs `main` wall time and peak heap for P1–P3 and P6.
   - Limit change confirmed? Did P4/P5 fail on `main` and pass on the PR?
   - Where's the limit? The largest size per action that passed on 1 GB, and the first failure, if any.
   - Heap: did anything in "What to look for in heap" show up? Name the step and the numbers. "None" is a valid answer.
7. **Notes**: restarts (which step, which stack), timeouts at ~120 s, anything that needed a retry. Peak heap is accurate to ±5 s (one sample).

Pull the numbers:

```bash
column -t -s $'\t' "$RESULTS/steps.tsv"
```

Don't commit raw run folders. To check results in, copy only what the user asks for (usually `SUMMARY.md`) to `$BENCH_ROOT/published/<same-stamp>/`. Never publish `env.*.sh`, passwords or `logs/`.

---

## 8. Checklist

- [ ] Told the user what's needed (Vault/Cloud auth, plan with 25 MiB import); APM optional
- [ ] User confirmed both image SHAs (main snapshot + PR head)
- [ ] Both deployments fresh (≤ 2,500 rules), UP via `check_instances.sh`
- [ ] `env.main.sh`, `env.pr.sh`, `env.both.sh` written in `$RESULTS` (not committed)
- [ ] Scripts written from this guide (§ 1), `bash -n` OK
- [ ] Fixtures generated (§ 2): four parts, ~21 MiB each
- [ ] Optional: local dry run passed (§ 6)
- [ ] Launched via keep-alive terminal; `DONE.txt` present
- [ ] `SUMMARY.md` written; published only if asked

---

## Anti-patterns

| Don't | Do instead |
|---|---|
| Wipe or delete more than ~4,000 rules on `main` | Keep `main` at ≤ 2,500 rules; it OOMs on 1 GB above that |
| Select by `ids` | Select by `query`; `ids` are capped at 1,000 per request |
| Import the same part twice to grow the set | Import a different part; the same file overwrites |
| Reuse one edit tag across levels | New tag per level, or rules are skipped as "not modified" |
| Leave thousands of rules enabled | Disable straight after each enable |
| Read a curl error at ~120 s as OOM | Check `restarted` in `steps.tsv`; no restart = socket timeout |
| `nohup … &` from a one-shot agent shell | Keep-alive background command (`block_until_ms: 0`) |
| Commit `env.*.sh`, passwords, logs or fixtures | Keep them local |
