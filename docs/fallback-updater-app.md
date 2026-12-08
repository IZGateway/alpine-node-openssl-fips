# Fallback updater GitHub App

The `update-fallbacks` job in `.github/workflows/build.yml` raises the repository
variables `FALLBACK_VERSION_OPENSSL` and `FALLBACK_VERSION_BEATS` after a successful
release. The workflow's own `GITHUB_TOKEN` cannot write Actions variables, so the job
uses a short-lived token from a GitHub App. This page describes what an organization
admin must create for that job to work, and how to maintain it.

Until this setup exists, releases still build, publish, and report normally. Only the
`update-fallbacks` job fails, which marks the run as failed.

## What must exist

| Item | Where | Value |
|---|---|---|
| GitHub App | IZGateway organization | Repository permission **Variables: Read and write** only |
| App installation | IZGateway organization | Limited to the `alpine-node-openssl-fips` repository |
| Secret `VERSION_UPDATER_APP_CLIENT_ID` | This repository, Actions secrets | The App's Client ID |
| Secret `VERSION_UPDATER_APP_PRIVATE_KEY` | This repository, Actions secrets | Full contents of the App's private key `.pem` file |

No new variables are needed. No GitHub environment is used; both secrets are plain
repository secrets.

## Setup

You need to be an owner of the IZGateway organization for steps 1 to 3, and a
repository admin for step 4.

### 1. Create the App

1. Go to the IZGateway organization **Settings → Developer settings → GitHub Apps →
   New GitHub App**.
2. **GitHub App name**: any unique name, for example `izg-fallback-version-updater`.
3. **Homepage URL**: the URL of this repository. The field is required but not used.
4. **Webhook**: clear the **Active** checkbox.
5. **Repository permissions**: set **Variables** to **Read and write**. Leave every
   other permission at **No access**. GitHub adds **Metadata: Read-only** by itself;
   that is expected.
6. **Organization permissions** and **Account permissions**: leave all at
   **No access**.
7. **Where can this GitHub App be installed?**: select **Only on this account**.
8. Select **Create GitHub App**.

The permission list matters. The token action cannot narrow a token to a single
permission, so the token can do everything the App is allowed to do. Keep the App at
Variables only.

### 2. Generate a private key

1. On the App's **General** page, note the **Client ID** (it starts with `Iv`). Do not
   use the numeric **App ID**.
2. Under **Private keys**, select **Generate a private key**. The browser downloads a
   `.pem` file.

### 3. Install the App on this repository only

1. On the App's page, select **Install App**, then **Install** next to IZGateway.
2. Select **Only select repositories** and choose `alpine-node-openssl-fips`.
3. Select **Install**.

### 4. Add the repository secrets

In this repository, go to **Settings → Secrets and variables → Actions → Secrets →
New repository secret** and add:

- `VERSION_UPDATER_APP_CLIENT_ID`: the Client ID from step 2.
- `VERSION_UPDATER_APP_PRIVATE_KEY`: the full contents of the `.pem` file, including
  the `-----BEGIN` and `-----END` lines.

With the GitHub CLI:

```bash
gh secret set VERSION_UPDATER_APP_CLIENT_ID --repo IZGateway/alpine-node-openssl-fips
gh secret set VERSION_UPDATER_APP_PRIVATE_KEY --repo IZGateway/alpine-node-openssl-fips < path/to/key.pem
```

After the secrets are saved, delete the downloaded `.pem` file.

## Check that it works

The job runs only after a release publishes from `main`, and only when at least one
version came from upstream. On the next such run, open the `update-fallbacks` job:

- Success with a line such as `FALLBACK_VERSION_BEATS: updated '<old>' -> <new>`
  means a variable was raised.
- Success with `unchanged, stored <x> is not older than <y>` means the variables were
  already current. This is the normal result on most days.

If a release ran before the setup was complete, re-run only the failed
`update-fallbacks` job from that run. It does not rebuild or republish the image.

## Failures

Every failure in this job has the annotation title **Fallback update failed**. The
published image and the CVE report are not affected.

| Message | Cause | Fix |
|---|---|---|
| `Secret ... is not set as a repository secret` | One or both secrets are missing | Do step 4, then re-run the job |
| The `Mint fallback updater token` step fails | Wrong Client ID, wrong or deleted key, or the App is not installed on this repository | Check steps 2 and 3, then re-run the job |
| `Could not read the repository variables` | The App does not have the Variables permission, or the installation did not accept a permission change | Check step 1.5 and the installation's pending permission requests |
| `Could not write repository variable ...` | The App has Variables read but not write | Set Variables to **Read and write** and accept the change on the installation |
| `... holds '<value>', which is not a valid release version` | Someone put a value in the variable that is not a stable `X.Y.Z` version (OpenSSL must be `3.5.z`) | Correct the variable in repository settings. The job does not overwrite an invalid value |

## Key rotation

1. On the App's **General** page, generate a new private key.
2. Update the `VERSION_UPDATER_APP_PRIVATE_KEY` secret with the new `.pem` contents.
3. Re-run or wait for an `update-fallbacks` job and confirm it succeeds.
4. Delete the old key on the App's page, and delete the downloaded file.

The Client ID does not change when the key is rotated.

## What this App cannot do

The fallback variables are outage defaults. They do not decide what may replace
`:latest`; the downgrade guard in the `publish` job compares against the live images
in ECR and GHCR. A leaked token or a wrong edit to a fallback variable therefore cannot
cause or permit an image downgrade. The job only raises a variable and never lowers
one.
