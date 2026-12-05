# Tasks

Jira: IGDD-3801. All workflow edits are in `.github/workflows/build.yml`, job
`build`, unless a task says otherwise. See `design.md` for the decision each task
implements and `specs/component-version-resolution/spec.md` for the required behavior.

## 1. One-Time Setup (organization admin, before the workflow change merges)

- [ ] 1.1 Create a GitHub App owned by the IZGateway organization with exactly one
  permission, repository **Variables: Read and write**, and no webhook. Verify the
  App's permissions page lists only that permission.
- [ ] 1.2 Install the App on `IZGateway/alpine-node-openssl-fips` only. Verify the
  installation page shows "Only select repositories" with that single repository.
- [ ] 1.3 Generate a private key for the App and add repository secrets
  `VERSION_UPDATER_APP_CLIENT_ID` (the App's Client ID) and
  `VERSION_UPDATER_APP_PRIVATE_KEY` (the full PEM). Verify both names appear in
  `gh secret list --repo IZGateway/alpine-node-openssl-fips`.
- [ ] 1.4 Confirm `FALLBACK_VERSION_OPENSSL` and `FALLBACK_VERSION_BEATS` exist and
  are non-empty with `gh variable list --repo IZGateway/alpine-node-openssl-fips`.
  Do not hand-edit their values; the first main-branch run updates them.

## 2. Version Lookup: Auth, Retry, Drill, Visibility

- [ ] 2.1 Add a `workflow_dispatch` boolean input `force_fallback` (default false)
  with a description saying it treats the upstream OpenSSL and Beats lookups as
  failed. Verify the input appears on the "Run workflow" form after the branch is
  pushed.
- [ ] 2.2 In `Resolve component versions`, pass `GITHUB_TOKEN` and the
  `force_fallback` input into the step's `env:`, and send
  `Authorization: Bearer $GITHUB_TOKEN` on both `api.github.com` requests. Verify by
  reading the step: no input or secret is interpolated directly into the script body.
- [ ] 2.3 Wrap each lookup in a shell function called up to 3 times with waits of
  about 5 and 15 seconds, treating an empty parsed version as a failed attempt, and
  skipping the lookups entirely when `force_fallback` is true. Verify by running the
  extracted function locally with a bad URL: it makes 3 attempts and returns empty.
- [ ] 2.4 Keep the existing fallback and missing-variable error behavior, and emit
  new step outputs `openssl_source` and `beats_source` with value `upstream` or
  `fallback`. Verify the "Resolved:" log line prints the source next to each version.
- [ ] 2.5 When a component uses its fallback, emit a `::warning::` annotation and
  append a line to `$GITHUB_STEP_SUMMARY`, each naming the component and the version.
  Verify nothing is emitted on the upstream path by reading the branch conditions.

## 3. Downgrade Guard

- [ ] 3.1 Add one shell function in `Resolve component versions` that compares two
  versions with `sort -V` and reports older, equal, or newer. Verify locally:
  `3.5.10` vs `3.5.9` is newer, `9.4.2` vs `9.4.4` is older, equal inputs are equal.
- [ ] 3.2 After resolution, for each component whose source is `upstream` and whose
  fallback variable is non-empty, fail the step if the resolved version is older.
  The error states both versions, names the variable, and says a maintainer permits
  a deliberate downgrade by lowering that variable in repository settings. Verify
  the guard sits before the cache-restore step and has no event condition, so it
  also applies to `pull_request` runs.

## 4. Build, Verify, Push

- [ ] 4.1 Remove `--push` from the `docker buildx build` invocation and rename the
  step to reflect that it only builds; keep `--load`, all build-args, cache
  arguments, and the three `-t` tags unchanged. Verify with a diff that no other
  argument changed.
- [ ] 4.2 Add a verify step after the build that runs the loaded image and fails
  unless `openssl list -providers` lists the FIPS provider. Verify the failure
  message says the FIPS provider was not found.
- [ ] 4.3 In the same verify step, run `filebeat version` in the loaded image, fail
  with both versions in the message if it differs from the resolved Beats version,
  and write it to the step output that feeds the `beats_version` job output. Verify
  the job-level `outputs.beats_version` now points at the verify step.
- [ ] 4.4 Add a push step that pushes the ghcr.io `:latest`, ECR `:<run-number>`,
  and ECR `:latest` tags with `docker push`, then sets step output
  `image_pushed=true`; expose it as a `build` job output. Verify the output is
  written only after all three pushes succeed.
- [ ] 4.5 Delete the `Capture beats version` step. Verify no remaining reference to
  `steps.beats-version` with `grep -n "beats-version" .github/workflows/build.yml`.

## 5. Fallback Update

- [ ] 5.1 Add a step, conditioned on
  `github.event_name != 'pull_request' && github.ref == 'refs/heads/main'`, that
  fails with a message naming whichever of `VERSION_UPDATER_APP_CLIENT_ID` or
  `VERSION_UPDATER_APP_PRIVATE_KEY` is empty. Verify the secrets are passed through
  `env:` and never echoed.
- [ ] 5.2 Add an `actions/create-github-app-token` step with the same condition,
  using the two secrets and narrowing the token to the Variables write permission.
  Check the action's README for the current major version and the exact
  permission input name before writing it. Verify no `owner` or `repositories`
  input is set, so the token is scoped to this repository.
- [ ] 5.3 Add the update step with the same condition and the App token in
  `GH_TOKEN`. For each component whose source is `upstream`, read the variable's
  current value with `gh variable get`, and run `gh variable set` only when the
  published version is strictly newer (using the function from 3.1) or the variable
  is empty. Log one line per component stating updated, unchanged, or skipped
  because the version came from fallback. Verify a failed `gh` call fails the step
  with the variable name in the message.
- [ ] 5.4 Confirm the three steps from 5.1–5.3 are the last steps of the `build`
  job and come after the push step, so a failure there leaves the image published.

## 6. CVE Report Job Condition

- [ ] 6.1 Change the `beats-cve-report` job `if:` so it runs when the event is not
  `pull_request` and `needs.build.outputs.image_pushed == 'true'`, regardless of
  the `build` job's final result. Verify by reading the expression that a `build`
  failure before the push (output unset) still skips the job.

## 7. Documentation

- [ ] 7.1 Update the `build.yml` description in `CLAUDE.md` (CI architecture
  section): authenticated lookup with retry, the downgrade guard, build-verify-push,
  the automatic `FALLBACK_VERSION_*` update and its two secrets, and the
  `force_fallback` input; remove the sentence about capturing the Beats version
  after the push. Verify every step name mentioned exists in `build.yml`.
- [ ] 7.2 If `README.md` describes the fallback variables or the build steps, bring
  it in line with 7.1; otherwise leave it. Verify with
  `grep -n -i "fallback" README.md`.
- [ ] 7.3 Open a follow-up Jira ticket for `pull_request` runs of `build.yml`
  pushing `:latest` to ghcr.io and ECR, and reference its key in the pull request
  description. Verify the ticket exists in project IGDD with component Base Image.

## 8. Verification (after merge, dispatched on `main`)

- [ ] 8.1 Normal run: confirm the push-to-main run (or a dispatch with defaults)
  resolves both versions from upstream, passes verification, publishes, and updates
  both variables. Confirm with `gh variable list` that both values and their
  updated timestamps changed, and that ECR enhanced scanning reaches ACTIVE in
  `beats-cve-report`.
- [ ] 8.2 No-change run: dispatch again with defaults. Confirm the update step logs
  both components as unchanged and the variables' updated timestamps do not move.
- [ ] 8.3 Auto-update: set `FALLBACK_VERSION_BEATS` by hand to an older released
  version, dispatch with defaults, and confirm only that variable is rewritten to
  the published version.
- [ ] 8.4 Fallback drill: dispatch with `force_fallback` true. Confirm the run page
  shows a warning annotation and a summary line for each component, the image is
  published with the versions from the variables, and neither variable is written.
- [ ] 8.5 Downgrade guard: set `FALLBACK_VERSION_OPENSSL` by hand to a version above
  the current upstream release, dispatch with defaults, and confirm the run fails in
  `Resolve component versions` with both versions in the error and nothing pushed
  (ECR has no tag for that run number). Restore the variable afterwards.
- [ ] 8.6 Update failure: set one variable to an older value, temporarily delete the
  `VERSION_UPDATER_APP_PRIVATE_KEY` secret, and dispatch with defaults. Confirm the
  `build` job is red at the secret check naming that secret, the image for that run
  number is in ECR, and `beats-cve-report` ran. Restore the secret, dispatch again,
  and confirm the variable is updated.
- [ ] 8.7 Pull request run: on the pull request for this change, confirm the token
  and update steps are skipped, the run is not failed by them, and the variables are
  untouched.
- [ ] 8.8 Run `openspec validate auto-update-fallback-versions --strict` and confirm
  it reports the change as valid.

## Workflow follow-up

- Archive the change with `/opsx:archive` once the pull request is merged and the
  verification group is complete.
