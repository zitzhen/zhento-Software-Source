#!/usr/bin/env bash
# Print the archive directory name for one workflow run, e.g.
#   run id 46640252167 on 2026-12-01 -> 2026-12-01-46640252167
#
# Logs are published under /log/<run-dir>/<owner>-<repo>.log so that every run
# keeps its own directory and older runs are never overwritten.
#
# The date is computed here with `date -u` rather than passed in from the
# workflow. `${{ github.run_started_at }}` looks plausible but is not a field of
# the github context (it only exists in the REST API), so GitHub substituted an
# empty string and every publish failed with "invalid run start time:".
# Keeping the clock inside the script removes that whole failure mode.
set -euo pipefail

if [[ $# -lt 1 || $# -gt 2 ]]; then
  echo "Usage: log-run-dir.sh <run-id> [date]" >&2
  echo "  run-id  numeric workflow run id" >&2
  echo "  date    optional YYYY-MM-DD or ISO-8601 override; defaults to today" >&2
  echo "          in UTC. Pass it only for tests and reproduction." >&2
  exit 1
fi

run_id="$1"
date_override="${2:-}"

# The run id becomes a path component, so it must be digits only.
if [[ ! "$run_id" =~ ^[0-9]+$ ]]; then
  echo "Error: invalid workflow run id: $run_id" >&2
  exit 1
fi

if [[ -n "$date_override" ]]; then
  # Accept a bare date or a full ISO-8601 timestamp and take its date part.
  if [[ ! "$date_override" =~ ^([0-9]{4})-([0-9]{2})-([0-9]{2})(T[0-9]{2}:[0-9]{2}:[0-9]{2}.*)?$ ]]; then
    echo "Error: invalid date: $date_override" >&2
    echo "Expected YYYY-MM-DD or an ISO-8601 timestamp such as 2026-12-01T11:50:08Z" >&2
    exit 1
  fi
  year="${BASH_REMATCH[1]}"
  month="${BASH_REMATCH[2]}"
  day="${BASH_REMATCH[3]}"

  # The pattern above only checks the shape; reject impossible dates too so a
  # typo cannot create a directory like 2026-13-99 in a public repository.
  if [[ "$month" -lt 1 || "$month" -gt 12 || "$day" -lt 1 || "$day" -gt 31 ]]; then
    echo "Error: invalid date: $date_override" >&2
    echo "Expected a real calendar date such as 2026-12-01" >&2
    exit 1
  fi
  # Normalise to a canonical form; 2026-02-31 must not be accepted.
  if [[ "$(date -u -d "$year-$month-$day" '+%Y-%m-%d' 2>/dev/null)" != "$year-$month-$day" ]]; then
    echo "Error: invalid date: $date_override" >&2
    echo "Expected a real calendar date such as 2026-12-01" >&2
    exit 1
  fi
else
  year="$(date -u '+%Y')"
  month="$(date -u '+%m')"
  day="$(date -u '+%d')"
fi

printf '%s-%s-%s-%s\n' "$year" "$month" "$day" "$run_id"
