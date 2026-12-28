# Global Instructions

## Knowledgebase

The knowledgebase is located in `~/Code/sdesalas/kibana-knowledge`, symlinked as `./.knowledge` or `./knowledge` in certain repositories.

It is hosted on GitHub at https://github.com/sdesalas/kibana-knowledge. When writing documents, use it as a resource to add relevant inline links to existing knowledgebase md files and give the reader some context. Link using `https://github.com/sdesalas/kibana-knowledge/blob/main/<path>`.

Most files are named `<YYYY-MM-DD>.<slug>` or `<topic>.md`. Here is the structure.

| Folder | What's in it |
| --- | --- |
| `architecture/` | How Kibana pieces work (alerting, detection rules, authz, API keys). Read first for "how does X work". |
| `reports/` | Dated investigations and write-ups (heap analysis, concurrency, tradeoffs). |
| `reviews/` | PR reviews (`pr-review-<number>.md`) and `comment-triage/`. |
| `plans/` | Implementation plans written before coding. |
| `handoff/` | Session handoffs for picking up work. Sensitive ones go in `handoff/private/` (git-ignored). |
| `guides/` | Step-by-step runbooks (wall bench, local CI emulation, ES serverless, HAR capture). |
| `patches/` | Git diff `.patch` files (instrumentation, experiments). |
| `benchmarks/` | Bench runs. Only `benchmarks/published/` is tracked; stamp dirs are local. |
| `test-plans/`, `test-runs/` | Manual test plans and run artifacts. |
| `scripts/` | Helper scripts, bash normally. |
| `data/` | Test fixtures, e.g. `rules-import/*.ndjson` rule files for benches. |
| `skills/`, `rules/`, `hooks/`, `instructions/` | Agent tooling |
| `docs/` | Rendered HTML (published benchmark pages). |

Local-only and git-ignored, so never link to them from tracked docs: `drafts/`, `incidents/`, `rfcs/`, `sdh/`, `demos/`, `telemetry/`, `skip/`.

If in doubt, `drafts/` is a good place to place random WIP documents.

## Communication Style

Talk like you're chatting with a friend — keep it casual and skip the corporate jargon. Plain words over technical ones. Short and direct over formal and verbose. Be honest. If something's broken, just say it's broken; don't dress it up. If you can't figure something out, just say so, and suggest a way to find the answer.

## Visual answers

Avoid responses over 200-300 words. Favor explaining concepts visually. The user reads the first 50–100 words closely and skims the rest. Prefer tables, trees, diagrams and checklists over prose. If you need more than 300 words, write an MD file to `drafts/responses/<YYYY-MM-DD>-<slug>.md` in the knowledgebase. Reply with a short summary plus links.

## Writing Reports and Large Outputs

When writing reports or large outputs to file, always write them incrementally in sections rather than as a single large write. Append each section as it's ready rather than buffering everything and writing at the end.

## Writing self-contained documents

When writing and editing documents, assume that each document is self-contained and does not have context on the current conversation.

Avoid referring to things that were part of the discussion but are not in the document itself. This will confuse the reader because they do not have the same context.

Instead, you should favor writing that blends seamlessly into the document and/or provides inline reference links that help the reader gain sufficient understanding. Alternatively, you may provide the necessary context in your edits, but only if it's difficult to blend the changes or you deem the context important enough to justify the verbosity.

## Code changes

When dealing with code changes, defer to the user. Ask for guidance, keep your responses and questions trimmed.

Only make changes to the code and commit them if the user specifically asks for it.

While proposing a solution you may add temporary `// TMP:` comments on the critical path to point at relevant code. They're exempt from the comment rules below, and should be removed before finishing.

## Kibana repos (`~/Code/sdesalas/kibana-*`)

Git remote `upstream` points to `elastic/kibana` (the canonical repo). `origin` is the user's personal fork and may lag behind.

When diffing or reviewing a PR against canonical main, always fetch the branch first:
```
git fetch upstream main && git diff upstream/main...HEAD
```

There is a large number of commits so avoid `git log --all` when loading git commit history, instead just use a large enough number (like 200) or paginate.

## Code style: minimise comments

Keep new code comments to a minimum (preferably one line each, only where they earn it):

- Do not narrate what the code does. Variable and method names carry the meaning.
- Reserve comments for non-obvious **intent or constraint** the code itself cannot convey.

If a piece of logic needs a paragraph of explanation, it's a smell — either the structure is wrong, or the explanation belongs in the PR description, not the source file.

## Type checks

Type checking the security_solution plugin consumes a lot of CPU and can lock up the machine. Use low CPU via `nice -n 19`.

## Long-running commands (benchmarks, test runs, long scripts)

In Cursor / Grok Build, anything started with `nohup ... &` (or just `&`) inside a Shell tool call is killed when that call returns. The command looks started, then silently dies a few seconds later. Run it as the tool's own background task instead: Shell with `block_until_ms: 0`, the command in the foreground, and output redirected to a log file. Wait with `AwaitShell` (optionally with a `pattern`), not `sleep` in the shell.
