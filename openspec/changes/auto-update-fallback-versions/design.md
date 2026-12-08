# Design

Jira: IGDD-3801

## Build and Verify

Run `build` for the existing triggers without production write credentials.
Resolve the highest published stable OpenSSL 3.5.x version and the latest
stable Beats release independently. Authenticate to
`api.github.com` with `GITHUB_TOKEN`, allow three attempts per component with
approximately 5- and 15-second waits, and cap each attempt at 4 seconds including
connection time and any pagination. Do not select an OpenSSL version from a
partial release list. The full release list is several megabytes over four or
more pages, which does not fit the 4-second cap reliably, so read the complete
list of `openssl-3.5.*` tags (one small request) and confirm that the highest
tag has a published stable release; skip a tag that is not released yet. A transport failure, unsuccessful HTTP response, or missing or
invalid version counts as a failed attempt. Avoid letting Bash exit on these
expected errors. Only use numeric `X.Y.Z` release versions; require the OpenSSL
version to be in the 3.5 series. If retries fail, use the corresponding repository
variable or fail if it is absent or invalid. Emit a warning and job summary when
a fallback is used and carry both normalized versions and sources as job outputs.

Load the single-platform image from buildx and verify the OpenSSL executable and
loaded library versions, the exact `fips` provider's active status, and both Beats
executables' versions. Check commands' exit status as well as their output. For
eligible runs, export the verified image with `docker save` and upload it as a
short-lived Actions artifact. Pass its artifact ID and local Docker image ID to
`publish`. Use that specific artifact for job retries; load it, check its image
ID, and push it without rebuilding. PRs, non-`main` dispatches, and dispatches
with `force_fallback` do not hand off an image to `publish`. The drill skips both
upstream lookups and has no production side effects.

## Production Promotion

Use a `publish` job gated on the explicit event allowlist, `refs/heads/main`,
and a non-drill run. Give it a fixed production concurrency group with no
in-progress cancellation and `queue: max` so a new release does not normally
discard a waiting release. Do not depend on queue order for freshness. Hold the
group from the baseline read through the last push. No
other automatic path may move either production `:latest` tag. Credentials are
plain repository secrets; no GitHub environment is used. The job's event and
`main` conditions are therefore the only thing that keeps other branches from
publishing, so changes to those conditions need the same review as the release
itself. Pull requests from forks receive no secrets.

After acquiring the group, resolve each registry's `:latest` to a digest. Pull the
existing images by digest and read their OpenSSL and both Beats versions with the
same probes used for the candidate. This also works for existing images without
new labels. If lookup or probing fails, including missing `:latest` or inconsistent
version information, stop before pushing anything; investigate or restore the
baseline through the authorized maintenance procedure. Do not substitute fallback
values for a missing baseline.

Compare the candidate for each component with both current images using numeric
version ordering (`sort -V` on validated `X.Y.Z` inputs). It must be equal to or
newer than both. Share the comparison helper between the promotion and update
steps rather than relying on functions defined in a previous shell step. Report
the component, registry, and both versions when the guard blocks a run. A
fallback edit is not an override. A separate authorized rollback procedure must
coordinate with this publish group so it cannot race with an automatic release.

Push the ECR run-number tag and capture the manifest digest from that push.
Promote that same manifest to ECR `:latest` and expose the digest as
`publish.ecr_digest`; do not re-resolve `:latest` for reporting. Then push GHCR
`:latest`. The tags are not an atomic transaction: if GHCR fails, the job fails
and ECR stays published. Re-running the job brings GHCR in line, because the
guard passes an equal candidate. A later release compares against both
registries and can also bring them back into sync without stepping back in
either.

## Fallback Update and Report

Run the fallback update as its own job, `update-fallbacks`, after `publish`
succeeds. A failure there marks the run failed without touching publishing or
the report, and the App key is never held in a job that has registry
credentials. Skip the job when both components used fallback. Otherwise mint a
short-lived installation token with `actions/create-github-app-token`. The
action has no input that narrows a token to the Variables permission, so the
scope comes from the organization-owned App holding no other permission and
being installed on this repository only. Keep `VERSION_UPDATER_APP_CLIENT_ID`
and `VERSION_UPDATER_APP_PRIVATE_KEY` as repository secrets. Never pass the App
token to the build, publish, or report jobs.

Read the current repository variables with a successful, paginated list call.
This distinguishes an absent variable from a failed read. For each
upstream-sourced component, set its variable if missing, empty, or strictly
older; leave equal or newer values alone. Because each value is read fresh and
only ever raised, overlapping runs cannot move a fallback backwards; the job
has its own concurrency group and does not hold the publish group. Treat a
non-empty invalid value as a configuration error, not permission to overwrite.
Log the outcome for each component. A failed credential check, read, or write
fails the job with an actionable error and does not roll back images or
variables. The registry guard protects the next release even if no update succeeds.

Make `beats-cve-report` depend on `build` and `publish` with the default
success condition, and not on `update-fallbacks`. Both Inspector calls use
`imageDigest` from `publish.ecr_digest`, not `imageTag=latest`. Keep the verified
Beats version from `build` for report metadata and preserve the existing
schedule and email conditions.

## Rollout

Before merging, provision the App and its two repository secrets, check the registry
write paths, and let any in-flight runs of the old publisher finish. Once the
guard is live, do not rerun old publishers against production. Rehearse from a
branch with a temporary commit that sets `RELEASE_TAG` to a test tag and lets
that branch publish; revert it before merge. The guard still reads the live
`:latest` images, and the fallback update is real. Test overlapping candidates, partial promotion,
update failure followed by a fallback build, and report identity. Do not change
live fallbacks or delete production secrets to force a test.

On the first normal release, equal fallbacks are a successful no-op; both already
matched the Dec 4 build at review time. Confirm the production report uses the
published digest. Assign ownership for App key rotation and failure alerts.
Reverting this workflow removes the guard and restores the old downgrade risk.
