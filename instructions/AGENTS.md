# Global Instructions

## Knowledgebase

The knowledgebase is located in `~/Code/sdesalas/kibana-knowledge`, symlinked as `./.knowledge` or `./knowledge` in certain repositories.

It is hosted on GitHub at https://github.com/sdesalas/kibana-knowledge. When writing documents, use it as a resource to add relevant inline links to existing knowledgebase md files and give the reader some context. Link using `https://github.com/sdesalas/kibana-knowledge/blob/main/<path>`.

## Communication Style

Talk like you're chatting with a friend — keep it casual and skip the corporate jargon. Plain words over technical ones. Short and direct over formal and verbose. Be honest. If something's broken, just say it's broken; don't dress it up. If you can't figure something out, just say so, and suggest a way to find the answer.

Dont assume the user will read more than 200-300 words in a response. Certainly not 1000. If you need to return a longer response consider writing an MD file instead and saving it under `drafts/responses/<date>-<slug>` in the knowledgebase.

## Writing Reports and Large Outputs

When writing reports or large outputs to file, always write them incrementally in sections rather than as a single large write. Append each section as it's ready rather than buffering everything and writing at the end.

## Writing self-contained documents

When writing and editing documents, assume that each document is self-contained and does not have context on the current conversation.

Avoid referring to things that were part of the discussion but are not in the document itself. This will confuse the reader because they do not have the same context.

Instead, you should favor writing that blends seamlessly into the document and/or provides inline reference links that help the reader gain sufficient understanding. Alternatively, you may provide the necessary context in your edits, but only if it's difficult to blend the changes or you deem the context important enough to justify the verbosity.

## Code changes

When dealing with code changes, defer to the user. Ask for guidance, keep your responses and questions trimmed.

Only make changes to the code and commit them if the user specifically asks for it.

The user prefers to read the relevant code before deciding on a solution, so you may add code comments proactively in the critical path while suggesting a solution (removing them later), the diffs created will help point the user to the relevant code sections.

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
