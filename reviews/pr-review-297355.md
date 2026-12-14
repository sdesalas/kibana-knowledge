# PR Review: #297355 — [Rule Management] Cut the cost of the required fields folding tests

**PR:** [elastic/kibana#297355](https://github.com/elastic/kibana/pull/297355) by @kibanamachine (Flaky Test Fixer workflow)
**Created Date: 2026-11-27**

**Scale:** Small PR (1 test file, +57/−30, no product code). The flake history behind it is long, so the Context and Validation sections are included.

**Ownership (team: `@elastic/security-detection-engineering`):** The only file, `required_fields.test.tsx`, is owned by the target team, so the whole PR is in scope.

### Context / Motivation

[#294946](https://github.com/elastic/kibana/pull/294946) (merged 2026-10-09) made long required-fields lists fold after 15 rows. It also added a `folding long lists` block of 10 Jest tests to `required_fields.test.tsx`. Each test has to render at least 15 full rows (two `EuiComboBox`es each) before folding can happen, which makes them the slowest tests in the whole Jest job.

On CI they intermittently go over Jest's 5000ms per-test limit. The first failure was 2026-10-12 ([#297112](https://github.com/elastic/kibana/issues/297112)), and failed-test issues followed for 7 of the other tests in the block (#297731, #297766, #298139, #298152, #298466, #299755, #303374). The bot opened this PR on 2026-10-13. The bot's investigator first proposed `jest.setTimeout(30_000)`. The fixer chose the option that keeps the same coverage instead:

> the render cost can be cut without dropping what the tests check, so a timeout bump isn't needed

The PR was closed on 2026-11-27, on the belief that failures had stopped after Nov 16 and were down to CI load. It was reopened the same day, once it was clear the failures had continued and just weren't being reported: flaky-test reporting switched to per-suite issues ([#305032](https://github.com/elastic/kibana/pull/305032), [#302031](https://github.com/elastic/kibana/pull/302031)), and no suite issue exists for RequiredFields. Full failure history: `.knowledge/drafts/prs/297355/research.md`.

### Validating the issue — does this PR address it?

**The concern is technically valid. The PR addresses it with a test-only change that keeps the same behaviour under test.**

- **Where the problem shows up.** In `required_fields.tsx:265-279`, `getRowView` returns `'full'` for `index < MAX_UNFOLDED_REQUIRED_FIELDS || item.isNew`, and `'compact'` or `'folded'` otherwise. Each `'full'` row mounts two comboboxes. With the real value of 15, every test in the block renders 15 full rows plus 5 folded or compact ones (20 in total) before it asserts anything.
- **Why it fails on CI.** The tests themselves are slow, and the CI environment is fine.
  - In passing on-merge builds, the slowest folding test takes 2.2–4.2s against a 5s budget. Failing runs take 5.0–5.9s.
  - Over Oct 12–Nov 27 there were 76 failing on-merge/FIPS builds across `main` (53), `9.6` (14), `9.5` (5) and `9.4` (4). 8 of them came after Nov 16, the latest on 2026-11-27.
  - The share of on-merge builds with any Jest failure was actually *higher* before these tests existed (40%, Sep 28–Oct 9) than after (24–30%). That rules out CI being unusually overloaded during the flaky period.
- **How the PR fixes it.**
  - `jest.mock('./constants', …)` overrides `MAX_UNFOLDED_REQUIRED_FIELDS` to 5 for this test file only.
  - The test data becomes `MAX_UNFOLDED_REQUIRED_FIELDS + 5` rows (10 in total).
  - All hard-coded `field14` / `field15` / `field19` / `field20` / `Show 5 more` / `[15]` references are now derived from the constant.
  - The author measured the failing test locally going from 1.17s to 0.46s (avg, 25 runs each), and the whole file from 27.5s to 12.6s.

| | Before | After |
| --- | --- | --- |
| Threshold in tests | 15 (real value) | 5 (mocked) |
| Rows rendered per folding test | 20 (15 full) | 10 (5 full) |
| Failing test, local avg | 1.17s | 0.46s |
| Expected CI range, based on the 2.5× reduction | 2–4s passing, 5–6s failing | about 0.8–1.6s passing, about 2–2.4s worst case |

- **Residual caveats.**
  - The tests no longer render the real threshold of 15. If someone changed the constant by mistake (e.g. to 1), nothing would notice. That's a product-tuning value rather than behaviour, so it's an acceptable gap.
  - The expected CI numbers in the "After" column are extrapolated, not measured. This file is Jest-only, so the flaky test runner can't run it, and only real on-merge builds will confirm it.

### Summary

This is a test-only change to `required_fields.test.tsx`. The test file mocks the fold threshold from 15 down to 5, and every expectation in the `folding long lists` block is now derived from the constant instead of hard-coded numbers. The block checks the same folding behaviour at roughly a third of the render cost, so the tests stay well under Jest's 5s limit instead of sitting at 50–85% of it. No product code changes. The PR description and the diff match.

### Files touched

- **Test:** `x-pack/solutions/security/plugins/security_solution/public/detection_engine/rule_creation/components/required_fields/required_fields.test.tsx`. This is the RTL suite for the `RequiredFields` form part used in rule creation and editing. The mock sits at the top of the file. The `folding long lists` block (`describe` at line 498 on the PR branch) has its test data, two test titles and all its index/count expectations rewritten.

Context files (not changed):
- `constants.ts`: holds `MAX_UNFOLDED_REQUIRED_FIELDS = 15`.
- `required_fields.tsx`: the constant's only consumer (`getRowView`, line 274).
- `required_fields_row.tsx`: renders the `'full'`, `'compact'` and `'folded'` row views.

### Flow trace

Taking the previously failing test, "collapses the list while a revealed required field is still invalid", with the mock in place:

1. Jest hoists `jest.mock('./constants')` above the imports. `required_fields.tsx` and the test both get `MAX_UNFOLDED_REQUIRED_FIELDS = 5`.
2. The test renders `TestForm` with 10 required fields (`field0`–`field9`).
3. `RequiredFieldsComponent` maps each item through `getRowView`. Indices 0–4 are `'full'` (10 comboboxes in total, down from 30), and 5–9 are `'folded'` (mounted as form fields but not rendered).
4. `foldedRowsCount` is 5, so the toggle shows "Show 5 more".
5. The test adds a row (`isNew`, so always `'full'`) and makes it invalid, clicks the toggle (`isExpanded = true`), and rows 5–9 render as `'compact'`.
6. The test checks that `requiredFieldNameCompact-field9` is visible, then clicks the toggle again.
7. Rows 5–9 go back to `'folded'`. The invalid new row stays `'full'` because of `isNew`, and `field0` still shows twice (the original row and the duplicate).

The only difference from before is the index boundary in step 3. Every branch in `getRowView` and the row components runs the same way.

### Assumptions

- **`required_fields.tsx` is the only code that reads the threshold.** True on `main` today (`git grep`). If another module reads `MAX_UNFOLDED_REQUIRED_FIELDS` through a different import path (e.g. via `index.ts`), it would still see 15 in this file and the expectations would go out of sync. That would show up as a test failure, not a silent pass.
- **No other test in the file depends on the threshold.** Outside the folding block, the largest `initialState` has 2 rows, and extra rows come from `addRequiredFieldRow()`, which creates `isNew` rows that are always `'full'`. So lowering to 5 leaves them unaffected, as the PR says.
- **Render cost scales roughly with the number of full rows.** The 2.5× local speed-up is assumed to carry over to CI. That's plausible, since the slow part is mounting the comboboxes, but it hasn't been measured on CI.
- **`jest.mock` with `...jest.requireActual` keeps any other exports of `./constants`.** There aren't any today.

### Risks

1. **Medium (process): the backport labels miss `9.6`.** The PR has `v9.5.6` and `v9.4.9` but no `v9.6.0`. `9.6` has the folding code and failed 14 times, the second-most of any branch. The backport mapping (`.backportrc.json`) sends `vX.Y.*` to branch `X.Y`, so the outdated patch numbers still reach `9.5` and `9.4`. Without `v9.6.0`, though, `9.6` keeps flaking.
2. **Low: renamed tests lose their failure history.** Two tests were renamed ("shows only the first 15 required fields" and "renders unfolded rows beyond the first 15 as compact rows"). Their test IDs change, so the failure-history dashboard and any old per-test issue (e.g. #297731) won't connect. This matters less now that reporting is per-suite.
3. **Low: the real threshold isn't checked anywhere.** A change to the value of `MAX_UNFOLDED_REQUIRED_FIELDS` wouldn't be caught by tests. That's acceptable for a UI tuning value, but worth knowing.
4. **Low: the CI result is old.** The last CI run was 2026-10-21. The branch merges cleanly with today's `main` (checked with `git merge-tree`), but it needs updating and a fresh green build before merge.

### Open questions

- Should the PR also get `v9.6.0`, and maybe `v9.7.0` for `main` tracking? Without `v9.6.0`, the 9.6 failures won't be fixed.
- Should the PR close the other open failure issues too (#297766, #298139, #298152, #299755)? It fixes the whole block, but only says `Fixes #297112`.
- Is there appetite for a product-side improvement too? The comboboxes are expensive enough that 20 rows take 2–4s in jsdom on CI. Real users with long lists would feel that as well, though folding (the reason for #294946) already limits it.
- Can someone with the ops.kibana.dev test-history dashboard confirm the CI durations after merge? The flaky test runner doesn't support Jest, so on-merge builds will be the only signal.

### Notes for your codebase map

- `RequiredFields` (rule creation) decides each row's view in `getRowView`: `'full'` (two `EuiComboBox`es) for the first `MAX_UNFOLDED_REQUIRED_FIELDS` rows and for new rows, then `'compact'` when expanded or `'folded'` (mounted as a form field, not rendered) when collapsed.
- `EuiComboBox` is expensive in jsdom. About 30 of them push a single RTL test to 2–4s on CI agents. That's worth keeping in mind when writing tests that render many rows.
- The flaky test runner (`/flaky`) only accepts FTR and Scout configs. Jest-only fixes can only be confirmed by on-merge builds.
- Since 2026-11-17, flaky-test reporting files **per-suite** issues (#305032, #302031). Old per-test issues stop getting "New failure" comments, so a quiet per-test issue doesn't mean the test stopped failing.
- `.backportrc.json` maps `v9.7.0` to `main` and `vX.Y.*` to branch `X.Y`, so the patch number in a version label doesn't matter for backport routing.

### Follow-up Review Activities

1. **Why does rendering 15 rows take seconds?** I profiled the folding block locally (`node --cpu-prof scripts/jest … --runInBand -t "folding long lists"`, Node 24.22.3, EUI 123.6.0). The short answer is that jsdom is slow at CSS selector matching, and every `EuiComboBox` triggers a lot of it as soon as it mounts.
   - **Locally the tests aren't slow:** 285–623ms each, and the whole file takes 17s. On CI the same tests take 2–4s when passing, so CI runs them about 6–8× slower than an Apple-silicon laptop. That fits CPU-bound single-threaded work on shared n2 vCPUs running several Jest configs at once.
   - **40% of in-test CPU time is spent inside the `tabbable` library, and all of it is called from `EuiPopover.componentDidMount`.** Every `EuiComboBox` wraps an `EuiPopover`. On mount, even while closed, the popover calls `getFocusableToggleButton()` → `tabbable.focusable(this.button)` to set `aria-expanded`/`aria-controls` on the trigger (`node_modules/@elastic/eui/lib/components/popover/popover.js:144-155,362-375`). EUI added this in [elastic/eui#9381](https://github.com/elastic/eui/pull/9381) (Feb 2026). It runs before the folding tests existed, so it isn't a recent regression.
   - **That call is expensive in jsdom.** `focusable()` matches a large candidate selector against every element in the subtree and checks whether each one is disabled. In jsdom that goes through `nwsapi` (14% of in-test self time) and jsdom's `matchesDontThrow` and `isDisabled`. A browser does this natively and far faster.
   - **Each full row has 2 comboboxes**, so a 20-row folding test mounts about 30 popovers at the start, and more on every expand, focus or re-render. Profile breakdown (in-test time, with native frames counted against their nearest JavaScript caller): jsdom 28%, nwsapi 14%, React about 3%. The `required_fields` component's own code barely shows up. The rest is mostly first-test module loading (fs/`resolve`), which in a full run lands on whichever test runs first.
   - **What this means for the PR:** the cost per full row comes from EUI and jsdom, not from anything `RequiredFields` does. Cutting full rows from 15 to 5 is the most effective fix available inside this component's tests. Making it cheaper at the source would mean a change in EUI (e.g. resolving the focusable trigger lazily instead of on mount), which is the EUI team's call.
