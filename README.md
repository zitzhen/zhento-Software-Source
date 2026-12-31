# zhento-Software-Source

Debian/Ubuntu apt repository hosted on Cloudflare R2 and served at
`https://apt.zhento.zitzhen.cn`.

This repository is the source of truth for that apt repository. `Software.list`
at the root lists upstream GitHub projects. A manually triggered GitHub Actions
workflow clones every listed project, builds `amd64` (and opt-in `arm64`) `.deb`
packages from its `debian/` directory, generates the apt indexes, signs them
with a dedicated GPG key, and syncs the result to the R2 bucket behind
`apt.zhento.zitzhen.cn`.

## Migration notice

The repository URL changed from `https://apt.zitzhen.cn` to
`https://apt.zhento.zitzhen.cn`.

- `https://apt.zitzhen.cn` will be **retired**; update your apt sources before
  it goes away.
- There is **no 301 redirect**. The old hostname keeps serving only until it is
  retired, so a `sources.list` entry pointing at `apt.zitzhen.cn` will simply
  start failing instead of being forwarded.
- The `apt.zitzhen.cn` hostname will be handed over to
  [ZGS](https://github.com/zitzhen/zgs).

## How it works

1. `scripts/parse-software-list.sh` reads `Software.list`, validates and de-duplicates entries, and `scripts/expand-build-matrix.sh` expands each entry into `amd64` (`ubuntu-latest`) and, when `arm64=true`, `arm64` (`ubuntu-26.04-arm`) build jobs.
2. `scripts/build-deb.sh` clones each upstream repository, installs its build dependencies with `mk-build-deps`, and runs `dpkg-buildpackage -b -us -uc`. An entry may pin what is built with a `#` fragment (`#tag=`, `#latest-tag`, `#branch=`); without one the upstream default branch is built. See [Pinning an upstream ref](#pinning-an-upstream-ref).
3. `scripts/publish-repo.sh` assembles `pool/main/...`, generates per-architecture `Packages` and `Packages.gz`, `Release`, `InRelease`, and `Release.gpg`, then exports the public key.
4. `scripts/collect-logs.sh` stages each package's build log into `/log/<date>-<run-id>/`, and `scripts/stage-log-index.sh` rebuilds the `/log/` listing from every run directory already in the bucket.
5. `scripts/generate-index.sh` writes a browsable, scheme-aware `index.html` into the repository root and every subdirectory.
6. The AWS CLI syncs the published tree to Cloudflare R2. Existing bucket objects are never deleted by the workflow.

The published layout uses suite `stable`, component `main`, and architectures `amd64` (and `arm64` for entries marked `arm64=true`):

```text
index.html
dists/stable/InRelease
dists/stable/Release
dists/stable/Release.gpg
dists/stable/main/binary-amd64/Packages
dists/stable/main/binary-amd64/Packages.gz
dists/stable/main/binary-arm64/Packages
dists/stable/main/binary-arm64/Packages.gz
pool/main/<p>/<package>/<package>_<version>_<arch>.deb
log/<date>-<run-id>/<owner>-<repo>-<arch>.log
apt-key.asc
apt-key.gpg
```

## Build logs

Every publish run archives the build log of each package into its own directory,
so past runs are kept instead of being overwritten:

```text
https://apt.zhento.zitzhen.cn/log/                                  # every run
https://apt.zhento.zitzhen.cn/log/2026-12-01-46640252167/           # one run
https://apt.zhento.zitzhen.cn/log/2026-12-01-46640252167/zitzhen-patchsplit-amd64.log
```

- The run directory is `<date>-<run-id>`: the current UTC date plus the numeric
  run id, produced by `scripts/log-run-dir.sh`. The date is read from the clock
  inside the script rather than passed in from the workflow, because a timestamp
  taken from an unknown `github` context field is silently substituted with an
  empty string.
- Inside a run directory the file name is `<owner>-<repo>-<arch>.log`, derived
  from the `Software.list` URL and target architecture
  (`https://github.com/zitzhen/patchsplit` -> `zitzhen-patchsplit-amd64.log` /
  `zitzhen-patchsplit-arm64.log`).
- Each log starts with the upstream URL, the requested ref, start time, runner
  and the workflow commit, and ends with the commit that was actually packaged
  (`source`), the finish time and the build's exit status, so a failed build is
  diagnosable without opening the Actions run. The `run` line links straight
  back to the workflow run that produced it.
- The log is uploaded even when the build failed (`if: always()`), which is when
  it matters most.
- Nothing is deleted from `/log/`: the sync runs without `--delete`, so
  archiving a new run never removes an old one.
- Logs are public and served with `Cache-Control: no-cache`. Never let a build
  print secrets (tokens, credentials) into them.

### Mirror in the log repository

Every publish also mirrors the same logs into
[zitzhen/ZSS-build-History](https://github.com/zitzhen/ZSS-build-History), which
uses the same `<date>-<run-id>/<owner>-<repo>-<arch>.log` layout:

- The README there is regenerated on every publish and carries an index of all
  archived runs, newest first, linking each run's directory and release.
- A release named after the run is created with the run's log files **and the
  `.deb` packages this run built** attached as assets, so a run can be
  downloaded without cloning. The packages are release assets only: they are
  never committed, which keeps the git history free of binaries. Each release
  starts as a draft, receives its assets, and is published last, because the
  repository has immutable releases enabled and GitHub rejects asset uploads to
  an already published release.
- Only the packages built by the run itself are attached, matching how the logs
  are archived. A run whose builds all failed still produces a release, just
  with logs and no `.deb`.
- Commits are made on `main` as `zss-software[bot]`.
- Authentication uses a GitHub App installation token minted by
  `scripts/github-app-token.sh` from the `APP_KEY` secret, so no long-lived
  personal token is involved. The job runs alongside the R2 publication, so a
  failure there never blocks an apt release.

## Browsing the repository

`https://apt.zhento.zitzhen.cn` can be opened in a browser: the root and every
subdirectory (`pool/`, `dists/stable/`, ...) carry a generated `index.html` that
lists files and folders with sizes and modification times, like an Apache
directory listing. The indexes are uploaded with an explicit `text/html` content
type and a short `max-age`, so browsers render them instead of downloading them.
They also follow the reader's system colour scheme: a machine set to a dark
scheme gets a dark listing, and the light palette is unchanged.

Generate them locally against any staged tree:

```bash
scripts/generate-index.sh /path/to/staged/repo
```

## Using the repository

```bash
curl -fsSL https://apt.zhento.zitzhen.cn/apt-key.asc \
  | sudo gpg --dearmor -o /usr/share/keyrings/zhento-apt.gpg

echo "deb [signed-by=/usr/share/keyrings/zhento-apt.gpg] https://apt.zhento.zitzhen.cn stable main" \
  | sudo tee /etc/apt/sources.list.d/zhento.list

sudo apt update
```

> The repository publishes packages for `amd64` (and `arm64` for entries marked
> `arm64=true` in `Software.list`) under the `stable` suite and `main` component.

Existing installations still pointing at `https://apt.zitzhen.cn` should replace
that hostname with `https://apt.zhento.zitzhen.cn` in
`/etc/apt/sources.list.d/zhento.list` (or wherever the entry lives) and run
`sudo apt update` again. There is no redirect, so nothing is forwarded
automatically.

The repository signing key fingerprint is `3B310141DFDBDE77A802C0627DFBD414F81DC0BB`.

## Building only selected repositories

The **Publish apt repository to R2** workflow has an optional `repositories`
input, so a maintainer can rebuild one or a few packages instead of the whole
manifest. Leave it empty to build every entry.

The input is a comma-separated list of repository URLs on a single line:

```text
https://github.com/zitzhen/patchsplit,https://github.com/zitzhen/calamares-settings-zhento
```

Rules enforced by `scripts/select-software.sh`:

- Surrounding spaces are ignored, a trailing `.git` or `/` is normalized, and the
  full-width comma `，` and the ideographic comma `、` are accepted, because the
  field is typed by hand;
- Every URL **must already be listed** in `Software.list`. A URL that is missing
  from the manifest (or is not a GitHub repository URL at all) fails the
  `prepare` job, so **no package is built** by that run;
- The matrix follows the manifest order, and repeated URLs are selected once.

Publishing is unaffected by the filter: the `publish` job downloads the
previously published `.deb` files from the bucket and re-indexes them together
with the packages just built, keeping only the newest version of each package and
always preferring the freshly built one. A filtered run therefore never removes
another package from the apt index. See `scripts/merge-artifacts.sh`.

## Adding a package

1. Append a `https://github.com/<owner>/<repo>` URL to `Software.list`.
2. Make sure the upstream repository contains a `debian/` directory.
3. Run the **Publish apt repository to R2** workflow manually from the Actions tab.

Manifest rules (enforced by `scripts/parse-software-list.sh`):

- One HTTPS GitHub repository URL per line, e.g.
  `https://github.com/zitzhen/patchsplit`;
- A trailing `.git` or `/` is accepted and normalized;
- An optional `#` fragment pins what is built instead of following the default
  branch: `#tag=v1.5.1`, `#latest-tag` or `#branch=dev` (see
  [Pinning an upstream ref](#pinning-an-upstream-ref));
- An optional `arm64=true` / `arm64=false` flag after whitespace controls
  whether the repository is also built on `arm64` (default `false`);
- Blank lines and lines starting with `#` are ignored; an inline `#` preceded by
  whitespace starts a comment, while a `#` attached to the URL is the fragment;
- Duplicate URLs are ignored (a warning is printed); the same URL with
  conflicting fragments or `arm64` flags is an error;
- The upstream repository **must** contain a valid `debian/` directory and
  produce an `amd64` (and, when `arm64=true`, `arm64`) `.deb`.

## Pinning an upstream ref

By default an entry follows the upstream default branch, which means a new
upstream commit — even one that does not bump `debian/changelog` — changes the
published package on the next run. To build something fixed instead, append a
fragment to the URL in `Software.list`:

```
https://github.com/zitzhen/patchsplit#tag=v1.5.1     # that exact tag
https://github.com/zitzhen/GitTune#latest-tag        # the newest stable tag
https://github.com/zitzhen/kzhento-installer-prompt#branch=dev
https://github.com/win12-online/win12-desktop        # default branch, as before
```

Notes:

- `#tag=` and `#branch=` fail the build if the ref does not exist upstream;
  nothing falls back to the default branch, so a typo cannot quietly publish the
  wrong thing.
- `#latest-tag` is resolved when the build starts, so the package tracks upstream
  releases without editing the manifest. Prerelease tags (`alpha`, `beta`, `rc`,
  `pre`, `preview`, `dev`, `devel`, `snapshot`, `canary`, `nightly`) are skipped
  so a release candidate is never shipped as the stable package; pin `#tag=` to
  publish one deliberately. A repository with no tags at all fails the build.
- The resolved commit is recorded as `source` in the build log under `/log/`, so
  a `.deb` can be traced back to the exact upstream commit even when the entry
  tracks a moving ref.

## Repository configuration

Add the following secrets and variables under **Settings -> Secrets and variables -> Actions**.

### Secrets

| Name | Description |
| --- | --- |
| `R2_ACCOUNT_ID` | Cloudflare account ID used to derive the S3 endpoint. |
| `R2_ACCESS_KEY_ID` | Access Key ID of the R2 API token. |
| `R2_SECRET_ACCESS_KEY` | Secret Access Key of the R2 API token. |
| `R2_BUCKET` | Name of the bucket bound to `apt.zhento.zitzhen.cn`. |
| `APT_GPG_PRIVATE_KEY` | ASCII-armored private key `3B310141DFDBDE77A802C0627DFBD414F81DC0BB`, from `gpg --armor --export-secret-keys 3B310141DFDBDE77A802C0627DFBD414F81DC0BB`. |
| `APT_GPG_PASSPHRASE` | Passphrase for the private key; leave empty if the key has no passphrase. |
| `APP_KEY` | Private key of the GitHub App (`6025852`, installation `188263074`) used to push the build logs into `zitzhen/ZSS-build-History` and publish its releases. |

### Variables

| Name | Description |
| --- | --- |
| `APT_GPG_KEY_ID` | Signing key fingerprint, `3B310141DFDBDE77A802C0627DFBD414F81DC0BB`. |
| `APT_REPO_URL` | Public repository URL, `https://apt.zhento.zitzhen.cn`, used in workflow logs. |

The S3 endpoint is derived as `https://${R2_ACCOUNT_ID}.r2.cloudflarestorage.com`.

## Local development

```bash
./scripts/parse-software-list.sh Software.list
./scripts/build-deb.sh https://github.com/zitzhen/patchsplit /tmp/debs
```

The test suites that the **Script checks** workflow runs on every push:

```bash
./scripts/test-build-deb-exit-status.sh   # build-deb exit statuses and logs
./scripts/test-build-logs.sh              # log naming, staging and /log/ index
./scripts/test-log-release.sh             # log repository mirror and releases
./scripts/test-repository-filter.sh       # the repositories input and merge
./scripts/test-upstream-ref.sh            # #tag=/#latest-tag/#branch= pins
./scripts/test-multi-arch.sh              # arm64=true flag, matrix expansion and multi-arch indexing
```

Local builds need `git`, `devscripts`, `equivs`, `dpkg-dev`, and `sudo` for installing build dependencies.

## DCO and Git hooks

Every commit must carry a `Signed-off-by` trailer. The versioned hooks in
`.githooks/` add and verify it. After cloning, enable them locally:

```bash
git config core.hooksPath .githooks
```

The hooks use the local `user.name` and `user.email` Git configuration.

## License

AGPL-3.0-only. See the license header in `Software.list`.
