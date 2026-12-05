# Design

Jira: IGDD-3801

## Context

See `proposal.md` for motivation and `specs/component-version-resolution/spec.md`
for the required behavior. This document covers how `build.yml` gets there.

Current state of the `build` job that shapes the approach:

- `Resolve component versions` calls `api.github.com` twice with plain `curl -s`,
  no token and no retry, and silently substitutes `vars.FALLBACK_VERSION_*` when a
  call returns nothing. Nothing records whether a version came from upstream or
  from the fallback.
- Build and publish are one `docker buildx build --load --push` invocation in a
  `docker-container` builder, so there is no point at which a built image can be
  checked before `:latest` moves.
- `Capture beats version` runs `filebeat version` against ECR `:latest` after the
  push and feeds the `beats_version` job output used by `beats-cve-report`.
- `beats-cve-report` has `needs: build` and `if: github.event_name != 'pull_request'`,
  so it is skipped whenever `build` fails for any reason.
- The job has no `permissions:` block and no credential that can write Actions
  variables. The workflow `GITHUB_TOKEN` has no permission scope for them.

## Goals / Non-Goals

**Goals:**
- Keep every piece of new logic inside `build.yml`, readable top to bottom in the
  order it runs: resolve, guard, build, verify, push, update.
- Add exactly one new credential, scoped to one permission on one repository.
- Make each failure mode stop at the earliest step that can detect it, with an
  error that tells the reader what to do.

**Non-Goals:**
- Extracting the logic into a script under `.github/scripts/` or adding a local
  test harness. Proof is by dispatch runs (see Migration Plan).
- Serializing runs with a `concurrency:` group.
- Verifying the OpenSSL version inside the image against the resolved version.
- Changing how Alpine digest or APK index hash are resolved.

## Decisions

**Decision 1 — Record where each version came from as step outputs.**
`Resolve component versions` emits `openssl_source` and `beats_source`, each
`upstream` or `fallback`, next to the existing `openssl` and `beats` outputs. The
warning annotation, the guard, and the update step all key off these two values.
*Alternative considered:* infer "came from fallback" later by comparing the built
version with the variable. Rejected: equal values are the normal case when nothing
new was released, so equality cannot tell the two apart.

**Decision 2 — Retry with an explicit shell loop, not `curl --retry`.**
Each lookup is a small function called up to 3 times with waits of about 5 and
15 seconds, sending `Authorization: Bearer $GITHUB_TOKEN`. An attempt counts as
failed when the parsed version is empty, whatever the HTTP status was.
*Alternative considered:* `curl --retry 3`. Rejected: a rate-limit response is a
well-formed JSON body that `curl` treats as success, so the retry must be decided
on the parsed result. The token alone lifts the limit from the per-IP anonymous
quota to the repository's own quota, which is the likely cause of the 18 Nov
failure; the retry covers what remains.

**Decision 3 — Compare versions with `sort -V`.**
"Older", "equal", and "newer" are decided by `sort -V` on the two strings, which
orders `3.5.10` after `3.5.9`. One small shell function is used by both the guard
and the update step so they cannot disagree.
*Alternative considered:* a hand-written split-on-dots comparison. Rejected as more
code for the same result on the plain `X.Y.Z` versions both components use.

**Decision 4 — Run the downgrade guard inside `Resolve component versions`.**
The guard runs immediately after resolution and before the cache restore, so a
blocked run costs seconds and never touches the registry. It is skipped for a
component whose source is `fallback` (the value is the variable itself) or whose
variable is empty.

**Decision 5 — Build once with `--load`, verify, then `docker push` the loaded image.**
The buildx invocation keeps all its current arguments and tags but drops `--push`.
A verify step runs the loaded image twice: `openssl list -providers` must list the
FIPS provider, and `filebeat version` must equal the resolved Beats version. A push
step then pushes the three tags with `docker push`. The verify step also sets the
`beats_version` job output, replacing the separate `Capture beats version` step.
*Alternative considered:* a second `docker buildx build --push` served from the
build cache. Rejected: it publishes what the builder re-exports, not the image that
was verified, and it relies on the cache being complete. `docker push` publishes
exactly the bytes that passed the checks.
*Trade-off:* the pushed manifest is produced by the Docker engine instead of
buildx. With `--provenance=false --sbom=false` already set the image is a plain
single-platform manifest either way; this is confirmed on the first dispatch run
by checking that ECR enhanced scanning still reaches ACTIVE.

**Decision 6 — Mint the write token with `actions/create-github-app-token`.**
A dedicated GitHub App, owned by the IZGateway organization and installed on this
repository only, holds the repository **Variables: write** permission and nothing
else. The workflow reads two secrets, `VERSION_UPDATER_APP_CLIENT_ID` and
`VERSION_UPDATER_APP_PRIVATE_KEY`, and mints an installation token that expires
within the hour. The action scopes the token to the current repository by default,
and the token request additionally narrows it to the Variables permission. The
action is referenced by major tag, matching how the other `actions/*` actions in
this workflow are referenced.
*Alternatives considered:* a fine-grained or classic personal access token.
Rejected in the proposal discussion: both are tied to one person and are
long-lived, and the classic token reaches every repository that person can.

