# Spec Delta

## Purpose

Defines how the release build in `build.yml` decides which OpenSSL and Beats
versions go into the image, so that a published `:latest` never carries an older
OpenSSL or Beats than the image it replaces, even when upstream version lookup fails.

## ADDED Requirements

### Requirement: Authenticated Upstream Lookup With Retry
The `Resolve component versions` step of the `build` job in `build.yml` SHALL
authenticate its `api.github.com` requests for the latest OpenSSL 3.5.x release and
the latest Beats release with the workflow `GITHUB_TOKEN`. For each component it
SHALL make up to 3 attempts, spread over roughly 30 seconds, before treating the
lookup as failed.

#### Scenario: Lookup succeeds on the first attempt
- **WHEN** `api.github.com` returns the latest OpenSSL 3.5.x and Beats releases
- **THEN** the step uses those versions and makes no further attempts

#### Scenario: Transient failure recovers
- **WHEN** the first attempt for a component returns no version and a later attempt within the 3 attempts returns one
- **THEN** the step uses the upstream version and does not use the fallback

#### Scenario: All attempts fail
- **WHEN** all 3 attempts for a component return no version
- **THEN** the lookup for that component is treated as failed and the fallback requirement applies

#### Scenario: One component fails, the other succeeds
- **WHEN** the OpenSSL lookup succeeds and the Beats lookup fails after 3 attempts (or the reverse)
- **THEN** the successful component uses its upstream version and only the failed component uses its fallback

### Requirement: Fallback To Stored Last-Known-Good Version
When the upstream lookup for a component fails, the `Resolve component versions`
step SHALL use the repository variable for that component
(`FALLBACK_VERSION_OPENSSL` or `FALLBACK_VERSION_BEATS`) and the build SHALL
proceed. If the lookup failed and the variable is unset or empty, the step SHALL
fail the run with an error naming the missing variable.

#### Scenario: Fallback is used
- **WHEN** the OpenSSL lookup fails and `FALLBACK_VERSION_OPENSSL` is set
- **THEN** the build proceeds with the version stored in `FALLBACK_VERSION_OPENSSL`

#### Scenario: Fallback variable missing
- **WHEN** the Beats lookup fails and `FALLBACK_VERSION_BEATS` is unset or empty
- **THEN** the step exits non-zero with an error naming `FALLBACK_VERSION_BEATS` and no image is built or published

### Requirement: Fallback Use Is Visible On The Run
Whenever a fallback version is used, the run SHALL carry a GitHub Actions warning
annotation and a job-summary entry that name the component and the fallback version
used. A log line alone SHALL NOT be the only signal.

#### Scenario: Fallback used for one component
- **WHEN** the build uses the fallback for Beats
- **THEN** the run page shows a warning annotation and a job-summary line stating that Beats used the fallback version and what that version is

#### Scenario: No fallback used
- **WHEN** both components resolve from upstream
- **THEN** no fallback warning annotation or summary entry is emitted

### Requirement: Downgrade Guard
Before the image is built, the `build` job SHALL compare each upstream-resolved
version with the stored fallback variable for that component. If the upstream
version is older, the run SHALL fail without building or publishing, and the error
SHALL state both versions and that a maintainer permits a deliberate downgrade by
lowering the variable by hand. The guard SHALL apply to every trigger, including
`pull_request`.

#### Scenario: Upstream is older than stored
- **WHEN** upstream resolves Beats `9.4.2` and `FALLBACK_VERSION_BEATS` is `9.4.4`
- **THEN** the run fails before the build step, nothing is pushed, and the error names both versions and the manual variable edit

#### Scenario: Upstream equals stored
- **WHEN** the upstream-resolved version equals the stored fallback version
- **THEN** the guard passes and the build proceeds

#### Scenario: Upstream is newer than stored
- **WHEN** the upstream-resolved version is newer than the stored fallback version
- **THEN** the guard passes and the build proceeds

#### Scenario: Comparison is numeric per version part
- **WHEN** upstream resolves OpenSSL `3.5.10` and `FALLBACK_VERSION_OPENSSL` is `3.5.9`
- **THEN** `3.5.10` is treated as newer and the guard passes

#### Scenario: Stored variable is empty
- **WHEN** a component resolves from upstream and its fallback variable is unset or empty
- **THEN** the guard passes for that component

#### Scenario: Maintainer permits a downgrade
- **WHEN** a maintainer lowers `FALLBACK_VERSION_BEATS` to the version upstream now resolves
- **THEN** the next run passes the guard and publishes that version

#### Scenario: Guard on a pull request
- **WHEN** a `pull_request` run resolves a version older than the stored fallback
- **THEN** the run fails the same way and nothing is pushed

### Requirement: Image Verified Before Publish
The `build` job SHALL verify the built image before pushing any tag. Verification
SHALL confirm that `openssl list -providers` in the image lists the FIPS provider
and that `filebeat version` in the image reports the Beats version the build
resolved. If either check fails, the run SHALL fail and no tag SHALL be pushed to
ghcr.io or ECR.

