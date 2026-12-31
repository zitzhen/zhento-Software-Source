#!/usr/bin/env bash
# Parse Software.list and emit a JSON manifest consumed by downstream scripts.
#
# Each entry is a GitHub repository URL, optionally followed by a '#' fragment
# that pins what gets built and optional whitespace-separated key=value flags:
#
#   https://github.com/zitzhen/patchsplit                     default branch, amd64 only
#   https://github.com/zitzhen/patchsplit arm64=true          default branch, amd64 + arm64
#   https://github.com/zitzhen/patchsplit#tag=v1.5.1          an exact tag, amd64 only
#   https://github.com/zitzhen/patchsplit#latest-tag arm64=true
#   https://github.com/zitzhen/patchsplit#branch=dev arm64=false
#
# The fragment is resolved at build time, not here: 'latest-tag' names a moving
# target, so the commit it lands on can only be known when the package is built.
# The manifest JSON therefore carries the *spec* ("ref") and the "arm64" boolean
# flag (default false), and scripts/expand-build-matrix.sh expands entries into
# per-architecture build jobs.
set -euo pipefail

if [[ $# -gt 1 ]]; then
  echo "Usage: parse-software-list.sh [software-list]" >&2
  exit 1
fi

list_file="${1:-Software.list}"

if [[ ! -f "$list_file" ]]; then
  echo "Error: software list not found: $list_file" >&2
  exit 1
fi

# Tag and branch names git accepts, minus anything that would be read as an
# option or as a path component by the callers that echo the value.
ref_name_re='^[A-Za-z0-9][A-Za-z0-9._/@+-]*$'

declare -A seen=()
declare -A seen_ref=()
declare -A seen_arm64=()
urls=()
refs=()
arm64s=()

while IFS= read -r raw_line || [[ -n "$raw_line" ]]; do
  # Split on spaces/tabs; the first token starting with '#' begins an inline
  # comment, while a '#' attached directly to the URL stays part of token 0 as
  # the ref fragment.
  IFS=$' \t\r' read -r -a raw_tokens <<< "$raw_line"
  tokens=()
  for tok in "${raw_tokens[@]}"; do
    [[ -z "$tok" ]] && continue
    [[ "$tok" == '#'* ]] && break
    tokens+=("$tok")
  done
  (( ${#tokens[@]} == 0 )) && continue

  entry="${tokens[0]}"
  line="${entry%%#*}"
  fragment=""
  if [[ "$entry" == *'#'* ]]; then
    fragment="${entry#*#}"
  fi

  if [[ ! "$line" =~ ^https://github\.com/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+(\.git)?/?$ ]]; then
    echo "Error: invalid entry in $list_file: $raw_line" >&2
    echo "Expected an HTTPS GitHub URL such as https://github.com/owner/repo," >&2
    echo "optionally followed by #tag=<name>, #latest-tag or #branch=<name>, and arm64=true|false" >&2
    exit 1
  fi

  line="${line%/}"
  line="${line%.git}"

  # Validate the fragment here rather than at build time: a typo in the manifest
  # should fail the run that reads the manifest, not one matrix job per package.
  case "$fragment" in
    ''|latest-tag)
      ref="$fragment"
      ;;
    tag=*)
      ref_name="${fragment#tag=}"
      if [[ ! "$ref_name" =~ $ref_name_re ]]; then
        echo "Error: invalid tag name in $list_file: $raw_line" >&2
        echo "Expected #tag=<name> such as #tag=v1.5.1" >&2
        exit 1
      fi
      ref="$fragment"
      ;;
    branch=*)
      ref_name="${fragment#branch=}"
      if [[ ! "$ref_name" =~ $ref_name_re ]]; then
        echo "Error: invalid branch name in $list_file: $raw_line" >&2
        echo "Expected #branch=<name> such as #branch=dev" >&2
        exit 1
      fi
      ref="$fragment"
      ;;
    *)
      echo "Error: unknown ref spec in $list_file: $raw_line" >&2
      echo "Expected #tag=<name>, #latest-tag or #branch=<name>" >&2
      exit 1
      ;;
  esac

  # Parse optional per-entry flags (currently only arm64=true|false).
  arm64="false"
  arm64_set="false"
  for (( i = 1; i < ${#tokens[@]}; i++ )); do
    opt="${tokens[$i]}"
    case "$opt" in
      arm64=true|arm64=false)
        if [[ "$arm64_set" == "true" ]]; then
          echo "Error: duplicate arm64 flag in $list_file: $raw_line" >&2
          exit 1
        fi
        arm64="${opt#arm64=}"
        arm64_set="true"
        ;;
      *)
        echo "Error: unknown option '$opt' in $list_file: $raw_line" >&2
        echo "Supported options: arm64=true, arm64=false" >&2
        exit 1
        ;;
    esac
  done

  # One entry per upstream repository. Repeating the identical entry is
  # redundant and skipped; conflicting refs or arm64 settings are an error.
  if [[ -n "${seen[$line]:-}" ]]; then
    if [[ "${seen_ref[$line]}" == "$ref" && "${seen_arm64[$line]}" == "$arm64" ]]; then
      echo "Warning: duplicate entry ignored: $line${ref:+#$ref} (arm64=$arm64)" >&2
    else
      echo "Error: $line is listed more than once with conflicting settings:" >&2
      echo "  ref=${seen_ref[$line]:-(default branch)}, arm64=${seen_arm64[$line]}" >&2
      echo "  ref=${ref:-(default branch)}, arm64=$arm64" >&2
      echo "Keep a single entry per repository." >&2
      exit 1
    fi
    continue
  fi
  seen["$line"]=1
  seen_ref["$line"]="$ref"
  seen_arm64["$line"]="$arm64"
  urls+=("$line")
  refs+=("$ref")
  arm64s+=("$arm64")
done < "$list_file"

if (( ${#urls[@]} == 0 )); then
  echo "Error: no software entries found in $list_file" >&2
  exit 1
fi

json="["
for i in "${!urls[@]}"; do
  (( i > 0 )) && json+=","
  json+="{\"url\":\"${urls[$i]}\",\"ref\":\"${refs[$i]}\",\"arm64\":${arm64s[$i]}}"
done
json+="]"

printf '%s\n' "$json"
echo "Parsed ${#urls[@]} software entry/entries from $list_file" >&2
