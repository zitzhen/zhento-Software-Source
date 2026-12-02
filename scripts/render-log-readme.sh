#!/usr/bin/env bash
# Rebuild the README index of the log repository.
#
# The repository is browsed as plain directories, so the README is the only index
# a reader sees. It is regenerated from the run directories actually present, so
# adding a new run never drops an older one from the list.
set -euo pipefail

if [[ $# -ne 2 ]]; then
  echo "Usage: render-log-readme.sh <log-repo-root> <repository-slug>" >&2
  echo "  repository-slug  e.g. zitzhen/ZSS-build-History" >&2
  exit 1
fi

repo_root="$1"
slug="$2"

# The source repository and the public apt URL are named in the generated README,
# so they come from the caller instead of being hard-coded here: the same script
# serves any repository that mirrors its logs.
SOURCE_REPO="${SOURCE_REPO:-zitzhen/zhento-Software-Source}"
APT_REPO_URL="${APT_REPO_URL:-https://apt.zhento.zitzhen.cn}"

if [[ ! -d "$repo_root/.git" ]]; then
  echo "Error: $repo_root is not a git clone" >&2
  exit 1
fi

readme="$repo_root/README.md"
base_url="https://github.com/$slug"

# Collect the run directories (the <date>-<run-id> shape only), newest first.
mapfile -t run_dirs < <(
  find "$repo_root" -mindepth 1 -maxdepth 1 -type d \
    -regextype posix-extended -regex '.*/[0-9]{4}-[0-9]{2}-[0-9]{2}-[0-9]+' \
    -printf '%f\n' 2>/dev/null | sort -r
)

{
  printf '# zhento-Software-Source build logs\n\n'
  printf 'Build logs of every publish run of\n'
  printf '[zhento-Software-Source](https://github.com/%s), the apt repository\n' "$SOURCE_REPO"
  printf 'published at <%s>.\n\n' "$APT_REPO_URL"
  printf 'Each directory is one publish run, named `<date>-<run-id>` in UTC, and\n'
  printf 'contains one `<owner>-<repo>.log` per package built in that run. Nothing\n'
  printf 'is deleted, so older runs stay available.\n\n'
  printf 'The `.deb` packages built by a run are attached to that run'"'"'s release,\n'
  printf 'not committed here: the git history holds text only, and a package can\n'
  printf 'still be downloaded from the release without cloning.\n\n'
  printf 'The same logs are also served over HTTPS under the apt repository at\n'
  printf '<%s/log/>.\n\n' "$APT_REPO_URL"
  printf '## Run index\n\n'

  if (( ${#run_dirs[@]} == 0 )); then
    printf '_No publish runs have been archived yet._\n'
  else
    printf '| Run | Date (UTC) | Packages | Release |\n'
    printf '| --- | --- | ---: | --- |\n'
    for run_dir in "${run_dirs[@]}"; do
      run_date="${run_dir:0:10}"
      # Count the log files in this run, tolerating a run directory with none.
      count="$(find "$repo_root/$run_dir" -maxdepth 1 -type f -name '*.log' 2>/dev/null | wc -l)"
      count="${count//[[:space:]]/}"
      printf '| [`%s/`](%s) | %s | %s | [release](%s/releases/tag/%s) |\n' \
        "$run_dir" "$base_url/tree/main/$run_dir" \
        "$run_date" "$count" "$base_url" "$run_dir"
    done
    printf '\nEach release named after a run carries that run'"'"'s log files and the\n'
    printf '`.deb` packages it built as release assets, so a run can be downloaded\n'
    printf 'without cloning.\n'
  fi
} >"$readme"

echo "Wrote README index covering ${#run_dirs[@]} run(s)" >&2
