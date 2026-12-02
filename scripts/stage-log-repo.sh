#!/usr/bin/env bash
# Stage one workflow run's build logs into a clone of the log repository.
#
# The log repository keeps one directory per publish run at its root:
#   <date>-<run-id>/<owner>-<repo>.log
# so every run is kept and nothing is overwritten.
set -euo pipefail

if [[ $# -ne 3 ]]; then
  echo "Usage: stage-log-repo.sh <work-root> <logs-dir> <run-dir>" >&2
  echo "  work-root  checked-out clone of the log repository" >&2
  echo "  logs-dir   directory holding the downloaded build-log artifacts" >&2
  echo "  run-dir    per-run directory name, e.g. 2026-12-01-46640252167" >&2
  exit 1
fi

work_root="$1"
logs_dir="$2"
run_dir="$3"

if [[ ! -d "$work_root" ]]; then
  echo "Error: log repository clone not found: $work_root" >&2
  exit 1
fi

# The run directory is a path component inside a git repository that is published
# publicly, so only a plain <date>-<run-id> shape is accepted.
if [[ ! "$run_dir" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}-[0-9]+$ ]]; then
  echo "Error: invalid run directory name: $run_dir" >&2
  echo "Expected <YYYY-MM-DD>-<run-id>, e.g. 2026-12-01-46640252167" >&2
  exit 1
fi

target_dir="$work_root/$run_dir"
mkdir -p "$target_dir"

if [[ ! -d "$logs_dir" ]]; then
  echo "Warning: no build logs found at $logs_dir; committing an empty $run_dir/" >&2
  exit 0
fi

shopt -s nullglob
logs=("$logs_dir"/*.log "$logs_dir"/*/*.log)
shopt -u nullglob

if (( ${#logs[@]} == 0 )); then
  echo "Warning: no .log files under $logs_dir; committing an empty $run_dir/" >&2
  exit 0
fi

copied=0
for log in "${logs[@]}"; do
  name="$(basename -- "$log")"
  # Keep names flat and safe: they come from the upstream URL and end up in a
  # public git repository.
  name="${name//[^A-Za-z0-9._-]/_}"
  case "$name" in
    .|..|'') echo "Warning: skipping unusable log name for $log" >&2; continue ;;
  esac
  cp -f "$log" "$target_dir/$name"
  copied=$((copied + 1))
done

echo "Staged $copied build log(s) into $target_dir" >&2
