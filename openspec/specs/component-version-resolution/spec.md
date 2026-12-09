# component-version-resolution Specification

## Purpose
Keep the release build's fallback versions current without automatically
downgrading the production images in GHCR or ECR.

## Requirements

### Requirement: Authenticated Upstream Lookup With Retry

The release workflow SHALL authenticate its lookup for the highest published
stable OpenSSL 3.5.x version and highest published stable Beats release with `GITHUB_TOKEN`.
It SHALL attempt each lookup independently up to three times, with a per-request
timeout and a total budget of no more than 60 seconds per component.
Only valid stable `X.Y.Z` releases, in the 3.5 series for OpenSSL, SHALL be accepted
from a successful HTTP response.

#### Scenario: Successful lookup
- **WHEN** a lookup returns a valid release on any attempt
- **THEN** that component uses the upstream version and makes no more attempts

#### Scenario: Lookup fails
- **WHEN** all three attempts fail or return no valid version for a component
- **THEN** the workflow tries the fallback for only that component

### Requirement: Visible Fallback To Stored Version

When the upstream lookup fails, the build SHALL use the corresponding repository
variable, `FALLBACK_VERSION_OPENSSL` or `FALLBACK_VERSION_BEATS`, and identify the
component and version in a run warning and job summary. If the variable is
missing, empty, or invalid, the build SHALL fail with an error naming the
variable. The build SHALL record each resolved version and its source.

#### Scenario: Mixed sources
- **WHEN** OpenSSL resolves from upstream but the Beats lookup fails and its fallback is valid
- **THEN** only Beats uses fallback and gets a warning and summary entry

#### Scenario: Fallback unavailable
- **WHEN** a component needs fallback and its variable is missing, empty, or invalid
- **THEN** the run fails with the variable name and does not build or publish the image

### Requirement: Image Verified Before Publish

The workflow SHALL verify the candidate's OpenSSL executable and loaded library
versions, Filebeat version, and Metricbeat version against the resolved
versions. It SHALL confirm that the `fips` provider is active. A failed check
SHALL prevent publishing. The eligible publishing job SHALL use the same
verified image, not a rebuild.

#### Scenario: Version mismatch or inactive provider
- **WHEN** a version check fails or the FIPS provider is not active
- **THEN** the run fails and pushes no image tags

#### Scenario: Verified image handoff
- **WHEN** an eligible run verifies an image
- **THEN** the publisher loads and checks the identity of that image before using it

### Requirement: Production Publishing Limited To Main

Only a scheduled run, push, or manual dispatch on `refs/heads/main` SHALL be
eligible to publish, except that fallback drills SHALL NOT publish. The
publishing job SHALL be the only automatic writer of the production release
tags. PR, non-`main` dispatch, and drill runs SHALL NOT push image tags, mint
the App token, or update fallback variables.

#### Scenario: Pull request or non-main dispatch
- **WHEN** a pull request or non-main dispatch produces a valid candidate
- **THEN** it verifies the image locally and does not publish or write variables

### Requirement: Production Downgrade Guard

The publishing job SHALL serialize baseline reads, comparisons, and pushes
across releases. Before pushing, it SHALL inspect each registry's
current `:latest` image by digest and reject an unreadable baseline or any
candidate with older installed OpenSSL or Beats. This applies to every
candidate, including fallback builds. Intentional downgrades require a separate
authorized procedure, not a fallback variable edit.

#### Scenario: Stale fallback after update failure
- **WHEN** a newer image was published, its fallback update failed, and a later run builds with the older fallback
- **THEN** the later run fails without pushing, with an error identifying the registry, component, and versions

#### Scenario: Overlapping releases
- **WHEN** a candidate reaches the guard after another run published a newer component version
- **THEN** the guard uses the newly published image as its baseline and blocks the older candidate

#### Scenario: Registries differ
- **WHEN** ECR and GHCR serve different versions because of a partial promotion
- **THEN** the candidate must meet the installed version of each component in both registries

#### Scenario: Versions compare numerically
- **WHEN** the candidate has OpenSSL `3.5.10` and the published images have OpenSSL `3.5.9`
- **THEN** the OpenSSL comparison passes

#### Scenario: Baseline unavailable
- **WHEN** either current production tag or its installed versions cannot be confirmed
- **THEN** the run fails before pushing and identifies the unavailable baseline

### Requirement: Automatic Fallback Update

After both production `:latest` tags publish, a separate fallback update job
SHALL read each upstream-sourced component's current variable and set it
independently only if absent, empty, or strictly older. It SHALL NOT write
fallback-sourced versions. It SHALL use a short-lived GitHub App token for an
App that holds only repository Variables write on this repository, not a
personal access token. If neither source is upstream, the job SHALL NOT run.

#### Scenario: One new version
- **WHEN** both tags publish, upstream Beats is newer than its stored value, and OpenSSL is unchanged or came from fallback
- **THEN** only the Beats variable is written

#### Scenario: Variable missing
- **WHEN** both tags publish and an upstream-sourced component's variable is absent or empty
- **THEN** that variable is set to the verified version

#### Scenario: Equal or newer values stored
- **WHEN** both tags publish and each stored variable is at least as new as the corresponding upstream-sourced version
- **THEN** neither variable is written and the update succeeds

#### Scenario: Promotion incomplete
- **WHEN** either production tag fails to publish
- **THEN** neither fallback variable is written

#### Scenario: Only fallbacks used
- **WHEN** an eligible release publishes with fallback versions for both components
- **THEN** the fallback update job is skipped and makes no App credential check or variable API call

### Requirement: Fallback Update Failure Is Visible

If the fallback update job cannot authenticate, read, or complete a required
update, it SHALL fail with an actionable error, which marks the run failed. It
SHALL NOT revert already published images or completed writes, and it SHALL NOT
prevent the CVE report for the published image. An invalid non-empty stored
version SHALL be treated as a configuration error rather than overwritten.

#### Scenario: Variable write fails after publication
- **WHEN** the API rejects a variable write after both production tags publish
- **THEN** the fallback update job fails, names the variable, and leaves the published images in place

#### Scenario: Credentials missing
- **WHEN** the App client ID or private key secret is not set
- **THEN** the fallback update job fails with an error naming the missing secret

#### Scenario: Report unaffected
- **WHEN** the fallback update job fails
- **THEN** the run is marked failed and `beats-cve-report` still runs for the published image

### Requirement: Verify-Only Fallback Drill

The release workflow SHALL accept a `workflow_dispatch` boolean input
`force_fallback`, default false. Setting it to true SHALL skip both upstream
lookups and run through fallback resolution and image verification without
publishing or updating any variables. It SHALL have no effect on other triggers.

#### Scenario: Drill on main
- **WHEN** a manual dispatch on `main` enables the drill and both fallback values are valid
- **THEN** both components use fallback, emit warnings and summary entries, and the run verifies but does not publish the image
