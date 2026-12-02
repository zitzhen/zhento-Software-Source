#!/usr/bin/env bash
# Keep previously published packages in the index when only part of the manifest
# is rebuilt.
#
# publish-repo.sh indexes exactly the .deb files handed to it and regenerates
# Packages from that directory alone. A filtered run therefore used to publish an
# index that contained only the packages it happened to rebuild, so every other
# package vanished from `apt` until the next full run, even though its .deb was
# still in the bucket.
#
# This copies the previously published .deb files into the artifacts directory so
# they are indexed again, except for packages the current run just built: the
# freshly built version always wins, so a rebuild replaces the old package
# instead of shipping both. Only the newest published version of a package is
# kept, which is the same set a full rebuild would produce.
#
# Usage: merge-artifacts.sh <built-dir> <previously-published-dir>
set -euo pipefail

if [[ $# -ne 2 ]]; then
  echo "Usage: merge-artifacts.sh <built-dir> <published-dir>" >&2
  exit 1
fi

built_dir="$1"
published_dir="$2"

if [[ ! -d "$built_dir" ]]; then
  echo "Error: built artifacts directory not found: $built_dir" >&2
  exit 1
fi

shopt -s nullglob
built=("$built_dir"/*.deb)
shopt -u nullglob

if (( ${#built[@]} == 0 )); then
  echo "Error: no .deb files in $built_dir" >&2
  exit 1
fi

# A missing previous directory simply means there is nothing to preserve, which
# is the normal case for the first ever publish.
if [[ ! -d "$published_dir" ]]; then
  echo "No previously published artifacts at $published_dir; nothing to preserve" >&2
  exit 0
fi

package_of() {
  dpkg-deb -f "$1" Package 2>/dev/null || true
}

version_of() {
  dpkg-deb -f "$1" Version 2>/dev/null || true
}

declare -A built_packages=()
for deb in "${built[@]}"; do
  name="$(package_of "$deb")"
  if [[ -z "$name" ]]; then
    echo "Error: cannot read the Package field from $deb" >&2
    exit 1
  fi
  built_packages["$name"]=1
done

# Pick the newest published version per package. The pool keeps every version
# ever built, so copying all of them would re-index superseded packages that a
# full rebuild never lists.
declare -A newest_file=()
declare -A newest_version=()
candidates=0
while IFS= read -r -d '' previous; do
  name="$(package_of "$previous")"
  if [[ -z "$name" ]]; then
    echo "Warning: skipping unreadable package file: $previous" >&2
    continue
  fi
  candidates=$(( candidates + 1 ))
  if [[ -n "${built_packages[$name]:-}" ]]; then
    continue
  fi
  version="$(version_of "$previous")"
  # An unreadable version would make dpkg --compare-versions abort the run, so a
  # damaged file in the bucket is skipped rather than failing the publish.
  if [[ -z "$version" ]] || ! dpkg --validate-version "$version" >/dev/null 2>&1; then
    echo "Warning: skipping package file with an unusable Version: $previous" >&2
    continue
  fi
  if [[ -z "${newest_file[$name]:-}" ]] \
    || dpkg --compare-versions "$version" gt "${newest_version[$name]}"; then
    newest_file["$name"]="$previous"
    newest_version["$name"]="$version"
  fi
done < <(find "$published_dir" -type f -name '*.deb' -print0)

if (( candidates == 0 )); then
  echo "No .deb files found in $published_dir; nothing to preserve" >&2
  exit 0
fi

kept=0
for name in "${!newest_file[@]}"; do
  cp -f "${newest_file[$name]}" "$built_dir/"
  echo "Preserved $name ${newest_version[$name]} (not rebuilt in this run)" >&2
  kept=$(( kept + 1 ))
done

echo "Preserved $kept previously published package(s) out of $candidates file(s)" >&2
if (( ${#built_packages[@]} > 0 )); then
  echo "Rebuilt package(s) replacing their published versions: ${!built_packages[*]}" >&2
fi
