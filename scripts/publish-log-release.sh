#!/usr/bin/env bash
# Create the GitHub release for one archived build-log run, with that run's log
# files and the binary packages it built attached as release assets.
#
# The .deb files are release assets only: they are never staged into the log
# repository's git tree. The repository is a browsable archive of logs, and a
# binary next to a build log would be committed to history forever, whereas a
# release asset can be downloaded without cloning and does not enlarge the
# repository.
#
# The release is created as a DRAFT, the assets are uploaded, and only then is it
# published. The log repository has immutable releases enabled, and GitHub rejects
# asset uploads to a release that has already been published (HTTP 422, "Cannot
# upload assets to an immutable release"), so uploading before publishing is the
# only order that works.
#
# Because a published release cannot be modified, re-running is handled by
# deleting a draft left over from a previous attempt or by providing a separate
# repository-level guarantee: an already published release is detected and left
# alone rather than patched.
set -euo pipefail

if [[ $# -lt 4 || $# -gt 5 ]]; then
  echo "Usage: publish-log-release.sh <log-repo> <run-dir> <checkout> <token> [debs-dir]" >&2
  echo "  log-repo  owner/name of the log repository" >&2
  echo "  run-dir   the archived run directory, e.g. 2026-12-01-46640252167" >&2
  echo "  checkout  path to the checked-out log repository holding run-dir" >&2
  echo "  token     GitHub App installation token" >&2
  echo "  debs-dir  optional; every *.deb in it is attached as a release asset" >&2
  echo "            and is NOT added to the git tree" >&2
  exit 1
fi

repo="$1"
run_dir="$2"
checkout="$3"
token="$4"
debs_dir="${5:-}"

if [[ ! "$repo" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]]; then
  echo "Error: invalid repository slug: $repo" >&2
  exit 1
fi
if [[ ! "$run_dir" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}-[0-9]+$ ]]; then
  echo "Error: invalid run directory: $run_dir" >&2
  exit 1
fi
if [[ -z "$token" ]]; then
  echo "Error: empty token" >&2
  exit 1
fi

# The checkout is passed in explicitly. Deriving it from this script's own
# location resolves to the source repository in CI, not to the log repository
# clone, so the run directory is never found and no release is made.
if [[ ! -d "$checkout" ]]; then
  echo "Error: log repository checkout not found: $checkout" >&2
  exit 1
fi

run_path="$checkout/$run_dir"

if [[ ! -d "$run_path" ]]; then
  echo "Error: run directory not found: $run_path" >&2
  exit 1
fi

# An explicit but missing directory is a caller mistake, not an empty set: fail
# before creating a release that silently lacks the packages it promised. An
# omitted argument is fine, which keeps the script usable for logs alone.
if [[ -n "$debs_dir" && ! -d "$debs_dir" ]]; then
  echo "Error: package directory not found: $debs_dir" >&2
  exit 1
fi

tmp_dir="$(mktemp -d)"
trap 'rm -rf "$tmp_dir"' EXIT

api="https://api.github.com/repos/$repo"
tag="$run_dir"
title="Build logs and packages $run_dir"
run_id="${run_dir##*-}"

# The asset list is advertised in the body so a reader knows the release carries
# more than the log files committed to the directory above it.
deb_names=""
if [[ -n "$debs_dir" ]]; then
  shopt -s nullglob
  deb_paths=("$debs_dir"/*.deb)
  shopt -u nullglob
  for deb in "${deb_paths[@]}"; do
    deb_names+="- \`$(basename -- "$deb")\`"$'\n'
  done
fi

# The workflow's home and the public URL are what a reader needs in order to
# follow a log back to its run, so they are configurable rather than hard-coded:
# the same script publishes logs for any repository that mirrors them.
source_repo="${SOURCE_REPO:-zitzhen/zhento-Software-Source}"
apt_repo_url="${APT_REPO_URL:-https://apt.zhento.zitzhen.cn}"

body="Build logs and binary packages of the zhento-Software-Source publish run archived in \`$run_dir/\`.

- Build run: https://github.com/$source_repo/actions/runs/$run_id
- Browsable copy: $apt_repo_url/log/$run_dir/"

if [[ -n "$deb_names" ]]; then
  body+="

## Packages

The \`amd64\` \`.deb\` files built by this run are attached to this release and are
**not** committed to the repository:

$deb_names"
fi

# The boolean fields must be real JSON booleans; "False" as a string is rejected.
# Created as a draft so the assets can be attached before publication; see the
# note at the top of this script.
create_payload="$(TAG="$tag" TITLE="$title" BODY="$body" python3 -c '
import json, os
print(json.dumps({
    "tag_name": os.environ["TAG"],
    "name": os.environ["TITLE"],
    "body": os.environ["BODY"],
    "draft": True,
    "prerelease": False,
    "generate_release_notes": False,
}))
')"

auth=(-H "Authorization: Bearer $token" -H 'Accept: application/vnd.github+json')

# Look for an existing release for this run. A published immutable release can no
# longer be changed, so it is treated as already done; only a draft is reused.
existing="$(curl -fsS "${auth[@]}" "$api/releases/tags/$tag" 2>/dev/null || true)"

release_id=""
if [[ -n "$existing" ]]; then
  read -r existing_id existing_draft <<<"$(printf '%s' "$existing" | python3 -c '
import json, sys
release = json.load(sys.stdin)
print(release.get("id", ""), "true" if release.get("draft") else "false")
')"

  if [[ -n "$existing_id" && "$existing_draft" == "true" ]]; then
    echo "Reusing the draft release $tag (id $existing_id)" >&2
    release_id="$existing_id"
  elif [[ -n "$existing_id" ]]; then
    echo "Release $tag is already published; leaving it untouched" >&2
    exit 0
  fi
fi

if [[ -z "$release_id" ]]; then
  echo "Creating draft release $tag" >&2
  release_id="$(curl -fsS -X POST "${auth[@]}" \
    -H 'Content-Type: application/json' --data "$create_payload" "$api/releases" \
    | python3 -c 'import json,sys; print(json.load(sys.stdin).get("id",""))')"
fi

if [[ -z "$release_id" ]]; then
  echo "Error: could not create or find the release for $tag" >&2
  exit 1
fi

shopt -s nullglob
log_assets=("$run_path"/*.log)
shopt -u nullglob

if (( ${#log_assets[@]} == 0 )); then
  echo "Warning: no .log files in $run_path; the release will carry no logs" >&2
fi

# Every asset is uploaded with a content type matching its extension, because
# GitHub serves an asset back with the type recorded at upload time: a .deb sent
# as text/plain would download as a text file instead of a package.
upload_asset() {
  local path="$1" name="$2" content_type="$3"

  if [[ -n "${asset_ids[$name]:-}" ]]; then
    echo "Replacing the existing asset $name" >&2
    curl -fsS -X DELETE "${auth[@]}" \
      "https://api.github.com/repos/$repo/releases/assets/${asset_ids[$name]}" >/dev/null
  fi

  # The name goes into a query string, so it must be percent-encoded: a Debian
  # version may contain '+', which a query string would otherwise decode as a
  # space and turn app_1.0+git_amd64.deb into a differently named asset.
  local encoded
  encoded="$(NAME="$name" python3 -c 'import os, urllib.parse; print(urllib.parse.quote(os.environ["NAME"], safe=""))')"

  curl -fsS -X POST -H "Authorization: Bearer $token" \
    -H 'Accept: application/vnd.github+json' \
    -H "Content-Type: $content_type" \
    --data-binary "@$path" \
    "https://uploads.github.com/repos/$repo/releases/$release_id/assets?name=$encoded" >/dev/null
  uploaded=$((uploaded + 1))
  echo "Uploaded $name" >&2
}

# Upload while still a draft: the repository has immutable releases enabled, so
# assets cannot be added once the release is published. Existing assets are
# replaced, which keeps a retried run from duplicating them.
declare -A asset_ids=()
while IFS=$'\t' read -r asset_name asset_id; do
  [[ -n "$asset_name" ]] && asset_ids["$asset_name"]="$asset_id"
done < <(
  curl -fsS "${auth[@]}" "$api/releases/$release_id/assets?per_page=100" \
    | python3 -c '
import json, sys
for asset in json.load(sys.stdin):
    print("%s\t%s" % (asset["name"], asset["id"]))
'
)

uploaded=0
for asset in "${log_assets[@]:-}"; do
  [[ -z "$asset" ]] && continue
  upload_asset "$asset" "$(basename -- "$asset")" 'text/plain; charset=utf-8'
done

# The packages come from a separate directory and are attached here rather than
# staged into the checkout, so nothing binary ever enters the git history.
if [[ -n "$debs_dir" ]]; then
  if (( ${#deb_paths[@]} == 0 )); then
    echo "Warning: no .deb files in $debs_dir; the release will carry no packages" >&2
  fi
  for deb in "${deb_paths[@]:-}"; do
    [[ -z "$deb" ]] && continue
    upload_asset "$deb" "$(basename -- "$deb")" 'application/vnd.debian.binary-package'
  done
fi

# Every asset is in place, so publish. This is the step that would be impossible
# to follow up on afterwards, since the release becomes immutable.
echo "Publishing release $tag" >&2
publish_body="$tmp_dir/publish.json"
publish_status="$(curl -sS -o "$publish_body" -w '%{http_code}' -X PATCH "${auth[@]}" \
  -H 'Content-Type: application/json' \
  --data '{"draft": false, "prerelease": false}' "$api/releases/$release_id")"

if [[ "$publish_status" != "2"* ]]; then
  # GitHub records the tag of an immutable release permanently: deleting that
  # release does not free the tag, and reusing it fails with
  # "tag_name was used by an immutable release". Report that instead of a bare
  # curl exit code, because the assets are already uploaded and the release is
  # otherwise complete.
  if grep -q 'immutable release' "$publish_body" 2>/dev/null; then
    echo "Error: the tag $tag was used by a previously deleted immutable release" >&2
    echo "       and GitHub will not reuse it. The draft release $release_id has" >&2
    echo "       all $uploaded asset(s) attached; pick a new tag for this run." >&2
    exit 1
  fi
  echo "Error: publishing the release failed with HTTP $publish_status" >&2
  cat "$publish_body" >&2 || true
  exit 1
fi

echo "Release $tag published with $uploaded asset(s)" >&2
