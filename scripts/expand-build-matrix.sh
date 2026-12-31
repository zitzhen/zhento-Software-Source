#!/usr/bin/env bash
# Expand a JSON array of repository entries (from parse-software-list.sh or
# select-software.sh) into a GitHub Actions build matrix with per-architecture
# runner assignments.
#
# Every entry is built for amd64 on ubuntu-latest. Entries with "arm64": true
# also produce an arm64 build on ubuntu-26.04-arm.
#
# Usage: expand-build-matrix.sh [packages-json]
#   If packages-json is omitted, reads the JSON array from stdin.
set -euo pipefail

if [[ $# -gt 1 ]]; then
  echo "Usage: expand-build-matrix.sh [packages-json]" >&2
  exit 1
fi

if [[ $# -eq 1 ]]; then
  input_json="$1"
else
  input_json="$(cat)"
fi

python3 - "$input_json" <<'PY'
import json
import sys

RUNNERS = {
    "amd64": "ubuntu-latest",
    "arm64": "ubuntu-26.04-arm",
}

entries = json.loads(sys.argv[1])
if not isinstance(entries, list):
    print("Error: expected a JSON array of package entries", file=sys.stderr)
    raise SystemExit(1)

matrix = []
for item in entries:
    url = item["url"]
    ref = item.get("ref", "")
    matrix.append({
        "url": url,
        "ref": ref,
        "arch": "amd64",
        "runner": RUNNERS["amd64"],
    })
    if item.get("arm64") is True:
        matrix.append({
            "url": url,
            "ref": ref,
            "arch": "arm64",
            "runner": RUNNERS["arm64"],
        })

print(json.dumps(matrix, separators=(",", ":")))
PY
