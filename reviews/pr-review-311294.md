# PR Review: #311294 — [Detection Engine] Skip the basic-license gap auto fill scheduler suite in FIPS runs

**PR:** [elastic/kibana#311294](https://github.com/elastic/kibana/pull/311294) by @kibanamachine (Flaky Test Fixer bot)
**Created Date: 2026-12-18**

**Scale:** Small PR (1 test file, +3/-1).

---

### Context / Motivation

The [Failed Test Investigator on #311283](https://github.com/elastic/kibana/issues/311283) found that all 3 tests in `gap auto fill scheduler - basic license / essentials tier` fail every time on `kibana-fips` (builds #2582–#2591), and there's no earlier passing run on record. Each test expects a 403 license denial but gets 200. The bot then opened this PR to tag the suite `skipFIPS`.

[csr asked the owning team](https://github.com/elastic/kibana/pull/311294#discussion_r4961446850) to double-check the coverage loss:

> owning team: please do double check if we're really OK with not running this test on FIPS (kibana-fips pipeline), will we lose valuable coverage? should we explore other options?

[rgodfrey-elastic replied](https://github.com/elastic/kibana/pull/311294#discussion_r4967237904) and approved:

> FIPS environments require a license above basic, so the FIPS pipeline forces all tests to run using a trial license. So it makes sense to skip tests that assert behavior based on a basic license.

csr accepted that and is now asking for a `security-detection-engineering` team review.

**What FIPS is:** FIPS 140-2/140-3 are US government (NIST) standards that only allow approved, validated crypto. Kibana has a FIPS mode (`xpack.security.fipsMode.enabled`) for government and regulated customers, and it needs a paid license. The `kibana-fips` pipeline runs our FTR suites in that mode to catch crypto problems.

### Validating the issue — does this PR address it?

**The concern is technically valid, but the coverage we lose doesn't matter. The PR handles it the documented way.**

- **Where the problem shows up:** `applyFipsOverrides` in `src/platform/packages/shared/kbn-test/src/functional_tests/lib/fips.ts` sets `esTestCluster.license = 'trial'`, swaps `xpack.license.self_generated.type=basic` for `trial`, and adds `skipFIPS` to the excluded tags. The suite's ESS config inherits from `config.base.basic`, but under FIPS that basic license gets replaced with trial.
- **Why the test can't pass there:** each route calls `ensureGapAutoFillSchedulerAccess`, which requires an Enterprise license. Trial counts as Enterprise, so the license check passes and the route returns 200. The test checks a setup that FIPS doesn't allow.
- **How the PR fixes it:** it turns the `describe` callback into a regular `function` so `this.tags('skipFIPS')` works. That's the approach in `docs/extend/contributing/ci-and-build/debugging-fips-test-failures.md` and the same pattern as `entity_resolution/basic_license_essentials_tier/api_feature_access.ts`.
- **The 403 check is still covered elsewhere:**
  - The same suite still runs in normal CI. It's listed in `.buildkite/ftr-manifests/ftr_security_stateful_configs.yml` and `ftr_security_serverless_configs.yml`.
  - Unit tests on each route check "returns 403 without an enterprise license" and "returns 403 when the product feature is disabled" (e.g. `get_gap_auto_fill_scheduler_route.test.ts`, `delete_gap_auto_fill_scheduler_route.test.ts`).
  - `trial_license_complete_tier/gap_auto_fill_scheduler.ts` has no `skipFIPS` tag, so the licensed path still runs under FIPS crypto.
- **One small gap left:** the route needs Enterprise, while FIPS only needs Platinum or above. So a real FIPS customer on Platinum would get a 403, and the FIPS pipeline never tests that. The license check is just a license-level comparison with no crypto involved, so FIPS mode can't change how it behaves.

### Summary

This is a test-only change. It tags the basic-license gap auto fill scheduler FTR suite with `skipFIPS` so the `kibana-fips` pipeline stops running it. No product code changes. The PR description matches the diff.

### Files touched

- `rule_gaps/basic_license_essentials_tier/gap_auto_fill_scheduler.ts`: the FTR suite that checks GET/PUT/DELETE on `/api/detection_engine/gap_auto_fill_scheduler` return 403 without the right license. The PR adds the `skipFIPS` tag.

### Assumptions

- The ESS and serverless-essentials CI runs for this suite keep running. Both configs are in the FTR manifests, so they are today.
- FIPS customers can't run on a basic license. Godfrey confirmed this, and `applyFipsOverrides` is built around that assumption.

### Risks

None worth flagging. The PR build ([#554791](https://buildkite.com/elastic/kibana-pull-request/builds/554791)) passed after retries. The one test failure, "Install prebuilt rules from EPR", is in a different suite and has nothing to do with this change.

### Open questions

None. Backports: the bot checked 9.6, 9.5 and 8.19 and the suite doesn't exist there, so `backport:skip` is correct.

### Notes for your codebase map

- `kibana-fips` forces every FTR cluster to a `trial` license, turns security on, and gives test users superuser roles (`applyFipsOverrides`). Any test that checks basic-license behaviour will fail there. Tag those suites `skipFIPS`.
- `this.tags(...)` only works inside a regular `function () {}` callback for `describe`, not an arrow function.
- Detection engine API suites are split into `basic_license_essentials_tier` and `trial_license_complete_tier` folders. Each has its own ESS and serverless config listed in `.buildkite/ftr-manifests/`.
- The gap auto fill scheduler routes are gated on Enterprise plus a product feature, both checked by `ensureGapAutoFillSchedulerAccess` in `rule_gaps/logic/gap_auto_fill_scheduler.ts`.
- Bot pipeline: the Failed Test Investigator analyses the issue, the Flaky Test Fixer opens the PR, and the Flaky Fix Verifier sets the labels. The owning team still has to review and merge.

### Follow-up Review Activities

1. **Approved the PR (2026-12-18).** I submitted an approving review on behalf of the DE team, which answers csr's request for a `security-detection-engineering` review.
   - Review: [#pullrequestreview-6407626963](https://github.com/elastic/kibana/pull/311294#pullrequestreview-6407626963)
   - Comment: "Thanks for the fix, and thanks @rgodfrey-elastic for the explanation. FIPS needs a license above basic, so the pipeline forces trial and this suite's basic-license 403 checks can't happen there. We still cover the 403 in regular ESS and serverless essentials CI and in the route unit tests, and the trial-tier suite keeps running under FIPS. LGTM 👍"

