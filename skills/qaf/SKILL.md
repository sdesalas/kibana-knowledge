---
name: qaf
description: Create and manage Elastic Cloud Hosted (ECH) deployments with the local QAF CLI. Use when the user invokes /qaf, or asks to create, list, describe, upgrade, register, deregister, or remove ECH / Elastic Cloud deployments, compare main vs a PR, pick a kibana-cloud image, or clean up QAF-registered clusters.
---

# QAF — Elastic Cloud Hosted deployments

Operational recipe for the local [QAF](https://github.com/elastic/qaf) CLI. Install and auth are documented upstream:

→ [QAF getting started](https://codex.elastic.dev/r/apps-dx/qaf/getting-started) (also `docs/getting-started/installation.md` in a local clone, typically `~/Code/elastic/qaf`)

Config lives under `~/.qaf/config`. Registered deployments live under `~/.qaf/data`.

## When this skill triggers

The user says `/qaf`, or asks to create / manage / compare / tear down ECH deployments via QAF.

## Agent rules

- **Auth is the user's job.** If a command 401s or secrets are missing, tell them the Auth steps and wait. Do not read Vault, copy tokens, write `~/.elastic/cloud.json`, or pass `EC_API_KEY` around.
- **Ask before resolving a Kibana image.** Latest snapshot of `main`? A PR number? Both? Do not guess.
- **Ask before cleanup.** `list` first, then ask which names to drop. Never `remove-all` unless they clearly want every registered cluster destroyed.
- `deregister` ≠ `remove`. `remove` shuts down the ECH cluster (stops billing). `deregister` only forgets it in `~/.qaf/data`.
- A 401 on `list` / `describe` is a stale Cloud API key — not a deleted cluster. Gone is a 410 on `describe`.

## 1. CLI map

`qaf` is a Typer CLI. Nested `--help` is the source of truth if something is not covered here:

```bash
qaf --help
qaf elastic-cloud --help
qaf elastic-cloud deployments --help
qaf elastic-cloud deployments create --help
```

| Command | What it does |
| --- | --- |
| `qaf vault …` | Vault helpers (mostly CI secret preload). Day-to-day login is the `vault` CLI, not this. |
| `qaf elastic-cloud deployments create` | Create an ECH deployment from a cloud plan |
| `qaf elastic-cloud deployments list` | List deployments QAF knows about |
| `qaf elastic-cloud deployments describe <name>` | Name, region, Kibana/ES URLs, build hash |
| `qaf elastic-cloud deployments manage <name>` | Open the ECH console page in a browser |
| `qaf elastic-cloud deployments upgrade <name> <version>` | Upgrade a registered deployment |
| `qaf elastic-cloud deployments register` | Attach an existing ECH deployment to QAF |
| `qaf elastic-cloud deployments deregister <name>` | Drop it from QAF’s register; **leave ECH running** |
| `qaf elastic-cloud deployments remove <name>` | **Shut down** the ECH deployment and drop the register entry |
| `qaf elastic-cloud deployments configure-for-performance-journeys <name>` | Post-create tweak for performance journeys |

Flags and env vars are the same knobs. `create --help` shows the mapping (`--plan` / `EC_PLAN`, `--kb-docker-image` / `KIBANA_DOCKER_IMAGE`, …).

### CLI Help (QAF 26.7.0)

Output from `qaf ... deployments create --help` command:

| Flag | Env | Notes |
| --- | --- | --- |
| `--stack-version` *(required)* | `STACK_VERSION` | e.g. `9.6.0-SNAPSHOT` |
| `--deployment-name` | `EC_DEPLOYMENT_NAME` | Becomes APM environment if the plan templates it |
| `--environment` | `EC_ENV` | default `qa` → use `production` |
| `--region` | `EC_REGION` | default `aws-eu-west-1` → use `gcp-us-west2` for CFT / custom Kibana YAML |
| `--plan` | `EC_PLAN` | loads `~/.qaf/config/cloud_plans/<plan>.yml` |
| `--autoscaling` / `--no-autoscaling` | `EC_AUTOSCALING_ENABLED` | default **on** → pass `--no-autoscaling` |
| `--sso` / `--no-sso` | `EC_SSO_ENABLED` | default **on** → pass `--no-sso` |
| `--solution-type` | `EC_SOLUTION_TYPE` | `classic` (default) \| `search` \| `observability` \| `security` |
| `--kb-docker-image` | `KIBANA_DOCKER_IMAGE` | `kibana-ci/kibana-cloud:<stack>-<sha>` |
| `--es-docker-image` | `ELASTICSEARCH_DOCKER_IMAGE` | rarely needed |
| `--no-snapshot-repo` | `ADD_QAF_SNAPSHOT_REPO=false` | **Skip if Vault is not logged in.** Without this, create can fail *after* the cluster is already up/healthy while adding the GCS snapshot SA. |
| `--no-stack-api-key` | `CREATE_QAF_STACK_API_KEY=false` | default creates `elastic-qaf` key |
| `--self-monitoring` | `EC_SELF_MONITORING_ENABLED` | default off |

Optional: `EC_API_TRANSPORT_DELAY_ENABLED=true` (jitter on Cloud API calls).

## 2. Before you create anything

One-time, from the upstream install guide:

- Python 3.11 and `qaf` on `PATH` (`uv tool install --python 3.11 git+https://github.com/elastic/qaf`). Check with `qaf version`.
- Auth: Vault login **and** Elastic Cloud API keys (see below).
- A plan file at `~/.qaf/config/cloud_plans/<plan>.yml`. QAF loads `EC_PLAN=foo` as `foo.yml`.

### Auth — suggest it, do not do it

Two separate credentials. Logging into Vault does **not** refresh Cloud API keys. QAF locally reads `~/.elastic/cloud.json` (or `EC_SECRETS_FILE`); it does not use the Vault token for ECH calls. `qaf vault` preload will also skip if `cloud.json` already exists, so it will not fix a stale key.

1. Vault (OIDC in a real terminal; it opens a browser):

```bash
export VAULT_ADDR=https://secrets.elastic.co
vault login -method oidc
```

2. Elastic Cloud API keys in `~/.elastic/cloud.json`. Need a key for the environment (`production`, `staging`, or `qa`). Create / copy a production key from [cloud.elastic.co/organization/keys](https://cloud.elastic.co/organization/keys) and put it under `api_key.production`.

If `qaf elastic-cloud deployments list` 401s (`The supplied authentication is invalid`), the key in `cloud.json` is stale. Same fix: suggest the user update it from that page, then retry `list`.

QAF defaults that will surprise you if you omit them:

| Knob | QAF default | Typical for these deploys |
| --- | --- | --- |
| `EC_ENV` | `qa` | `production` |
| `EC_REGION` | `aws-eu-west-1` | `gcp-us-west2` (CFT; see below) |
| `EC_AUTOSCALING_ENABLED` | `true` | `false` (most custom plans assume this) |
| `EC_SSO_ENABLED` | `true` | `false` |

Custom Kibana YAML (APM, experimental flags, Fleet registry URL, …) only applies in Cloud First Testing (CFT) regions. Those are `gcp-us-west2` and `aws-eu-west-1`. Use one of those if the plan injects `user_settings_yaml`.

`EC_API_TRANSPORT_DELAY_ENABLED=true` adds jitter to Elastic Cloud API calls. Useful when creating several deploys; optional.

## 3. Cloud plans and APM

The plan is not just sizing. Kibana `user_settings_yaml` in the plan is what points the instance at the monitoring cluster. Without `elastic.apm.*`, you still get an ECH deploy — you just get no traces, so you cannot compare memory or latency in APM.

`elastic.apm.environment` should be the deployment name (plans usually template this as `{{ deployment_name }}`). That is how you filter `main` vs a PR in APM.

A plan that is wired for monitoring looks like this in the Kibana user settings (host hex is fake; token stays in the local plan file, not here):

```yaml
elastic.apm.active: true
elastic.apm.serverUrl: https://monitoring-cluster-for-local-kibana-develop-a1b2c3.apm.europe-west1.gcp.cloud.es.io
elastic.apm.secretToken: <apm-secret-token>
elastic.apm.transactionSampleRate: 1
elastic.apm.transactionMaxSpans: 5000
elastic.apm.metricsInterval: 500ms
elastic.apm.environment: {{ deployment_name }}
```

Confirm the `serverUrl` in **the user's** plan is still the live monitoring cluster before relying on it. The host can change.

Current local example used for Security perf / OOM work: `EC_PLAN=sdesalas3_security_oom_testing` → `~/.qaf/config/cloud_plans/sdesalas3_security_oom_testing.yml`. Use whatever plan on disk actually has the APM block above.

QAF also passes `deployment_name`, `stack_version`, `region`, `autoscaling_enabled`, and any `EC_PLAN_PROP_*` env vars into the Jinja template (`EC_PLAN_PROP_FLEET_REGISTRY_URL` becomes `fleet_registry_url`).

## 4. Pick a Kibana image

If no target is stated, **ask first**:

- latest snapshot of `main`?
- a released stack version (e.g. `9.5.4`)?
- a specific PR (number)?
- both (baseline + PR), or more than one PR?

Then follow the matching subsection.

For **main / released snapshots**, version lists and SHAs come from the public Artifacts API (same data the unified snapshot feed is built from) — do **not** guess from Buildkite for those.

For **PR builds**, the published image lives in a **different** repo and the SHA is whatever Buildkite built (often not the current PR head). Prefer the image string from the PR’s Buildkite cloud step over constructing a tag yourself.

Two image repos (do not mix them up):

```text
# main / snapshot tip (Artifacts API SHA)
docker.elastic.co/kibana-ci/kibana-cloud:<stack_version>-<kibana_commit>

# PR cloud builds (Buildkite SHA — may lag PR head)
docker.elastic.co/kibana-ci/kibana-cloud-pr:<stack_version>-<kibana_commit>
```

`STACK_VERSION` is the snapshot train, e.g. `9.7.0-SNAPSHOT`. Confirm with `docker manifest inspect` before you create. Released stacks skip a custom image (see below).

### Latest snapshot on `main`

There is no `…/latest/main.json`. Use the snapshot **version**, not the branch name.

```bash
# current snapshot train (last *-SNAPSHOT in the versions list)
SNAP=$(curl -sS https://artifacts-api.elastic.co/v1/versions \
  | jq -r '.versions[] | select(endswith("-SNAPSHOT"))' | tail -1)
# e.g. 9.6.0-SNAPSHOT

BUILD=$(curl -sS "https://artifacts-api.elastic.co/v1/versions/${SNAP}/builds" \
  | jq -r '.builds[0]')
# e.g. 9.6.0-bc10acdd — builds[0] is the newest; each build has start_time if you need a specific day

SHA=$(curl -sS "https://artifacts-api.elastic.co/v1/versions/${SNAP}/builds/${BUILD}" \
  | jq -r '.build.projects.kibana.commit_hash')

IMAGE="docker.elastic.co/kibana-ci/kibana-cloud:${SNAP}-${SHA}"
docker manifest inspect "$IMAGE" >/dev/null
echo "$SNAP" "$SHA" "$IMAGE"
```

`/v1/branches/master` is the same unified stack (Kibana + ES + …). `/v1/versions/<snap>/builds` is usually enough.

Kibana-only DRA JSON also exists (`https://artifacts-snapshot.elastic.co/kibana/latest/9.6.0-SNAPSHOT.json`) but that SHA is **not** the unified stack pin. Prefer `artifacts-api.elastic.co` so ES and Kibana come from the same snapshot build.

If you already have a Kibana checkout of `main`, `jq -r .version package.json` plus `-SNAPSHOT` is the train (`9.6.0` → `9.6.0-SNAPSHOT`). Still take the SHA from the API, not `git rev-parse HEAD`.

### A specific day

`GET /v1/versions/${SNAP}/builds` returns many build ids. Fetch a few until `.build.start_time` is the day you want, then use that build’s `.build.projects.kibana.commit_hash`. Confirm the image with `docker manifest inspect`.

The unified feed can lag by days (9.7.0 stopped at Dec 10 while main kept moving). If no build matches, use the Kibana-only feed: `curl -sS https://artifacts-snapshot.elastic.co/kibana/latest/9.7.0-SNAPSHOT.json | jq -r .manifest_url`, then `.projects.kibana.commit_hash` from that manifest. The `kibana-cloud:<snap>-<sha>` image usually exists for it; `docker manifest inspect` to confirm, and `git log` the SHA to check its date and distance from the PR base.

### A released version

Use the non-SNAPSHOT version string as `STACK_VERSION` (e.g. `9.5.4`). **Do not** set `--kb-docker-image` / `KIBANA_DOCKER_IMAGE` — ECH serves the released stack. `kibana-ci/kibana-cloud:<version>-<sha>` tags usually do not exist for releases.

```bash
VER=9.5.4
curl -sS https://artifacts-api.elastic.co/v1/versions | jq -r --arg v "$VER" '.versions[] | select(. == $v)'
# optional: pin SHA for docs / naming (not passed to create)
BUILD=$(curl -sS "https://artifacts-api.elastic.co/v1/versions/${VER}/builds" | jq -r '.builds[0]')
SHA=$(curl -sS "https://artifacts-api.elastic.co/v1/versions/${VER}/builds/${BUILD}" \
  | jq -r '.build.projects.kibana.commit_hash')
echo "$VER" "$SHA"
```

A non-SNAPSHOT train on Artifacts is **not** the same as that day’s `*-SNAPSHOT` tip (different Kibana SHA). Git `vX.Y.Z` may also lag Artifacts on release day — prefer the version string over the git tag.

### A PR (or any other commit)

PR cloud images use **`kibana-cloud-pr`**, not `kibana-cloud`. A tag built from `pulls/<n>.head.sha` against `kibana-cloud` will usually **404** even when CI is green.

Prefer the image string from Buildkite (cloud / artifacts step on the PR’s `kibana-pull-request` build), e.g.:

```text
docker.elastic.co/kibana-ci/kibana-cloud-pr:9.7.0-SNAPSHOT-bb0663f23163454f8fabe0f09d63a205b13d23e2
```

That SHA is the commit Buildkite built — it can lag the current PR head if more commits landed after the cloud image job. Ask the user for the Buildkite image string when unsure; do not invent `kibana-cloud` + head SHA.

If you only have a PR number and must construct a candidate:

```bash
# head SHA — may not match the published image if CI has not rebuilt
SHA=$(gh api "repos/elastic/kibana/pulls/<pr-number>" --jq .head.sha)
SNAP=$(jq -r .version package.json)-SNAPSHOT   # from that PR’s checkout, or the API train above
IMAGE="docker.elastic.co/kibana-ci/kibana-cloud-pr:${SNAP}-${SHA}"
docker manifest inspect "$IMAGE"
```

If inspect fails: either the cloud image job has not finished, or the published tag is an older commit on the PR — dig the real tag out of Buildkite, then re-inspect.

Getting it from Buildkite with `bk` (build number is in `gh pr checks <n>` under `kibana-ci`; PR must have the `ci:build-cloud-image` label):

```bash
bk build view <build> --pipeline kibana-pull-request | jq -r '.jobs[] | select(.name=="Build Cloud Image") | .id'
bk job log <job-id> --pipeline kibana-pull-request --build-number <build> --no-timestamps | rg -o "docker\.elastic\.co/kibana-ci/[A-Za-z0-9._/-]+:[A-Za-z0-9._-]+"
```

The log prints `kibana-cloud:`, but the PR image was published under `kibana-cloud-pr:` with the same tag. Inspect both repos and use the one that exists.

## 5. Create a deployment

```bash
qaf elastic-cloud deployments create \
  --stack-version 9.6.0-SNAPSHOT \
  --deployment-name main-at-<short-sha> \
  --environment production \
  --region gcp-us-west2 \
  --plan sdesalas3_security_oom_testing \
  --no-autoscaling \
  --no-sso \
  --kb-docker-image docker.elastic.co/kibana-ci/kibana-cloud:9.6.0-SNAPSHOT-<kibana_commit>
```

Same thing as env vars (what most local notes use):

```bash
EC_API_TRANSPORT_DELAY_ENABLED=true \
EC_AUTOSCALING_ENABLED=false \
EC_SSO_ENABLED=false \
EC_DEPLOYMENT_NAME="main-at-<short-sha>" \
EC_ENV=production \
EC_PLAN=sdesalas3_security_oom_testing \
EC_REGION=gcp-us-west2 \
KIBANA_DOCKER_IMAGE="docker.elastic.co/kibana-ci/kibana-cloud:9.6.0-SNAPSHOT-<kibana_commit>" \
STACK_VERSION=9.6.0-SNAPSHOT \
  qaf elastic-cloud deployments create
```

Only `EC_DEPLOYMENT_NAME` / `--deployment-name` and the image (and maybe `STACK_VERSION`) need to change between deploys. Keep plan, region, and the APM settings identical if you want a fair comparison.

For a released version, drop the image env/flag and set `STACK_VERSION` / `--stack-version` to the release (e.g. `9.5.4`).

### Naming patterns

These are examples, not a required pair.

| Kind | Name idea | Image |
| --- | --- | --- |
| Baseline on `main` | `main-at-<short-sha>` | Artifacts API latest (or dated) snapshot commit |
| Released stack | `kibana-9.5.4` | none — `STACK_VERSION=9.5.4` only |
| One PR | `<user>.pr.<number>.<slug>` | that PR’s published `kibana-cloud` commit |
| Extra compare | whatever you will recognise in APM | same plan/region as the others |

Create as many as needed. Each name becomes `elastic.apm.environment` if the plan templates it. Pick a readable name before you create (no `#`, include the PR number and a short human slug): it cannot be renamed, only removed and recreated.

After create, QAF prints a describe panel (URLs, versions, build hash). `describe` / `list` also take `--show-credentials` when you need to log in; keep that output in the terminal.

## 6. Day-2

```bash
qaf elastic-cloud deployments list
qaf elastic-cloud deployments describe <deployment_name>
qaf elastic-cloud deployments manage <deployment_name>
```

`describe` is enough to grab the Kibana URL and confirm the build hash matches the image you asked for.

| What you see | Meaning |
| --- | --- |
| `list` / `describe` 401 (`supplied authentication is invalid`) | Stale Cloud API key. Suggest the Auth steps; wait for the user. Not a deleted cluster. |
| `list` shows the name, `describe` 410 (`Deleted resource`) or “not healthy” with version `?` | QAF register is stale — already shut down in ECH (or never finished creating). |

### Finished with a live cluster

```bash
qaf elastic-cloud deployments remove <deployment_name>
```

That shuts it down on ECH **and** drops the register entry.

### Cleanup: stale or already-gone registrations

QAF only knows what is in `~/.qaf/data`. ECH can be ahead of that: someone deleted the deployment in the console, a create failed after register, or an old perf cluster was left listed.

If the user asks to clean up, **list first**, then ask which names to drop.

| Situation | Command |
| --- | --- |
| Still running on ECH, you are done with it | `qaf elastic-cloud deployments remove <name>` |
| Gone on ECH (or you only want QAF to forget it) | `qaf elastic-cloud deployments deregister <name>` |
| Forget every register entry, leave ECH clusters up | `qaf elastic-cloud deployments deregister-all` |
| Shut down **every** registered cluster | `qaf elastic-cloud deployments remove-all` (needs confirmation unless `-y`) |
