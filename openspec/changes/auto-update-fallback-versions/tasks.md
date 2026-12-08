# Tasks

Jira: IGDD-3801. Test the release path from a branch with a temporary commit
that sets `RELEASE_TAG` to a test tag and lets that branch publish. Revert that
commit before merge. Do not change production variables, secrets, or `:latest`
to force a test.

## 1. Production Setup

Step-by-step instructions for 1.1 and 1.2: `docs/fallback-updater-app.md`.

- [ ] 1.1 Create an IZGateway-owned GitHub App with repository Variables read
  and write as its only configurable repository permission and no webhook.
  Install it on this repository only.
- [x] 1.2 Add the App client ID and private key as repository secrets
  `VERSION_UPDATER_APP_CLIENT_ID` and `VERSION_UPDATER_APP_PRIVATE_KEY`. No GitHub
  environment is used. Check for other automatic writers to the two production
  `:latest` tags.
- [ ] 1.3 Check that both live tags are readable by digest and both fallback
  variables hold valid release versions. Assign owners for release failure
  alerts and App key rotation. Do not edit live variables for a test.

## 2. Lookup and Build

- [x] 2.1 Authenticate both upstream lookups with `GITHUB_TOKEN`. Add bounded
  retries, explicit error handling, stable release version validation, and
  per-component source outputs. Preserve the Alpine resolution and cache behavior.
- [x] 2.2 Add `force_fallback` as a verify-only dispatch input. Test normal lookup,
  transient failure, exhaustion, mixed upstream/fallback, and missing or invalid
  fallback values. Confirm each fallback emits a warning and summary entry.
- [x] 2.3 Build and load once without pushing. Verify OpenSSL executable and
  library versions, active FIPS, Filebeat, and Metricbeat. Test that a wrong
  version or inactive provider blocks publishing.
- [ ] 2.4 Export the verified image only for eligible production runs. Pass its
  artifact ID, image ID, versions, and sources to the publishing path. Confirm
  publishing loads the same image, including when only the publish job is retried.

## 3. Production Promotion and Fallback Maintenance

- [ ] 3.1 Add a `main`-only `publish` job with a shared concurrency
  group. Confirm PRs, non-`main` dispatches, and fallback drills cannot push any
  tag or mint the App token.
- [ ] 3.2 Inside the group, resolve both production `:latest` digests and compare
  their installed versions with the candidate using one numeric comparison
  helper. Test equal and newer versions, `3.5.10` versus `3.5.9`, and rejection
  if either component is older in either registry or a baseline is unreadable.
- [ ] 3.3 Push the ECR run-number tag and `:latest`, expose the promoted ECR
  digest, then push GHCR `:latest`. Confirm that ECR promotion followed by a
  GHCR failure fails the job, and that re-running the job brings GHCR in line.
- [ ] 3.4 Add a separate `update-fallbacks` job that runs after a successful
  publish only if an upstream version was used. Mint the App token, read current
  variables, and update independently. Test equal values (no write), a missing
  value (create), newer stored values (no write), and a rejected read or write
  (job fails, run is marked failed, image stays published).
- [ ] 3.5 From a test branch that publishes only a test tag, queue older and newer candidates so the older candidate
  reaches the guard after the newer promotion. Also fail an update after a
  successful promotion and force an upstream outage on the next eligible build.
  Confirm stale fallbacks do not move either tag backward.

## 4. Reporting and Rollout

- [ ] 4.1 Make `beats-cve-report` depend on a successful `publish` and not on
  `update-fallbacks`. Use the published ECR digest for both Inspector requests.
  Confirm the report runs for that digest when the fallback update fails, does
  not run when publishing fails, and stays on the same digest if a later release
  moves the tag.
- [x] 4.2 Update the workflow documentation in `CLAUDE.md` and any relevant
  `README.md` passages. Document that intentional rollback requires separate
  authorization and cannot be triggered by editing a fallback variable.
- [ ] 4.3 Validate with `openspec validate auto-update-fallback-versions --strict`
  before merge. On the first normal release confirm the published versions,
  digest-bound report, and variable update or no-op without changing production
  state to force a scenario.
- [ ] 4.4 Archive the change after implementation and rollout verification.
