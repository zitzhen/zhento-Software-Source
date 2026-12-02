#!/usr/bin/env bash
# Copy collected build logs into the staged repository tree so that they are
# published under /log/<run-dir>/ alongside the packages and get a browsable
# index. Each workflow run gets its own directory, so older runs are kept.
set -euo pipefail

if [[ $# -lt 2 || $# -gt 3 ]]; then
  echo "Usage: collect-logs.sh <logs-dir> <publish-root> [run-dir]" >&2
  echo "  run-dir  per-run directory under log/, e.g. 2026-12-01-46640252167" >&2
  echo "           defaults to 'latest' so local invocations still work" >&2
  exit 1
fi

logs_dir="$1"
publish_root="$2"
if [[ $# -eq 3 ]]; then
  run_dir="$3"
else
  run_dir="latest"
fi

if [[ ! -d "$publish_root" ]]; then
  echo "Error: publish root not found: $publish_root" >&2
  exit 1
fi

# run_dir becomes a path component under log/, so it must be a single safe name.
if [[ ! "$run_dir" =~ ^[A-Za-z0-9._-]+$ || "$run_dir" == "." || "$run_dir" == ".." ]]; then
  echo "Error: invalid run directory name: $run_dir" >&2
  exit 1
fi

target_dir="$publish_root/log/$run_dir"

# Building can fail for individual packages; that is a warning here, not an
# error, so a partially populated log directory still gets published.
if [[ ! -d "$logs_dir" ]]; then
  echo "Warning: no build logs found at $logs_dir; publishing an empty /log/$run_dir/" >&2
  mkdir -p "$target_dir"
  exit 0
fi

mkdir -p "$target_dir"

shopt -s nullglob
logs=("$logs_dir"/*.log "$logs_dir"/*/*.log)
shopt -u nullglob

if (( ${#logs[@]} == 0 )); then
  echo "Warning: no .log files under $logs_dir; publishing an empty /log/$run_dir/" >&2
  exit 0
fi

for log in "${logs[@]}"; do
  name="$(basename -- "$log")"
  # Names are derived from the upstream URL by the workflow; keep them flat and
  # safe so a malformed name cannot escape the run directory.
  name="${name//[^A-Za-z0-9._-]/_}"
  case "$name" in
    .|..|'') echo "Warning: skipping unusable log name for $log" >&2; continue ;;
  esac
  cp -f "$log" "$target_dir/$name"
done

echo "Collected ${#logs[@]} build log(s) into $target_dir" >&2
