#!/usr/bin/env bash
# Build an amd64 binary package from an upstream repository with debian/ metadata.
set -euo pipefail

if [[ $# -lt 2 || $# -gt 3 ]]; then
  echo "Usage: build-deb.sh <upstream-url> <output-dir> [log-file]" >&2
  echo "  log-file  optional; the whole build output is copied into this file" >&2
  exit 1
fi

upstream_url="$1"
output_dir="$2"
log_file="${3:-}"

# With a log file, re-run this script without one and mirror everything it
# prints into the log. Re-executing rather than restructuring the build leaves
# the no-log path exactly as it was.
if [[ -n "$log_file" ]]; then
  mkdir -p "$(dirname -- "$log_file")"
  {
    printf 'zhento-Software-Source build log\n'
    printf 'upstream : %s\n' "$upstream_url"
    printf 'started  : %s\n' "$(date -u '+%Y-%m-%d %H:%M:%S UTC')"
    printf 'host     : %s\n' "$(uname -srm 2>/dev/null || printf 'unknown')"
    printf 'runner   : %s\n' "${RUNNER_OS:-local}${RUNNER_ARCH:+/${RUNNER_ARCH}}"
    printf 'commit   : %s\n' "${GITHUB_SHA:-unknown}"
    printf 'run      : %s\n' "${GITHUB_SERVER_URL:-https://github.com}/${GITHUB_REPOSITORY:-zitzhen/zhento-Software-Source}/actions/runs/${GITHUB_RUN_ID:-0}"
    printf '%s\n' '--------------------------------------------------------------------------'
  } >"$log_file"

  # A pipeline hides the build's own status, so it is read back from PIPESTATUS
  # instead of from the tee that writes the log.
  set +e
  bash "${BASH_SOURCE[0]}" "$upstream_url" "$output_dir" 2>&1 | tee -a "$log_file"
  status="${PIPESTATUS[0]}"
  set -e

  {
    printf '%s\n' '--------------------------------------------------------------------------'
    printf 'finished : %s\n' "$(date -u '+%Y-%m-%d %H:%M:%S UTC')"
    printf 'exit     : %s\n' "$status"
  } >>"$log_file"
  exit "$status"
fi
arch_suffix="amd64"
work_dir=""

# Clean up the scratch directory however the script ends. work_dir is global and
# may be empty when the build fails before it is created.
#
# `return 0` is load-bearing: an EXIT trap's exit status replaces the status the
# script was about to report. With a bare `[[ ... ]] && rm -rf ...` the last
# command's status leaked out of the trap, so a successful build that happened to
# leave work_dir empty exited 1, and every green build was reported as failed.
cleanup() {
  if [[ -n "${work_dir:-}" ]]; then
    rm -rf "$work_dir"
  fi
  return 0
}
trap cleanup EXIT

build() {
  if [[ ! "$upstream_url" =~ ^https://github\.com/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+/?$ ]]; then
    echo "Error: invalid upstream URL: $upstream_url" >&2
    return 1
  fi

  # GitHub runners prepend rustup shims to PATH. The Debian cargo wrapper used by
  # dh-cargo must pair with the distribution rustc; rustup's shims otherwise
  # select an inconsistent toolchain and fail with "can't find crate for core".
  clean_path="$(printf '%s' "$PATH" | tr ':' '\n' | grep -v '\.cargo/bin' | paste -sd: -)"
  if [[ -n "$clean_path" ]]; then
    PATH="$clean_path"
    export PATH
  fi
  unset RUSTUP_HOME RUSTUP_TOOLCHAIN CARGO_HOME RUSTC RUSTDOC RUSTFLAGS || true

  # work_dir is global on purpose: an EXIT trap set inside this function would
  # run after the function returned, when a `local` no longer exists, and
  # `set -u` would abort the cleanup with "work_dir: unbound variable".
  work_dir="$(mktemp -d)"
  source_dir="$work_dir/source"
  echo "Cloning $upstream_url" >&2
  if ! git clone --depth 1 --quiet "$upstream_url" "$source_dir"; then
    echo "Error: failed to clone $upstream_url" >&2
    return 1
  fi

  if [[ ! -d "$source_dir/debian" ]]; then
    echo "Error: $upstream_url has no debian/ directory; cannot build a .deb" >&2
    return 1
  fi

  echo "Refreshing package indexes" >&2
  sudo apt-get update -qq

  echo "Installing build dependencies for $upstream_url" >&2
  (
    cd "$source_dir"
    sudo mk-build-deps --install --remove \
      --tool='apt-get -y --no-install-recommends' debian/control
    echo "Running dpkg-buildpackage for $upstream_url" >&2
    dpkg-buildpackage -b -us -uc
  )

  mkdir -p "$output_dir"
  shopt -s nullglob
  local debs=("$work_dir"/*_"$arch_suffix".deb)
  shopt -u nullglob

  if (( ${#debs[@]} == 0 )); then
    echo "Error: no amd64 .deb was produced from $upstream_url" >&2
    return 1
  fi

  cp "${debs[@]}" "$output_dir/"
  local deb
  for deb in "${debs[@]}"; do
    echo "Built $(basename "$deb")" >&2
  done
}

build
exit $?
