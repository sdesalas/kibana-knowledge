# PR Review: #307914 — Fix flaky Correlation tab Cypress test by fixing debounceAsync

**PR:** [elastic/kibana#307914](https://github.com/elastic/kibana/pull/307914) by @NicholasPeretti
**Created Date: 2026-11-27**

**Scale:** Substantive. The diff is small (12 lines of source, 2 unit tests) but it changes a shared utility consumed by form validators.

**Ownership (team: `@elastic/security-detection-engineering`, assumed default)**
- **Your team's files (2):** `x-pack/solutions/security/packages/kbn-securitysolution-utils/src/debounce_async/debounce_async.ts`, `.../debounce_async.test.ts` — squarely in scope.
- **Other teams' files:** none.
- **Unowned:** none.

---

### Context / Motivation

No linked issue. The author found the failure while going through recent CI failures on main:

> No issue was raised for this one. I found it while going through recent CI failures on main: the test failed once in ~2.6k runs, in on-merge build [kibana-security-solution-on-merge#10954](https://buildkite.com/elastic/kibana-security-solution-on-merge/builds/10954#01a21444-20b2-4aa3-9821-2c44f28705a3) (2026-11-25). The job shows green because the runner retried the spec and it passed, so the failure is only visible in the job log (search for `1 failing`).

What the build log shows (job `01a21444-20b2-4aa3-9821-2c44f28705a3`):
- `correlation_tab.cy.ts` › "should update timeline after removing eql" failed with `Timed out retrying after 150000ms: Expected <label … euiFormLabel-isInvalid …> not to exist`, at `clearEqlInTimeline` (`tasks/timeline.ts`).
- Both Cypress attempts failed (`(failed)` and `(failed) (attempt 2)` screenshots). The runner then re-ran the whole spec and all 3 tests passed, so the build went green.

Caveats on the "1 in ~2.6k" figure:
- The PR gives no source for it. The on-merge pipeline runs ~75–100 builds per weekday on main, so 2.6k runs is roughly 6 weeks *if* the spec runs once per build. I couldn't recompute it (Buildkite test analytics isn't reachable from the CLI).
- Spec-level retries make a flake like this invisible: no `failed-test` GitHub issue has been filed for this spec since mid-2025. The only prior issue ([#173704](https://github.com/elastic/kibana/issues/173704), 2023) was a different failure (text not cleared) fixed in #173183.
- The observed failure hit both Cypress attempts, which is odd for a pure ~0.04% race.

### Validating the issue — does this PR address it?

**The concern is technically valid. The PR addresses it correctly.** The title ("Fix flaky … Cypress test") undersells it: the test is catching a real race in product code.

- **Where the problem manifests** — `debounceAsync` (`kbn-securitysolution-utils`) kept one shared `promise` and only created a fresh one *after* `await fn(...)` returned. A call arriving while `fn` was in flight received the in-flight promise and was resolved with the earlier call's result.
- **Why the old approach was a problem** — in `EqlQueryEdit` (`eql_query_edit.tsx:74`) the validator is `debounceAsync(..., 300)`. Type whitespace → 300 ms debounce fires → request in flight → clear the field → the empty-value call gets the whitespace call's parse error. `use_field` only applies the result of the *latest* `validate()` call (`validateCounter`, `use_field.ts:423-426`), and the latest call is the one that carries the stale error, so it is stored. On submit, `use_form.ts:483` only re-validates fields where `!field.isValidated`, so the stale error blocks submit until the value changes.
- **How the PR fixes it** — in the timer callback it captures the current resolver/rejecter, rotates `promise` *before* awaiting `fn`, then resolves/rejects the captured pair. Each call resolves with the invocation it was debounced into. A rejection now rejects that invocation's callers.

  | | Before | After |
  |---|---|---|
  | Promise rotated | after `await fn()` | before `await fn()` |
  | Call during in-flight `fn` | gets in-flight promise → earlier result | gets next promise → own result |
  | `fn` throws | timer callback throws, callers never settle | that invocation's callers rejected |

- **What I verified locally**
  - A scratch script with a copy of the old function reproduces it: a call for a valid value resolves with the earlier call's error.
  - A new Jest test against the real `EqlQueryEdit` (typed `" "`, cleared during the in-flight validation) fails on current main (`aria-invalid="true"`) and passes with the PR's `debounce_async.ts` applied. The PR's own 5 unit tests also pass on the patched source.
  - Reproduced in the browser on the rule-creation EQL editor using a 20 s latency throttle (type `FROM`, replace with `any where true` while the request is pending → stale `expecting 'where'` error stays). With the patch applied locally the error no longer sticks. Local repro needs an index that exists; with no matching index the EQL validator returns `index_not_found_exception` for every query.
- **Residual caveat** — the PR's 50/50 flaky-test-runner pass ([run 15700](https://buildkite.com/elastic/kibana-flaky-test-suite-runner/builds/15700)) can't discriminate a ~0.04% failure, so the Cypress-level fix rests on the unit tests and the reasoning above, not on that run.

### Summary

`debounceAsync` now gives each call the result of the invocation it was debounced into, instead of whatever call happened to be in flight when it arrived. This removes a stale-validation-result race in the EQL (and ES|QL) query editors and, as a side effect, the only observed Cypress flake it caused. A rejecting `fn` now rejects that invocation's callers. The stated intent matches the diff; the PR doesn't widen scope.

### Files touched

- **Shared utility** — `kbn-securitysolution-utils/src/debounce_async/debounce_async.ts`: the debounce itself. It needed to change because the promise rotation point was the bug.
- **Unit tests** — `debounce_async.test.ts`: adds a call-during-in-flight case and a reject-then-succeed case next to the existing resolve/debounce cases.

The PR touches nothing in `EqlQueryEdit`, `EsqlQueryEdit` or the Cypress spec. The Cypress test is left as is and benefits from the helper fix.

### Flow trace

The timeline correlation tab clear path that the Cypress test exercises:

1. `clearEqlInTimeline` (`cypress/tasks/timeline.ts`) types `{selectAll} {del}` (a space), then `.clear()`.
2. `EqlQueryBar.handleChange` (`eql_query_bar.tsx`) sets the field value for each change.
3. `use_field` runs validations on value change; for the whitespace value it reaches the validator in `eql_query_edit.tsx:74`, wrapped in `debounceAsync(…, 300)`.
4. After 300 ms the timer fires and `fn` runs → `eqlQueryValidatorFactory` makes the validation request (non-empty value, so no early return).
5. The clear arrives while that request is in flight → a second call to the debounced validator.
6. Old: it receives the in-flight promise and resolves with the whitespace parse error. New: it receives the next promise, a fresh timer fires `fn` for the empty value, and `eqlQueryValidatorFactory` returns early (`isEmpty(value.query.query)`) with no error.
7. `use_field.validate` (`use_field.ts:423-426`) applies the result of the latest call only. Old: stale error stored → `EuiFormRow isInvalid` stays true → the test's `.euiFormLabel-isInvalid` check never clears. New: no error.

### Assumptions

- `fn` may run concurrently. The old code already let the next timer fire `fn` while the previous was still awaiting (the in-flight guard only affected which promise callers received), and the new code does the same. Nothing serializes or cancels superseded invocations.
- The consumer applies only the latest result. `use_field` does (`validateCounter`), so out-of-order completion of A and B is harmless there. A consumer that applies results in arrival order could still see a stale value.
- Callers' validators handle their own errors. `eqlQueryValidatorFactory` wraps its request in try/catch (returns a `FAILED_REQUEST` error) and `esqlQueryValidatorFactory` does the same, so the new reject path isn't reached by any current caller. `use_field` also has no `.catch` on the async path (`use_field.ts:453-455`), so a rejection there would surface as an unhandled rejection with `isValidating` left true. The old code was no better.
- Existing, unchanged behaviour: the timer isn't cleared on unmount, and calls cleared by a newer `setTimeout` share that newer invocation's result by design (see the doc comment on the function).

### Risks

1. ~~**Behaviour change when `fn` rejects (low).** The rejection path is new and nothing in the repo exercises it outside the unit test. Today it is unreachable (see assumptions), but a future validator that throws will reject callers into a form library that doesn't catch it.~~ (LOW PRIORITY) See follow-up activity 3: no current caller can reach it, and the form behaves the same before and after the PR.
2. **No ES|QL test (low).** The ES|QL validator aborts the previous request when a new one starts and treats the abort as "no error". With the old bug, the newer edit got that "no error" instead of its own result, so an invalid query could show no error. The PR should fix this, but its tests and description only cover EQL.

### Open questions

- How was "~2.6k runs" counted, and does the spec run once per build or also in serverless variants? The one build I read failed both Cypress attempts, which is odd for a ~0.04% race.
- The rejection handling was added in response to an automated review comment (resolved in `8b23d9ac0`). Is there a consumer that should get a rejection rather than a swallowed validator error, or is it purely defensive?
- Should superseded invocations be cancelled (for example by passing an `AbortSignal` to `fn`) rather than left to complete? The ES|QL validator already hand-rolls this with `abortControllerRef`.
- The bot summary says the PR build was "flaky": `FTR Configs #3` and `Scout Lane #2 - stateful-classic / default` failed. I didn't look at them. Are they unrelated?

### Notes for your codebase map

- `debounceAsync` lives in `@kbn/securitysolution-utils` and has two direct consumers, both under `rule_creation/components`: `EqlQueryEdit` and `EsqlQueryEdit`. `EqlQueryEdit` is also rendered by the timeline EQL query bar, `step_define_rule`, and the rule-upgrade three-way-diff editors, so a bug in the helper reaches all of those.
- The form hook lib (`es_ui_shared/static/forms/hook_form_lib`) applies only the latest `validate()` result (`validateCounter`), and `form.validate()` re-validates only fields that haven't been validated yet (`use_form.ts:483`). A stale error therefore sticks and blocks submit until the value changes.
- `eqlQueryValidatorFactory` returns early for empty input with no request. On rule creation the required validator runs before the async one, so the "clear" version of this bug is reachable in the timeline (field not required), not rule creation.
- EQL validation fails with `index_not_found_exception` when none of the rule's index patterns exist, so any local repro needs a real index and the default patterns removed.
- The Cypress runner retries a whole spec on failure, so single-attempt flakes leave a green build and no auto-filed `failed-test` issue.
- The earliest commit mentioning `debounceAsync` in the security paths is the original EQL validation work (#77493, 2020), so the helper predates the current editor components.

### Follow-up Review Activities


1. **Reproduced the bug locally and posted a comment with reproduction steps.** Confirmed the stale-validation race on main in the browser, checked that the PR's `debounce_async.ts` change fixes it, and shared the steps on the PR ([comment](https://github.com/elastic/kibana/pull/307914#issuecomment-7222985149)).
   - Reproduced on the rule-creation **EQL** editor (`EqlQueryEdit`) with a custom Chrome network latency profile (20 s while investigating; the posted steps use 5000 ms): type `FROM`, wait for the validation request to show as pending, replace it with `any where true`. The `mismatched input '<EOF>' expecting 'where'` error stayed on the valid query.
   - A local EQL repro needs an existing index. With none matching, every query returns `index_not_found_exception`. The posted steps create `eql-test` and use it as the only index pattern.
   - With the PR's `debounce_async.ts` applied locally, the stale error no longer appears. The patch has since been reverted.
   - The comment says the bug shows up in both `EqlQueryEdit` and `EsqlQueryEdit`. Only the EQL editor was reproduced. ES|QL uses the same helper, but its validator aborts the previous request and returns "valid" on cancellation, so the symptom may differ (a hidden error rather than a stale one). Not reproduced or run.

2. **Tried to reproduce in the ES|QL editor (`EsqlQueryEdit`) — much harder than EQL because of caching.** Not reproduced in the browser.
   - ES|QL validation goes through `fetchEsqlQueryColumns`, which caches results per trimmed query text for 60 s (`staleTime` in `esql_query_columns.ts`). A repeated query returns instantly, so there is no in-flight window for the race. EQL (`validateEql`) has no cache, so every validation makes a fresh request.
   - Reproducing needs fresh query text for both the valid and invalid query, and the first request still pending when the second validation starts.
   - A throwaway Jest test (real ES|QL validator + current `debounceAsync`, request mocked, since deleted) showed the invalid query getting a "valid" result before its own request returned. With the PR's fix it stayed pending until its own request returned. This was not run against the real request or react-query cancellation.
   - Predicted symptom is an invalid query showing no error, not a stale error. Unconfirmed in the UI.

3. **Dug into Risk 1 (behaviour change when `fn` rejects).** Read the validators and the form library's async validation path. Not run.
   - No current caller can reach the reject path. `eqlQueryValidatorFactory` and `esqlQueryValidatorFactory` catch request errors and return an error object. The only code outside their try blocks is `value.query.query` (EQL) and `esqlQuery.trim()` (ES|QL), which would need a malformed field value.
   - If a validator did throw, the form behaves the same before and after the PR. `use_field.validate()` sets `isValidating` to true and only resets it in `onValidationResult`, which a rejection or a never-settling promise both skip. The field stays "validating" and `waitForFieldsToFinishValidating` (`use_form.ts`) polls until it clears, so submit would hang.
   - The next edit starts a new validation, which resolves and clears `isValidating`, with or without the PR.
   - Risk 1 marked LOW PRIORITY: the rejection handling is correct for a generic helper but changes nothing observable for these two callers.