**Decision 7 — Check for the secrets explicitly before minting.**
A short step ahead of the token action fails with a message naming whichever of
the two secrets is empty. Without it, the action's own error for an empty input
does not say which repository setting to fix.

**Decision 8 — Write with `gh variable set`, re-reading the stored value first.**
The update step uses the `gh` CLI preinstalled on the runner with the App token in
`GH_TOKEN`. For each component whose source is `upstream`, it reads the variable's
current value, and writes only if the published version is strictly newer or the
variable is empty.
*Why re-read instead of using `vars.*`:* the `vars` context is fixed when the run
starts. A push to `main` and a scheduled run can overlap, and writing from a stale
comparison could move a variable backwards. Re-reading keeps the only-newer rule
true at the moment of the write.
*Alternative considered:* a `concurrency:` group on the workflow. Rejected: it
would queue or cancel builds to solve a problem that one extra read solves.

**Decision 9 — Keep the update in the `build` job and let `beats-cve-report` key off a "pushed" output.**
The update is the last step of `build`, guarded by
`github.event_name != 'pull_request' && github.ref == 'refs/heads/main'`. The push
step sets a job output, `image_pushed`, to `true`. `beats-cve-report` changes its
condition to run when the event is not `pull_request` and `image_pushed` is `true`,
regardless of the final result of `build`. A build that fails before the push
leaves the output unset, so the report job is skipped exactly as it is today.
*Alternative considered:* a separate `update-fallback-versions` job after `build`.
Rejected: the agreed behavior is that the `build` job itself goes red when the
fallback cannot be kept current, and a third job would also have to re-derive the
version and source outputs.

**Decision 10 — Name the drill input `force_fallback`.**
A `workflow_dispatch` boolean, default false. When true, the resolve step skips
both upstream lookups and takes the fallback branch for both components. Because
both sources are then `fallback`, the guard and the update are inert without any
special-casing. The input is empty on every other trigger, so it cannot affect
scheduled, push, or pull request runs.

**Security implications.**
- The App private key is the only new long-lived secret. It can change Actions
  variables on this repository and nothing else: no code, no secrets, no workflows.
- The worst outcome of a leaked key is a wrong fallback version. Raising a variable
  makes the guard block builds until it is corrected; lowering one only matters
  during an upstream outage, and the build still fails if that version's artifacts
  cannot be downloaded and verified.
- Pull request runs never reach the secret check, the token action, or the update
  step, so the token is never minted in a run built from unmerged changes.
- The `GITHUB_TOKEN` sent to `api.github.com` for lookups is the token the job
  already has; no permission is added for it.

## Risks / Trade-offs

- [A blocked downgrade fails every daily build until a maintainer lowers the
  variable] → The error states both versions and the exact remedy. Elastic marking
  an older-line patch as "latest" is the most likely trigger. See Open Questions
  for who receives the failure notification.
- [The App is not in place when the workflow change merges] → Main-branch runs fail
  at the secret check after the image is already published, and the CVE report
  still runs. The prerequisite is the first task, and the merge waits on it.
- [`image_pushed` is not available to `beats-cve-report` when `build` ends in
  failure] → GitHub evaluates job outputs from the steps that ran, so this is
  expected to work; it is exercised deliberately in the rollout (step 4 below)
  before the change is considered done. The fallback is the separate-job layout
  from Decision 9's alternative.
- [The token's permission-narrowing input name is not what the action expects] →
  The App itself only holds Variables write, so the token is correctly scoped even
  if the narrowing input is dropped. Confirmed on the first dispatch run.
- [Three more retries add time when GitHub's API is truly down] → Bounded at about
  30 seconds per component, against a build that takes several minutes.
- [`docker push` of three tags is not atomic] → Same exposure as today's multi-tag
  buildx push. A partial push fails the step, `image_pushed` stays unset, and no
  variable is written.
- [The verify step checks Beats but not the OpenSSL version] → Accepted. The
  OpenSSL version is passed as a build-arg to a from-source build that fails if the
  tarball for that version cannot be fetched.

## Migration Plan

1. An organization admin creates the GitHub App with repository Variables write,
   installs it on this repository only, and adds
   `VERSION_UPDATER_APP_CLIENT_ID` and `VERSION_UPDATER_APP_PRIVATE_KEY` as
   repository secrets.
2. Merge the `build.yml` change. The push-to-main run resolves from upstream and,
   because the stored variables are older than upstream today, updates both.
3. Drill: dispatch on `main` with `force_fallback` true. Expect the warning
   annotation, the summary entry, a published image built from the variables, and
   no variable write.
4. Update-failure check: dispatch on `main` with one variable set by hand to an
   older value and the private-key secret temporarily renamed. Expect `build` red
   at the secret check, the image published, and `beats-cve-report` running.
   Restore the secret and dispatch again; expect the variable to be updated.
5. Guard check: set one variable by hand above the current upstream version and
   dispatch. Expect the run to fail in `Resolve component versions` with nothing
   pushed. Restore the variable.

**Rollback:** revert the `build.yml` commit. The variables keep whatever values the
workflow last wrote, which the previous workflow reads the same way. The App and
its secrets can stay in place unused or be removed.

## Open Questions

- Who receives the workflow failure notification for scheduled runs, and is that
  enough for a blocked downgrade to be noticed within a day? This does not change
  the workflow.
- What the App is named and which admin owns its private key rotation.
