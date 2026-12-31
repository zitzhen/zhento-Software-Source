# Contributing to zhento-Software-Source

Thanks for your interest in improving this project. This repository is the source
of truth for the apt repository published at
`https://apt.zhento.zitzhen.cn`. It lists upstream GitHub projects in
`Software.list`; a manually triggered GitHub Actions workflow builds `amd64`
(and opt-in `arm64`) `.deb` packages from them, signs the apt indexes, and syncs
everything to Cloudflare R2.

Contributions are welcome: adding packages, improving the build/publish scripts,
fixing documentation, and reporting issues are all useful. This guide explains
the conventions you need to follow.

## Ways to contribute

- **Add a package** by appending an upstream repository URL to `Software.list`.
- **Improve tooling** in `scripts/` or the workflow in `.github/workflows/`.
- **Improve documentation** in `README.md` or this guide.
- **Report bugs or request packages** by opening an issue with the upstream URL
  and, for bugs, the relevant logs and your environment details.

## Development setup

The scripts target a Debian/Ubuntu environment (the workflow runs on
`ubuntu-latest`), so use a compatible machine or container for local checks.
Install the needed tools:

```bash
sudo apt-get update
sudo apt-get install -y git devscripts equivs dpkg-dev gnupg apt-utils
```

Enable the versioned Git hooks after cloning. Every commit must carry a
`Signed-off-by` trailer (Developer Certificate of Origin); the hooks add and
verify it automatically:

```bash
git config core.hooksPath .githooks
```

Make sure `user.name` and `user.email` are configured, since the hooks use them
for the sign-off:

```bash
git config user.name "Your Name"
git config user.email "you@example.com"
```

If you do not use the hooks, you can sign commits manually with `git commit -s`.
Commits without a valid sign-off are rejected by the `commit-msg` hook.

## Adding a package

1. Create a branch for your change.
2. Append one `https://github.com/<owner>/<repo>` URL to `Software.list`.
3. Validate the manifest locally (see below).
4. Commit with a DCO sign-off and open a pull request describing the package.

`Software.list` rules, enforced by `scripts/parse-software-list.sh`:

- One HTTPS GitHub repository URL per line, e.g.
  `https://github.com/zitzhen/patchsplit`.
- An optional trailing `.git` or `/` is accepted and normalized.
- An entry may carry a `#` fragment that pins what is built, instead of following
  the upstream default branch:
  - `#tag=v1.5.1` — build that exact tag. Fails the build if the tag does not
    exist upstream, rather than silently falling back.
  - `#latest-tag` — build the newest stable tag, resolved at build time. Tags
    that mark themselves as prereleases (`alpha`, `beta`, `rc`, `pre`, `preview`,
    `dev`, `devel`, `snapshot`, `canary`, `nightly`) are skipped; pin an explicit
    `#tag=` if a prerelease is genuinely wanted. Fails if the repository has no
    tags at all.
  - `#branch=dev` — build that exact branch.
  - No fragment builds the upstream default branch, which is the previous
    behaviour.
- The commit that was actually packaged is recorded as `source` in the build log
  under `/log/`, so a `.deb` can always be traced back to one upstream commit
  even when the entry tracks a moving branch or `latest-tag`.
- An optional `arm64=true` or `arm64=false` flag after whitespace controls
  whether the repository is also built on `arm64` (omitting it defaults to
  `false`).
- Blank lines and lines starting with `#` are ignored; an inline `#` preceded by
  whitespace starts a comment, while a `#` attached to the URL is the fragment.
- Duplicate URLs are ignored (a warning is printed). The same URL listed with
  conflicting fragments or `arm64` settings is an error.
- The list must contain at least one entry.
- The upstream repository **must** contain a `debian/` directory with valid
  Debian packaging metadata, and the build must produce an `amd64` (and, when
  `arm64=true`, `arm64`) `.deb`. Check this on the upstream repository before
  submitting a PR.
- Preserve the license header and maintainer block at the top of the file.

Packages are not published by a pull request alone. After a change is merged, a
maintainer runs the **Publish apt repository to R2** workflow manually from the
Actions tab.

## Local validation

