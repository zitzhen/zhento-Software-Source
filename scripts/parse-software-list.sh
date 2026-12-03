#!/usr/bin/env bash
# Parse Software.list and emit a JSON matrix consumed by the build job.
#
# Each entry is a GitHub repository URL, optionally followed by a '#' fragment
# that pins what gets built:
#
#   https://github.com/zitzhen/patchsplit                 default branch (HEAD)
#   https://github.com/zitzhen/patchsplit#tag=v1.5.1       an exact tag
#   https://github.com/zitzhen/patchsplit#latest-tag       the newest stable tag
#   https://github.com/zitzhen/patchsplit#branch=dev       an exact branch
#
# The fragment is resolved at build time, not here: 'latest-tag' names a moving
# target, so the commit it lands on can only be known when the package is built.
# The matrix therefore carries the *spec* ("ref"), and scripts/build-deb.sh
# records the commit it actually cloned in the build log.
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
urls=()
refs=()

while IFS= read -r raw_line || [[ -n "$raw_line" ]]; do
  # A '#' that is attached directly to the URL is the ref fragment; a '#' after
  # whitespace is an inline comment and must keep its old "strip and ignore"
  # meaning, or every commented-out entry would look like a bad ref spec.
  line="${raw_line%%#*}"
  fragment=""
  if [[ "$raw_line" == *'#'* ]]; then
    if [[ "$line" =~ [[:space:]]$ ]]; then
      fragment=""
    else
      rest="${raw_line#*#}"
      # A fragment may still be followed by an inline comment.
      fragment="${rest%%#*}"
      fragment="${fragment//[[:space:]]/}"
    fi
  fi

  line="${line%"${line##*[![:space:]]}"}"
  line="${line#"${line%%[![:space:]]*}"}"
  [[ -z "$line" ]] && continue

  if [[ ! "$line" =~ ^https://github\.com/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+(\.git)?/?$ ]]; then
    echo "Error: invalid entry in $list_file: $raw_line" >&2
    echo "Expected an HTTPS GitHub URL such as https://github.com/owner/repo," >&2
    echo "optionally followed by #tag=<name>, #latest-tag or #branch=<name>" >&2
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

  # One entry per upstream repository. The apt pool holds one package per package
  # name and publish-repo.sh indexes every .deb it is given, so listing the same
  # repository twice with different refs would publish two versions of one package
  # from a single run. Repeating the identical entry is redundant and skipped.
  if [[ -n "${seen[$line]:-}" ]]; then
    if [[ "${seen_ref[$line]}" == "$ref" ]]; then
      echo "Warning: duplicate entry ignored: $line${ref:+#$ref}" >&2
    else
      echo "Error: $line is listed more than once with different refs:" >&2
      echo "  ${seen_ref[$line]:-(default branch)}" >&2
      echo "  ${ref:-(default branch)}" >&2
      echo "Keep a single entry per repository: one run publishes one version." >&2
      exit 1
    fi
    continue
  fi
  seen["$line"]=1
  seen_ref["$line"]="$ref"
  urls+=("$line")
  refs+=("$ref")
done < "$list_file"

if (( ${#urls[@]} == 0 )); then
  echo "Error: no software entries found in $list_file" >&2
  exit 1
fi

json="["
for i in "${!urls[@]}"; do
  (( i > 0 )) && json+=","
  json+="{\"url\":\"${urls[$i]}\",\"ref\":\"${refs[$i]}\"}"
done
json+="]"

printf '%s\n' "$json"
echo "Parsed ${#urls[@]} software entry/entries from $list_file" >&2
