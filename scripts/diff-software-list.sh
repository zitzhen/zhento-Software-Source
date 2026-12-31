#!/usr/bin/env bash
# Emit a JSON build matrix of repository/architecture pairs that need build
# verification relative to a base Git revision. The current list is read from
# the working tree.
#
# Triggers a build for:
#   - newly added repositories (amd64, plus arm64 if arm64=true)
#   - existing repositories whose pinned ref changed (all enabled architectures)
#   - existing repositories whose arm64 flag changed from false to true (arm64)
set -euo pipefail

if [[ $# -ne 1 && $# -ne 2 ]]; then
  echo "Usage: diff-software-list.sh <base-ref> [software-list-path]" >&2
  exit 1
fi

base_ref="$1"
list_path="${2:-Software.list}"
script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"

if [[ ! -f "$list_path" ]]; then
  echo "Error: software list not found: $list_path" >&2
  exit 1
fi

tmp_list="$(mktemp)"
trap 'rm -f "$tmp_list"' EXIT

# A missing or unparseable base list means every current entry is treated as new.
: > "$tmp_list"
if ! git show "${base_ref}:${list_path}" > "$tmp_list" 2>/dev/null; then
  : > "$tmp_list"
fi

head_json="$("$script_dir/parse-software-list.sh" "$list_path")"
base_json='[]'
if [[ -s "$tmp_list" ]]; then
  if ! base_json="$("$script_dir/parse-software-list.sh" "$tmp_list" 2>/dev/null)"; then
    echo "Warning: base $list_path could not be parsed; treating all entries as new" >&2
    base_json='[]'
  fi
fi

python3 - "$base_json" "$head_json" <<'PY'
import json
import sys

RUNNERS = {
    "amd64": "ubuntu-latest",
    "arm64": "ubuntu-26.04-arm",
}

base = {item["url"]: item for item in json.loads(sys.argv[1])}
head = json.loads(sys.argv[2])

matrix = []
for item in head:
    url = item["url"]
    ref = item.get("ref", "")
    arm64 = item.get("arm64") is True
    prev = base.get(url)

    if prev is None or prev.get("ref", "") != ref:
        matrix.append({
            "url": url,
            "ref": ref,
            "arch": "amd64",
            "runner": RUNNERS["amd64"],
        })
        if arm64:
            matrix.append({
                "url": url,
                "ref": ref,
                "arch": "arm64",
                "runner": RUNNERS["arm64"],
            })
    elif arm64 and prev.get("arm64") is not True:
        matrix.append({
            "url": url,
            "ref": ref,
            "arch": "arm64",
            "runner": RUNNERS["arm64"],
        })

print(json.dumps(matrix, separators=(",", ":")))
PY
