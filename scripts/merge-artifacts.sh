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

arch_of() {
  dpkg-deb -f "$1" Architecture 2>/dev/null || true
}

version_of() {
  dpkg-deb -f "$1" Version 2>/dev/null || true
}

declare -A built_packages=()
for deb in "${built[@]}"; do
  name="$(package_of "$deb")"
  arch="$(arch_of "$deb")"
  if [[ -z "$name" || -z "$arch" ]]; then
    echo "Error: cannot read Package/Architecture fields from $deb" >&2
    exit 1
  fi
  built_packages["${name}:${arch}"]=1
done

# Pick the newest published version per (package, architecture) pair. Keying by
# package name alone would let an amd64 rebuild drop a published arm64 package
# of the same name (or vice versa).
declare -A newest_file=()
declare -A newest_version=()
candidates=0
while IFS= read -r -d '' previous; do
  name="$(package_of "$previous")"
  arch="$(arch_of "$previous")"
  if [[ -z "$name" || -z "$arch" ]]; then
    echo "Warning: skipping unreadable package file: $previous" >&2
    continue
  fi
  key="${name}:${arch}"
  candidates=$(( candidates + 1 ))
  if [[ -n "${built_packages[$key]:-}" ]]; then
    continue
  fi
  version="$(version_of "$previous")"
  # An unreadable version would make dpkg --compare-versions abort the run, so a
  # damaged file in the bucket is skipped rather than failing the publish.
  if [[ -z "$version" ]] || ! dpkg --validate-version "$version" >/dev/null 2>&1; then
    echo "Warning: skipping package file with an unusable Version: $previous" >&2
    continue
  fi
  if [[ -z "${newest_file[$key]:-}" ]] \
    || dpkg --compare-versions "$version" gt "${newest_version[$key]}"; then
    newest_file["$key"]="$previous"
    newest_version["$key"]="$version"
  fi
done < <(find "$published_dir" -type f -name '*.deb' -print0)

if (( candidates == 0 )); then
  echo "No .deb files found in $published_dir; nothing to preserve" >&2
  exit 0
fi

kept=0
for key in "${!newest_file[@]}"; do
  cp -f "${newest_file[$key]}" "$built_dir/"
  echo "Preserved $key ${newest_version[$key]} (not rebuilt in this run)" >&2
  kept=$(( kept + 1 ))
done

echo "Preserved $kept previously published package(s) out of $candidates file(s)" >&2
if (( ${#built_packages[@]} > 0 )); then
  echo "Rebuilt package(s) replacing their published versions: ${!built_packages[*]}" >&2
fi
