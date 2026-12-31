#!/usr/bin/env bash
# Print the published log file name for an upstream repository URL, e.g.
#   https://github.com/zitzhen/patchsplit       -> zitzhen-patchsplit.log
#   https://github.com/zitzhen/patchsplit arm64 -> zitzhen-patchsplit-arm64.log
# The name is derived here rather than in the workflow so the logic can be tested
# directly; a bad substitution in the YAML once broke every build in CI.
set -euo pipefail

if [[ $# -lt 1 || $# -gt 2 ]]; then
  echo "Usage: log-file-name.sh <upstream-url> [arch]" >&2
  exit 1
fi

url="$1"
arch="${2:-}"

if [[ ! "$url" =~ ^https://github\.com/([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+)/?$ ]]; then
  echo "Error: invalid upstream URL: $url" >&2
  exit 1
fi

owner="${BASH_REMATCH[1]}"
repo="${BASH_REMATCH[2]}"

if [[ -n "$arch" && ! "$arch" =~ ^[a-z0-9]+$ ]]; then
  echo "Error: invalid architecture: $arch" >&2
  exit 1
fi
# parse-software-list.sh accepts a trailing .git and normalizes it away; match it.
repo="${repo%.git}"

if [[ -z "$repo" || "$repo" == "." || "$repo" == ".." ]]; then
  echo "Error: cannot derive a usable log name from $url" >&2
  exit 1
fi

# Flatten and sanitise: the name must be a single path component under /log/.
if [[ -n "$arch" ]]; then
  name="${owner}-${repo}-${arch}.log"
else
  name="${owner}-${repo}.log"
fi
name="${name//[^A-Za-z0-9._-]/-}"

# Reject a name that sanitising could have collapsed into something unusable.
if [[ "$name" == "-.log" || "$name" == ".log" ]]; then
  echo "Error: cannot derive a usable log name from $url" >&2
  exit 1
fi

printf '%s\n' "$name"