#### Scenario: Verification passes
- **WHEN** the image lists the FIPS provider and `filebeat version` matches the resolved Beats version
- **THEN** the image is pushed to ghcr.io `:latest` and ECR `:<run-number>` and `:latest`

#### Scenario: FIPS provider missing
- **WHEN** `openssl list -providers` in the built image does not list the FIPS provider
- **THEN** the run fails, nothing is pushed, and the previously published `:latest` is unchanged

#### Scenario: Beats version mismatch
- **WHEN** `filebeat version` in the built image reports a version different from the resolved Beats version
- **THEN** the run fails, nothing is pushed, and the error states both versions

### Requirement: Automatic Fallback Update
After a verified push, the `build` job SHALL update each fallback variable
independently when that component's version was resolved from upstream and is
strictly newer than the stored value, or when the stored value is unset or empty.
A version that came from the fallback SHALL NOT be written.

#### Scenario: New upstream version recorded
- **WHEN** a run on `main` publishes an image with upstream-resolved OpenSSL newer than `FALLBACK_VERSION_OPENSSL`
- **THEN** `FALLBACK_VERSION_OPENSSL` is set to that version

#### Scenario: Components update independently
- **WHEN** the published Beats version is newer than its variable and the published OpenSSL version equals its variable
- **THEN** only `FALLBACK_VERSION_BEATS` is written

#### Scenario: Nothing new
- **WHEN** both published versions equal their stored variables
- **THEN** neither variable is written and the run succeeds

#### Scenario: Version came from fallback
- **WHEN** a component's version in the published image came from its fallback variable
- **THEN** that component's variable is not written

#### Scenario: Stored variable empty
- **WHEN** a component resolved from upstream and its variable is unset or empty
- **THEN** the variable is set to the published version

#### Scenario: Build or verification failed
- **WHEN** the build, verification, or push fails
- **THEN** no fallback variable is written

### Requirement: Fallback Update Limited To Main-Branch Runs
Fallback variables SHALL be written only by runs triggered by `schedule`, `push`
to `main`, or `workflow_dispatch` on the `main` branch. `pull_request` runs and
`workflow_dispatch` runs on any other branch SHALL NOT write them.

#### Scenario: Scheduled run
- **WHEN** a scheduled run publishes a newer upstream-resolved version
- **THEN** the fallback variable is updated

#### Scenario: Pull request run
- **WHEN** a `pull_request` run builds with a newer upstream-resolved version
- **THEN** no fallback variable is written and the update step is skipped without failing the run

#### Scenario: Dispatch from a non-main branch
- **WHEN** `workflow_dispatch` runs on a branch other than `main`
- **THEN** no fallback variable is written and the update step is skipped without failing the run

### Requirement: Fallback Update Uses A Short-Lived GitHub App Token
The fallback update SHALL authenticate with a short-lived installation token
minted during the run from a GitHub App that has repository Variables write
permission, using an App ID and private key stored as secrets. A personal access
token SHALL NOT be used.

#### Scenario: Token minted for the update
- **WHEN** a run that is allowed to write reaches the fallback update
- **THEN** it mints an installation token from the App secrets and uses it to write the variables

#### Scenario: Run that may not write
- **WHEN** a `pull_request` run executes
- **THEN** no App token is minted

### Requirement: Fallback Update Failure Fails The Build Job
If a run that is allowed to write cannot complete the fallback update — because the
App secrets are missing, the token cannot be minted, or the variable write is
rejected — the `build` job SHALL fail with an error stating the cause. The already
published image SHALL remain published, and the `beats-cve-report` job SHALL still
run for that image.

#### Scenario: App secrets missing
- **WHEN** a run on `main` reaches the fallback update and the App ID or private key secret is absent
- **THEN** the `build` job fails with an error naming the missing secret

#### Scenario: Variable write rejected
- **WHEN** the variable write returns an error
- **THEN** the `build` job fails and the error identifies the variable that could not be written

#### Scenario: CVE report still runs
- **WHEN** the `build` job fails only at the fallback update, after the image was pushed
- **THEN** the `beats-cve-report` job runs against the published image

#### Scenario: Build failed before push
- **WHEN** the `build` job fails before the image is pushed
- **THEN** the `beats-cve-report` job does not run

### Requirement: Fallback Drill Input
`build.yml` SHALL accept a `workflow_dispatch` boolean input, default false, that
makes the `Resolve component versions` step treat the upstream OpenSSL and Beats
lookups as failed, so the fallback path can be exercised on demand. The input SHALL
have no effect on any other trigger.

#### Scenario: Drill run
- **WHEN** the workflow is dispatched with the drill input set to true
- **THEN** both components use their fallback variables, the fallback warning annotation and summary entry appear, and no fallback variable is written

#### Scenario: Drill with a missing variable
- **WHEN** the workflow is dispatched with the drill input set to true and a fallback variable is unset or empty
- **THEN** the run fails with the error naming the missing variable

#### Scenario: Input not set
- **WHEN** the workflow runs on `schedule`, `push`, `pull_request`, or a dispatch with the input left false
- **THEN** version lookup behaves normally
