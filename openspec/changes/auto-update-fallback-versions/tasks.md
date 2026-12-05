# Tasks

Jira: IGDD-3801. Perform destructive or failure-injection tests only in an
isolated environment that cannot publish to production or send real CVE alerts.

## 1. Production Setup

- [ ] 1.1 Create an IZGateway-owned GitHub App with repository Variables read
  and write as its only configurable repository permission and no webhook.
  Install it on this repository only.
- [ ] 1.2 Create a production Actions environment restricted to `main`; add the
  App client ID and private key as environment secrets and restrict production
  registry write credentials to trusted release paths. Check for other
  automatic writers to the two production `:latest` tags.
- [ ] 1.3 Check that both live tags are readable by digest and both fallback
  variables hold valid release versions. Assign owners for release failure
  alerts and App key rotation. Do not edit live variables for a test.

## 2. Lookup and Build

- [ ] 2.1 Authenticate both upstream lookups with `GITHUB_TOKEN`. Add bounded
  retries, explicit error handling, stable release version validation, and
  per-component source outputs. Preserve the Alpine resolution and cache behavior.
- [ ] 2.2 Add `force_fallback` as a verify-only dispatch input. Test normal lookup,
  transient failure, exhaustion, mixed upstream/fallback, and missing or invalid
  fallback values. Confirm each fallback emits a warning and summary entry.
- [ ] 2.3 Build and load once without pushing. Verify OpenSSL executable and
  library versions, active FIPS, Filebeat, and Metricbeat. Test that a wrong
  version or inactive provider blocks publishing.
- [ ] 2.4 Export the verified image only for eligible production runs. Pass its
  artifact ID, image ID, versions, and sources to the publishing path. Confirm
  publishing loads the same image, including when only the publish job is retried.

## 3. Production Promotion and Fallback Maintenance

- [ ] 3.1 Add a protected, `main`-only `publish` job with a shared concurrency
  group. Confirm PRs, non-`main` dispatches, and fallback drills cannot push any
  tag or mint the App token.
- [ ] 3.2 Inside the group, resolve both production `:latest` digests and compare
  their installed versions with the candidate using one numeric comparison
  helper. Test equal and newer versions, `3.5.10` versus `3.5.9`, and rejection
  if either component is older in either registry or a baseline is unreadable.
- [ ] 3.3 Push the ECR run-number tag and `:latest`, expose the promoted ECR
  digest, then push GHCR `:latest`. Confirm ECR promotion followed by GHCR
  failure leaves the ECR digest available and skips fallback writes.
- [ ] 3.4 After both promotions succeed, mint the scoped App token only if an
  upstream version was used. Read current variables and update independently.
  Test equal values (no write), a missing value (create), newer stored values
  (no write), and a rejected read or write (release fails).
- [ ] 3.5 In isolation, queue older and newer candidates so the older candidate
  reaches the guard after the newer promotion. Also fail an update after a
  successful promotion and force an upstream outage on the next eligible build.
  Confirm stale fallbacks do not move either tag backward.

## 4. Reporting and Rollout

- [ ] 4.1 Gate `beats-cve-report` on a published ECR digest and an explicit status
  check. Use the digest for both Inspector requests. Confirm the report runs for
  that digest after update or GHCR failure, does not run before ECR `:latest`
  succeeds, and stays on the same digest if a later release moves the tag.
- [ ] 4.2 Update the workflow documentation in `CLAUDE.md` and any relevant
  `README.md` passages. Document that intentional rollback requires separate
  authorization and cannot be triggered by editing a fallback variable.
- [ ] 4.3 Validate with `openspec validate auto-update-fallback-versions --strict`
  before merge. On the first normal release confirm the published versions,
  digest-bound report, and variable update or no-op without changing production
  state to force a scenario.
- [ ] 4.4 Archive the change after implementation and rollout verification.