Validate the manifest and, when changing the build pipeline, try a local build:

```bash
./scripts/parse-software-list.sh Software.list
./scripts/build-deb.sh https://github.com/zitzhen/patchsplit /tmp/debs
```

The parse script prints the JSON manifest and fails on invalid or empty input.
The build script clones the upstream repo, installs its build dependencies with
`mk-build-deps` (which requires `sudo`), and runs `dpkg-buildpackage -b -us -uc`;
it fails if no `.deb` matching the target architecture (or `all`) is produced.

Check shell syntax for any script you modify:

```bash
bash -n scripts/*.sh .githooks/*
```

Scripts that install an `EXIT` trap must not let the trap's own status leak into
the script's exit code: a trap that ends on a failing test (for example
`[[ -n "$dir" ]] && rm -rf "$dir"`) replaces the status the script was reporting,
so a successful run can exit 1. End cleanup traps with `return 0`, and cover both
the success and the failure path:

```bash
./scripts/test-build-deb-exit-status.sh
```

To test publishing metadata end to end you need a signing key available to GPG;
`scripts/publish-repo.sh` expects an artifacts directory, an output directory,
and a key ID. Do not export or commit the repository's private signing key.

`scripts/publish-repo.sh` calls `scripts/generate-index.sh` at the end, which
walks the staged tree and writes one `index.html` per directory. It only needs
Bash and the ordinary coreutils (`find`, `sort`, `date`), so you can exercise it
against any directory without packaging anything:

```bash
scripts/generate-index.sh /path/to/staged/repo
```

Those pages follow the reader's system colour scheme. All colours live in custom
properties on `:root`, and `@media (prefers-color-scheme: dark)` restates the
palette; no colour is written straight into a rule block, because a literal there
would be frozen into one scheme and lose its contrast on the other. Keep new
colours as `var(--name)` references and add the dark value alongside the light
one. `script-checks.yml` asserts this shape, so a hard-coded colour fails CI.

If you change how the published tree is synced, keep the `index.html` files on a
separate `aws s3 sync` pass: they must be uploaded with an explicit `text/html`
content type, otherwise R2 serves them as `application/octet-stream` and the
browser downloads them instead of rendering the listing. For the same reason the
build logs (`log/**`) are excluded from the general pass and uploaded separately
as `text/plain`.

Build logs are optional but expected in CI. `scripts/build-deb.sh` accepts a
third argument, a log path, and mirrors the whole build into it; an optional
fourth argument pins the ref to build (`latest-tag`, `tag=<name>` or
`branch=<name>`), and an optional fifth argument sets the target architecture
(defaulting to the host architecture):

```bash
./scripts/build-deb.sh https://github.com/zitzhen/patchsplit /tmp/debs /tmp/logs/patchsplit.log
./scripts/build-deb.sh https://github.com/zitzhen/patchsplit /tmp/debs /tmp/logs/patchsplit.log tag=v1.5.1 amd64
```

The publish workflow collects those logs with `scripts/collect-logs.sh` into a
per-run directory, so they are published at
`https://apt.zhento.zitzhen.cn/log/<date>-<run-id>/<owner>-<repo>-<arch>.log`. The
directory name comes from `scripts/log-run-dir.sh`, and each run keeps its own
copy rather than overwriting the previous one. That step runs even when a build
fails, which is why the log is worth writing: it is the artifact that explains a
broken package after the Actions run has expired.

Treat logs as public content: never echo secrets, tokens, or credentials into a
build.

`scripts/stage-log-index.sh` rebuilds the `/log/` listing from every run
directory present in the bucket, so older runs stay browsable after a new publish
adds another one. The sync never passes `--delete`, so pruning old runs is a
manual decision.

The whole log layout has its own test suite:

```bash
./scripts/test-build-logs.sh
```

The same logs are mirrored into `zitzhen/ZSS-build-History` by the
`publish-log-repo` job: `scripts/stage-log-repo.sh` adds the run directory,
`scripts/render-log-readme.sh` rebuilds that repository's README index, and
`scripts/publish-log-release.sh` publishes a release named after the run with the
log files and the run's `.deb` packages as assets. Commits are attributed to
`zss-software[bot]` and pushed straight to `main`.

