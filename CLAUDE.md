# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this repo produces

A single Docker image — `alpine-node-openssl-fips` — bundling Alpine 3.23, Node 24
(Alpine's dynamically-linked build), a from-source build of OpenSSL 3.5.x configured
with the FIPS provider, and Elastic filebeat/metricbeat binaries. The image is the
base layer for FISMA-moderate IZ Gateway services that require a FIPS encryption module.

There is **no application code** here. The repo is the `Dockerfile`, GitHub Actions
workflows that build/scan/publish the image, and OpenSpec specs documenting those
workflows. There are no unit tests, linters, or `package.json` — the "test" is that
`docker build` succeeds and `openssl list -providers` shows the FIPS provider loaded.

## Build & verify

```bash
# Local build — resolves latest OpenSSL 3.5.x + latest Beats from upstream APIs at build time
docker build -t alpine-node-openssl-fips:dev .

# Pin versions (CI passes these; the Dockerfile falls back to API lookup when unset)
docker build \
  --build-arg OPENSSL_VERSION=3.5.6 \
  --build-arg BEATS_VERSION_OVERRIDE=9.3.2 \
  -t alpine-node-openssl-fips:dev .

# Confirm the FIPS provider is active inside the image
docker run --rm alpine-node-openssl-fips:dev openssl list -providers
```

Version numbers in commits/PRs should generally not be hard-coded: the canonical
version is whatever the upstream APIs return at build time. The fallback constants in
the Dockerfile (`3.5.6`, `9.3.2`) exist only for API outages, not as canonical pins.

## Image architecture (`Dockerfile`)

Two-stage build. Understanding the FIPS wiring requires reading both stages plus
`openssl_fips_insert.txt` together:

1. **Stage 1 `openssl-build`** — Alpine + build deps. Downloads the OpenSSL 3.5.x source
   tarball from GitHub Releases (version from `OPENSSL_VERSION` arg or GitHub API),
   runs `./Configure enable-fips && make && make install`, copies `fips.so` into
   `/usr/lib/ossl-modules/`, generates `fipsmodule.cnf` via `openssl fipsinstall`, then
   uses an `awk` splice to replace the default commented-out `# fips = fips_sect` block
   in `/usr/local/ssl/openssl.cnf` with the active provider block from
   `openssl_fips_insert.txt`. The original config is preserved as `openssl.cnf.dist`.
2. **Stage 2** — Fresh Alpine. Installs `nodejs npm` plus operational packages
   (`nginx`, `dnsmasq`, `bind-tools`, `logrotate`, `curl`, `ca-certificates`, etc., some
   with version pins for CVE patches), copies `/usr/local` and `fips.so` from stage 1,
   then downloads filebeat + metricbeat tarballs. SNAPSHOT versions come from
   `snapshots.elastic.co`; released versions from `artifacts.elastic.co`.

**Key invariant:** both stages set `OPENSSL_FIPS=1` and
`LD_LIBRARY_PATH=/usr/local/lib:/usr/local/lib64:/usr/lib/ossl-modules` so the OS
`openssl` CLI and the dynamically-linked `node` load the FIPS-enabled OpenSSL built in
stage 1, not Alpine's system OpenSSL. `openssl_fips_insert.txt` is the FIPS-only provider
config — editing it changes which providers the image loads by default.

## CI architecture (`.github/workflows/`)

All three workflows target AWS ECR + ghcr.io:

- **`build.yml`** — Production pipeline. Triggers: daily 10:00 UTC, push to main,
  PRs to main, manual dispatch. Four jobs:
  - `build` — runs for every trigger and never pushes. Resolves component versions
    (Alpine digest, highest stable OpenSSL 3.5.x, highest stable Beats) with authenticated
    `api.github.com` lookups, 3 attempts each. If a lookup fails it uses the repo variable
    `FALLBACK_VERSION_OPENSSL` / `FALLBACK_VERSION_BEATS` and puts a warning on the run.
    Builds with buildx local cache (`.buildx-cache/`), then verifies the loaded image:
    OpenSSL executable and library versions, the `fips` provider active, Filebeat and
    Metricbeat versions. On runs allowed to publish it hands the verified image to
    `publish` as a short-lived artifact.
  - `publish` — only for schedule, push, or dispatch on `main` (never PRs, other
    branches, or a `force_fallback` drill). Runs in one serialized concurrency group.
    Loads the verified image (no rebuild), then the **downgrade guard** pulls what
    ECR and GHCR currently serve as `:latest` and
    refuses to publish if the candidate's OpenSSL or Beats is older than either, or if
    either baseline cannot be read. Pushes ECR `:<run-number>` + `:latest`, then
    `ghcr.io/izgateway/alpine-node-openssl-fips:latest`.
  - `update-fallbacks` — after a successful publish, raises each fallback variable
    that is older than a version resolved from upstream, using a GitHub App token
    (`VERSION_UPDATER_APP_CLIENT_ID` / `VERSION_UPDATER_APP_PRIVATE_KEY` repository
    secrets). Skipped when both versions came from fallback. A failure here marks the
    run failed but does not affect the published image or the CVE report. App setup,
    failure causes, and key rotation: `docs/fallback-updater-app.md`.
  - `beats-cve-report` — runs when `publish` succeeds and scans the exact image digest
    it pushed to ECR (not the `:latest` tag). Polls ECR Enhanced Scan until ACTIVE,
    pulls findings, filters to `filebeat|metricbeat` packages via jq, generates
    JSON+CSV, diffs against the most recent dated report on the `cve-reports` branch,
    emails Elastic security on the Monday scheduled run, commits the report to
    `cve-reports`.

  The fallback variables are outage defaults only. They are not the authority for what
  may replace `:latest`: the guard compares against the live images, so **editing a
  fallback variable cannot cause or permit a downgrade**. An intentional rollback needs
  separate authorization and a manual procedure outside this workflow. The
  `force_fallback` dispatch input is a verify-only drill: it skips both upstream
  lookups, builds and verifies with the fallback variables, and publishes nothing.
- **`build-snapshot.yml`** — Same shape as `build.yml` but Mon 08:00 UTC (intentionally
  *before* the release build), targeting upcoming Beats SNAPSHOT versions. Builds into ECR
  repo `alpine-node-openssl-fips-snapshot` tagged `future-beats` (never `:latest`). Reports
  go to the `cve-reports-snapshot` branch (auto-created on first run).
- **`build-snapshot-placeholder.yml`** — Empty stub on `main`; keeps GitHub's UI happy.

### CVE pipeline scripts (`.github/scripts/`)

- `inspector-report.jq` — converts ECR enhanced-findings JSON to CSV rows. `--arg paths`
  is the filePath regex filter; `--arg cutoff` is a date filter (empty = no filter).
- `beats-cve-diff.sh` — prints CVE IDs in `current.json` absent from `baseline.json`
  (all current IDs if baseline is missing).
- `beats-cve-email.sh` — builds the HTML email body. Optional 6th positional arg is the
  label suffix the snapshot workflow passes ("SNAPSHOT").

- `release-lib.sh` — shell functions sourced by `build.yml`: version validation and
  comparison, upstream lookup with retry and fallback, image probes, the downgrade
  check, and the fallback-update decision. `test-release-lib.sh` exercises them with
  stub `curl`/`docker` commands; run it locally after editing the library.

### Trigger gating to remember

The email + cve-reports commit steps in `build.yml` run only on the Monday scheduled
run (`github.event.schedule == '0 10 * * 1'`) **or** when the repo variable
`BEATS_CVE_TEST_EMAIL` is set.
Set that variable to your own address to dry-run the email path on a manual dispatch
from `main`, then unset it. A dispatch from another branch does not publish, so it
produces no report and no email. Without it, `workflow_dispatch` runs build + scan + artifact upload but skips
email and the branch commit. The `full_report` dispatch input bypasses the baseline diff
and includes every current CVE.

### Reports branch convention

`cve-reports` (release) and `cve-reports-snapshot` (snapshot) are **orphan** branches
holding only `reports/*.json` and `reports/*.csv`. Scheduled runs write
`beats-cve-YYYY-MM-DD.json`; manual dispatches append `-run-N` to avoid same-day
collisions. `beats-cve-latest.json/csv` is overwritten every run and is the diff fallback
when no dated baseline exists. Dated files are immutable; only `*-latest.*` is overwritten.
Every commit to these branches includes `[skip ci]`.

## OpenSpec workflow

This repo uses [OpenSpec](https://github.com/openspec-dev/openspec) (the `openspec` CLI)
for spec-driven changes to CI/CD behavior. Specs live in `openspec/specs/<capability>/spec.md`,
in-flight changes in `openspec/changes/<name>/`, archived under `openspec/changes/archive/`.
Three capabilities — `daily-cve-scan`, `weekly-email-report`, `cve-reports-branch` —
document the CVE pipeline the workflows implement.

This repo requires the OpenSpec CLI **2.0.0 or later**. The `openspec-*` skills drive the
workflow. OpenSpec installs them globally on each machine (for Claude Code, in
`~/.claude/skills/`), and this repo does not contain them. Use these rather than
hand-editing OpenSpec files when working on a change. Before any OpenSpec work, run
`openspec --version`. If the command is missing, the version is below 2.0.0, or the
`openspec-*` skills are not available, stop and tell the user to upgrade
(`npm install -g @fission-ai/openspec@latest`, then `openspec update` in this repo).
