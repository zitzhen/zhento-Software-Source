#!/usr/bin/env bash
# Filter Software.list down to the repositories named by the workflow's
# optional `repositories` input, which is a comma-separated list of URLs.
#
# The input is optional. When it is empty every entry in Software.list is
# returned, so the publish workflow keeps its "build everything" behaviour.
#
# Every requested repository must already be listed in Software.list: stopping
# here is the whole point of the check, because a typo would otherwise publish a
# package that the manifest does not track. Nothing is filtered when the input is
# rejected, so a run never builds a partial set by accident.
#
# Usage: select-software.sh [software-list] [repositories]
#   The arguments are optional and default to "Software.list" and "".
#   The input is read from the arguments rather than the environment so that an
#   empty value cannot be confused with an unset one.
set -euo pipefail

if [[ $# -gt 2 ]]; then
  echo "Usage: select-software.sh [software-list] [repositories]" >&2
  exit 1
fi

list_file="${1:-Software.list}"
requested_raw="${2:-}"

if [[ ! -f "$list_file" ]]; then
  echo "Error: software list not found: $list_file" >&2
  exit 1
fi

script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"

# The manifest parser owns URL validation and normalisation (trailing .git and
# /), so the selection reuses it instead of duplicating the rules here.
list_json="$("$script_dir/parse-software-list.sh" "$list_file")"

tmp_dir="$(mktemp -d)"
trap 'rm -rf "$tmp_dir"' EXIT
printf '%s\n' "$list_json" > "$tmp_dir/list.json"
printf '%s\n' "$requested_raw" > "$tmp_dir/requested.txt"

python3 - "$tmp_dir/list.json" "$tmp_dir/requested.txt" "$list_file" <<'PY'
import json
import re
import sys

with open(sys.argv[1]) as handle:
    listed_items = json.load(handle)
listed = [item["url"] for item in listed_items]
# The ref spec and arm64 flag from the manifest travel with the entry: selecting
# a repository must not silently drop the tag it is pinned to or its arch flag.
entry_of = {
    item["url"]: {
        "url": item["url"],
        "ref": item.get("ref", ""),
        "arm64": bool(item.get("arm64", False)),
    }
    for item in listed_items
}
with open(sys.argv[2]) as handle:
    raw = handle.read()

# Accept surrounding whitespace, full-width commas and full-width brackets: the
# field is typed by hand in the Actions UI, often with a Chinese input method.
raw = raw.strip()
for old, new in (
    ("\uff0c", ","),   # full-width comma
    ("\u3001", ","),   # ideographic comma
    ("\uff08", "("),
    ("\uff09", ")"),
    ("\u3010", "["),
    ("\u3011", "]"),
    ("\u3000", " "),   # ideographic space
):
    raw = raw.replace(old, new)

# A leading and trailing bracket around the whole value is optional sugar, e.g.
# "[https://github.com/a/b, https://github.com/c/d]".
if raw.startswith("[") and raw.endswith("]"):
    raw = raw[1:-1]

requested = []
for chunk in raw.split(","):
    entry = chunk.strip().strip("'\"")
    if entry:
        requested.append(entry)

if not requested:
    print(json.dumps(
        [entry_of[url] for url in listed],
        separators=(",", ":"),
    ))
    print(f"No repository filter given; all {len(listed)} listed entries "
          "will be built", file=sys.stderr)
    raise SystemExit(0)

url_re = re.compile(
    r"^https://github\.com/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+(\.git)?/?$"
)

listed_set = set(listed)
selected = []
unknown = []
malformed = []
seen = set()

for entry in requested:
    if not url_re.match(entry):
        malformed.append(entry)
        continue
    normalised = entry.rstrip("/")
    if normalised.endswith(".git"):
        normalised = normalised[: -len(".git")]
    if normalised not in listed_set:
        unknown.append((entry, normalised))
        continue
    if normalised in seen:
        print(f"Warning: duplicate requested repository ignored: {normalised}",
              file=sys.stderr)
        continue
    seen.add(normalised)
    selected.append(normalised)

if malformed:
    print("Error: these requested entries are not GitHub repository URLs:",
          file=sys.stderr)
    for entry in malformed:
        print(f"  {entry}", file=sys.stderr)
if unknown:
    print(f"Error: these repositories are not listed in {sys.argv[3]}:",
          file=sys.stderr)
    for entry, normalised in unknown:
        print(f"  {entry}", file=sys.stderr)
        if normalised != entry:
            print(f"    (normalised to {normalised})", file=sys.stderr)
if malformed or unknown:
    print("Nothing was built. Add the repository to Software.list first, then "
          "re-run the workflow.", file=sys.stderr)
    raise SystemExit(1)

# Emit in manifest order so the matrix is stable between runs, regardless of the
# order the URLs were typed in.
wanted = set(selected)
ordered = [
    entry_of[url] for url in listed if url in wanted
]

print(json.dumps(ordered, separators=(",", ":")))
print(f"Selected {len(ordered)} of {len(listed)} listed entries", file=sys.stderr)
PY