The packages are release assets only and are never committed to the log
repository: `publish-log-release.sh` takes the downloaded `package-*` artifacts
as an optional fifth argument and uploads the `.deb` files straight from that
directory, so no binary enters the git history. Do not "fix" this by copying the
packages into the checkout — the job fails on purpose if a `.deb` shows up there.

Authentication comes from a GitHub App, not a personal access token. The app id
and installation id are set in the workflow, and the private key is the `APP_KEY`
secret, read only by `scripts/github-app-token.sh`. The token it mints is masked
in the logs and never written to `.git/config`. Keep it that way: do not replace
this with a long-lived token, and do not commit a key or a token.

```bash
./scripts/test-log-release.sh
```

If you change a `run:` block in a workflow, exercise it locally before pushing.
GitHub substitutes `${{ ... }}` expressions and then hands the result to bash, so
an expression that looks like shell syntax can compile in the YAML and still fail
at run time — a `${matrix.url#...}` written inline once broke every build with
`bad substitution`. `scripts/test-workflow-build-step.sh` extracts the build step
from the workflow and runs it under bash for a given matrix URL and its manifest
ref (empty for the default branch):

```bash
./scripts/test-workflow-build-step.sh .github/workflows/publish-apt.yml \
  https://github.com/zitzhen/patchsplit "" amd64
./scripts/test-workflow-build-step.sh .github/workflows/publish-apt.yml \
  https://github.com/zitzhen/patchsplit tag=v1.5.1 arm64
```

The **Script checks** workflow runs that for every expanded `Software.list`
entry, along with `bash -n` over every script and every workflow `run:` block,
the test suites above, `scripts/test-upstream-ref.sh` and
`scripts/test-multi-arch.sh`, and a check that the workflows only reference real
`github.*` context fields. A mistake here therefore fails the pull request
instead of the next publish.

The publish workflow also takes an optional `repositories` input: a
comma-separated list of repository URLs that limits the run to those packages.
Every URL must already be in `Software.list` — `scripts/select-software.sh` fails
the run otherwise, and nothing is built. Leaving the input empty builds the whole
manifest. The publish job re-indexes the packages already in the bucket alongside
the ones just built (`scripts/merge-artifacts.sh`), so a filtered run never drops
another package from the apt index. Validate a filter locally before triggering a
run:

```bash
# Every listed entry (the empty input)
./scripts/select-software.sh Software.list

# A subset; mixed or full-width separators are accepted and normalized
./scripts/select-software.sh Software.list \
  "https://github.com/zitzhen/patchsplit, https://github.com/zitzhen/calamares-settings-zhento"

# Unlisted URLs fail on purpose
./scripts/select-software.sh Software.list https://github.com/not/listed
```

The filter and the artifact merge have their own test suite, which also asserts
the workflow wiring (the `repositories` input reaching `select-software.sh`
through the environment rather than being spliced into the script):

```bash
./scripts/test-repository-filter.sh
```

## Commit and pull request guidelines

- Keep each pull request focused on one logical change.
- Explain **why** the change is needed, reference any related issue, and note how
  you validated it (which commands you ran).
- All commits must include the DCO `Signed-off-by` trailer.
- Only edit source files: `dists/`, `pool/`, `Packages`, `Release`, `InRelease`,
  and similar metadata are generated by the workflow and must not be committed.
- Do not modify the GPG key ID or repository URL defaults without discussing the
  change first; clients rely on the published fingerprint `3B310141DFDBDE77A802C0627DFBD414F81DC0BB`.
- Never include secrets in code, logs, or pull requests. R2 credentials, the GPG
  private key, and its passphrase belong exclusively in the repository's GitHub
  Actions secrets.

## Review and merge

A maintainer reviews pull requests for correctness of the package metadata,
compliance with the manifest rules, and clean build results. Once approved and
merged, publishing happens through the manually triggered workflow described in
`README.md`.

## License

This project is licensed under `AGPL-3.0-only` (see the SPDX header in
`Software.list`). By contributing, you agree that your contributions are
licensed under the same terms, and that you have the right to submit them.
