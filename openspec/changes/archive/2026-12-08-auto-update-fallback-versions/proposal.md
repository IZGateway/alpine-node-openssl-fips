# Proposal

Jira: IGDD-3801

## Why

On 18 Nov 2026, the scheduled release build could not resolve the latest OpenSSL
and Beats versions. It used old repository fallback values and published them as
`:latest`. Inspector reported vulnerabilities that had already been resolved.
The run log confirms fallback use but does not establish why the lookups failed.

Keep the fallbacks current after successful releases and prevent an automatic
downgrade even when the fallback values are stale, missing, or manually edited.

## What Changes

- Authenticate and retry upstream lookups with a time limit. Keep fallback use
  visible on the run and record each version's source.
- Build and verify OpenSSL, active FIPS, Filebeat, and Metricbeat before publishing.
  Only scheduled runs, pushes to `main`, and manual runs on `main` can publish.
  Pull requests and non-`main` dispatches build and verify without pushing any tags.
- Serialize production publishing and fallback updates. Before pushing, compare
  the candidate with the images currently served as `:latest` by both GHCR and
  ECR. An older candidate, or a baseline that cannot be established, blocks
  publishing. The guard applies to upstream and fallback versions alike.
- After both production tags publish, update each fallback independently for a
  newer verified upstream version. Use a repository-scoped GitHub App token.
  A failed update fails the release run without reverting the published image.
- Run the CVE report against the exact ECR digest published by the run. The
  fallback update is a separate job, so its failure does not stop the report.
- Add a verify-only `force_fallback` dispatch input. Run release-path tests
  from a branch that publishes only a test tag, not by changing production
  variables or credentials.

## Capabilities

### New Capabilities

- `component-version-resolution`: version lookup, fallback, image verification,
  production promotion guard, and automatic fallback maintenance.

### Modified Capabilities

- `daily-cve-scan`: trigger on a successful publish and use that image digest.
- `weekly-email-report`: the Beats version in the report is the resolved version,
  confirmed against Filebeat and Metricbeat in the built image.

## Impact

- Release workflow `.github/workflows/build.yml`, production registry
  credentials, and documentation. `build-snapshot.yml`, email gating, and CVE
  report contents are unchanged. The in-flight daily build cadence is unchanged.
- Repository variables remain the outage defaults, not the authority for what
  can replace `:latest`. Provision the App and protect production credentials
  before merging. Existing live images serve as the initial comparison baseline.

## Out of Scope

- Dockerfile defaults for local builds and the snapshot workflow.
- Implementing an intentional rollback. Use a separate authorized procedure;
  lowering a fallback variable does not bypass the guard.
