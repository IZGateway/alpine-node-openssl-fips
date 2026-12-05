# Proposal

Jira: IGDD-3801

## Why

On 18 Nov 2026 the scheduled `build.yml` run could not resolve the latest OpenSSL
and Beats versions from `api.github.com`, fell back to the repository variables
`FALLBACK_VERSION_OPENSSL` and `FALLBACK_VERSION_BEATS`, and published `:latest`
with those versions. The variables are maintained by hand and had not been touched
since August, so the image was downgraded, Inspector re-reported CVEs that were
already resolved, and duplicate tickets landed on the vulnerability board.

A build must never publish `:latest` with OpenSSL or Beats older than the image it
replaces. Keeping the fallbacks current without manual work is how we get there,
together with making the lookup less likely to fail and refusing to publish a
downgrade.

## What Changes

All changes are in `.github/workflows/build.yml`, job `build`.

- **Lookup hardening** — the two `api.github.com` calls in the
  `Resolve component versions` step send the workflow `GITHUB_TOKEN` and retry
  (3 attempts, about 30 seconds in total) before the fallback is used. In the
  18 Nov run only these two unauthenticated calls failed while the Alpine lookups
  succeeded, which points at the anonymous rate limit on shared runners.
- **Visible fallback** — when a fallback version is used the build still proceeds,
  but the run carries a `::warning::` annotation and a job-summary line instead of
  only a log line.
- **Downgrade guard** — if upstream resolves a version older than the stored
  `FALLBACK_VERSION_*` value for that component, the run fails before anything is
  published. A deliberate downgrade is made by a maintainer lowering the variable
  by hand; the failure message says so.
- **Verify before publish** — the single build-and-push step becomes build, verify,
  push. Verification confirms that `openssl list -providers` shows the FIPS
  provider and that `filebeat version` in the image equals the resolved Beats
  version. A failed check stops the run before `:latest` is pushed.
- **Automatic fallback update** — after a verified push, each of
  `FALLBACK_VERSION_OPENSSL` and `FALLBACK_VERSION_BEATS` is updated independently
  when the upstream-resolved version is strictly newer than the stored one. A
  version that itself came from fallback is never written. Only `schedule`,
  `push` to `main`, and `workflow_dispatch` runs write; `pull_request` runs never do.
- **New credential** — the workflow `GITHUB_TOKEN` cannot write Actions variables,
  so the update uses a short-lived token minted from a GitHub App that has
  repository Variables write permission and is installed on this repository only.
  The App ID and private key are stored as secrets.
- **Loud update failure** — if the variable write fails, or the App secrets are
  missing on a run that is allowed to write, the `build` job fails. The image stays
  published and `beats-cve-report` still runs.
- **Fallback drill** — a new `workflow_dispatch` input makes the run treat the
  upstream lookup as failed, so the fallback path can be exercised on demand.

## Capabilities

### New Capabilities

- `component-version-resolution`: how the release build resolves OpenSSL and Beats
  versions — authenticated lookup with retry, fallback to stored last-known-good
  versions, the downgrade guard, pre-publish verification of the built image, and
  automatic update of the stored fallback versions.

### Modified Capabilities

None. `daily-cve-scan`, `weekly-email-report`, and `cve-reports-branch` keep their
requirements. The in-flight `daily-image-build` change is independent of this one.

## Impact

- **`.github/workflows/build.yml`** — `Resolve component versions` step, the
  build-and-push step (split into build, verify, push), new fallback-update step,
  new `workflow_dispatch` input, and the `beats-cve-report` job condition so it
  still runs when only the fallback update failed.
- **Repository settings** — a GitHub App created by an organization admin and
  installed on this repository, plus two new secrets for its ID and private key.
  This is a prerequisite: without it, main-branch runs fail at the update step.
- **Repository variables** — `FALLBACK_VERSION_OPENSSL` and `FALLBACK_VERSION_BEATS`
  become workflow-maintained. Manual edits remain possible and are the way to
  permit a deliberate downgrade.
- **Operational** — a blocked downgrade fails every daily build until a maintainer
  lowers the variable, so the workflow failure notification must reach someone.
- **Upstream-version resolution** — still resolved from upstream at build time; no
  versions are hard-coded by this change.
- **Unaffected** — the orphan `cve-reports` and `cve-reports-snapshot` branches,
  email gating, email content, and the CVE diff logic.

## Out of Scope

- `build-snapshot.yml`, including its unauthenticated `api.github.com` call. It
  never tags `:latest`.
- The hard-coded fallback constants in the `Dockerfile`. CI always passes
  build-args, so they only affect local builds.
- `pull_request` runs of `build.yml` pushing `:latest` to ghcr.io and ECR. This is
  a separate way to publish an unintended image and needs its own ticket. PR runs
  are subject to the new downgrade guard and verification but never write the
  fallback variables.
- An `allow_downgrade` dispatch input or any other automated downgrade override.
