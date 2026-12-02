#!/usr/bin/env bash
# Build the index.html for /log/ itself, listing every run directory, including
# runs from previous publishes.
#
# publish-repo.sh generates its indexes from the staged tree, which only holds the
# current run. Now that each run is archived under its own directory, that index
# would hide every older run even though their files are still in the bucket, so
# the /log/ listing is rebuilt from the directory names that actually exist.
#
# Only the top-level index.html is emitted. generate-index.sh walks a tree
# recursively, so running it directly over a tree of empty <run-dir> directories
# also produced an "empty directory" index inside each one; syncing that tree
# overwrote the real per-run index.html that publish-repo.sh had generated, and
# every run directory listed as "This directory is empty" even though its log
# files were present.
set -euo pipefail

if [[ $# -lt 1 ]]; then
  echo "Usage: stage-log-index.sh <output-dir> [run-dir...]" >&2
  echo "  run-dir  directory names under log/, e.g. 2026-12-01-46640252167" >&2
  exit 1
fi

output_dir="$1"
shift

script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"

rm -rf "$output_dir"
mkdir -p "$output_dir"

# Build the listing in a scratch tree of empty directories, then keep only the
# index generated for its root.
#
# The scratch tree has a "log" level on purpose. This index is published at
# /log/, a subdirectory of the repository, so it needs a "Parent Directory" row
# and a "/log/" title like any other nested listing. generate-index.sh only emits
# the parent row for a non-empty relative path, so generating straight inside the
# scratch root produced a page that called itself "Index of /" and offered no way
# back up to the repository root.
scratch_dir="$(mktemp -d)"
trap 'rm -rf "$scratch_dir"' EXIT

scratch_log="$scratch_dir/log"
mkdir -p "$scratch_log"

valid_count=0
for run_dir in "$@"; do
  [[ -z "$run_dir" ]] && continue
  if [[ ! "$run_dir" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}-[0-9]+$ ]]; then
    echo "Warning: skipping unusable run directory name: $run_dir" >&2
    continue
  fi
  mkdir -p "$scratch_log/$run_dir"
  # The name starts with the run date; use it for the listing timestamp so an old
  # run does not appear to have been published just now.
  if [[ "$run_dir" =~ ^([0-9]{4})-([0-9]{2})-([0-9]{2})- ]]; then
    touch -d "${BASH_REMATCH[1]}-${BASH_REMATCH[2]}-${BASH_REMATCH[3]} 00:00:00 UTC" \
      "$scratch_log/$run_dir" 2>/dev/null || true
  fi
  valid_count=$((valid_count + 1))
done

if (( valid_count == 0 )); then
  echo "Warning: no usable run directories supplied; writing an empty /log/ index" >&2
fi

"$script_dir/generate-index.sh" "$scratch_dir" \
  "zhento-Software-Source · Build logs · Generated $(date -u '+%Y-%m-%d %H:%M UTC')" >/dev/null

cp "$scratch_log/index.html" "$output_dir/index.html"

echo "Generated the /log/ index covering $valid_count run director(ies)" >&2
