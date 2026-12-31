#!/usr/bin/env bash
# Build a binary package from an upstream repository with debian/ metadata.
#
# Usage: build-deb.sh <upstream-url> <output-dir> [log-file] [ref-spec] [arch]
#
#   ref-spec  optional; what to build instead of the upstream default branch:
#               latest-tag      the newest stable tag
#               tag=<name>      an exact tag
#               branch=<name>   an exact branch
#             Omitted or empty means the default branch, which is the historical
#             behaviour and keeps existing manifests working unchanged.
#   arch      optional; target Debian architecture (defaults to the host
#             architecture from dpkg --print-architecture, or amd64).
set -euo pipefail

if [[ $# -lt 2 || $# -gt 5 ]]; then
  echo "Usage: build-deb.sh <upstream-url> <output-dir> [log-file] [ref-spec] [arch]" >&2
  echo "  log-file  optional; the whole build output is copied into this file" >&2
  echo "  ref-spec  optional; latest-tag | tag=<name> | branch=<name>" >&2
  echo "            (omitted builds the upstream default branch)" >&2
  echo "  arch      optional; target Debian architecture (default: host arch)" >&2
  exit 1
fi

upstream_url="$1"
output_dir="$2"
log_file="${3:-}"
ref_spec="${4:-}"
arch_suffix="${5:-${TARGET_ARCH:-$(dpkg --print-architecture 2>/dev/null || echo amd64)}}"

# With a log file, re-run this script without one and mirror everything it
# prints into the log. Re-executing rather than restructuring the build leaves
# the no-log path exactly as it was.
if [[ -n "$log_file" ]]; then
  mkdir -p "$(dirname -- "$log_file")"
  # The child below is a separate process, so this path must be exported for the
  # resolved ref and commit to reach the log writer. Without it the log silently
  # loses its `source` lines, which is the point of recording them.
  resolve_file="$(mktemp)"
  export resolve_file
  {
    printf 'zhento-Software-Source build log\n'
    printf 'upstream : %s\n' "$upstream_url"
    printf 'request  : %s\n' "${ref_spec:-(default branch)}"
    printf 'arch     : %s\n' "$arch_suffix"
    printf 'started  : %s\n' "$(date -u '+%Y-%m-%d %H:%M:%S UTC')"
    printf 'host     : %s\n' "$(uname -srm 2>/dev/null || printf 'unknown')"
    printf 'runner   : %s\n' "${RUNNER_OS:-local}${RUNNER_ARCH:+/${RUNNER_ARCH}}"
    # `commit` is the zhento-Software-Source commit that ran the workflow. The
    # upstream commit that was actually packaged is written as `source` in the
    # footer: that is the one which explains what the .deb contains, and it is
    # only known after the clone.
    printf 'commit   : %s\n' "${GITHUB_SHA:-unknown}"
    printf 'run      : %s\n' "${GITHUB_SERVER_URL:-https://github.com}/${GITHUB_REPOSITORY:-zitzhen/zhento-Software-Source}/actions/runs/${GITHUB_RUN_ID:-0}"
    printf '%s\n' '--------------------------------------------------------------------------'
  } >"$log_file"

  # A pipeline hides the build's own status, so it is read back from PIPESTATUS
  # instead of from the tee that writes the log. The ref spec travels as a
  # positional argument, not through the environment, so an empty value cannot be
  # confused with an unset one.
  set +e
  bash "${BASH_SOURCE[0]}" "$upstream_url" "$output_dir" "" "$ref_spec" "$arch_suffix" 2>&1 \
    | tee -a "$log_file"
  status="${PIPESTATUS[0]}"
  set -e

  {
    printf '%s\n' '--------------------------------------------------------------------------'
    # The resolved ref and commit are only known after the clone, so they are
    # written between the two halves of the log rather than in the header above.
    if [[ -s "$resolve_file" ]]; then
      sed 's/^upstream : /source   : /' "$resolve_file"
    fi
    printf 'finished : %s\n' "$(date -u '+%Y-%m-%d %H:%M:%S UTC')"
    printf 'exit     : %s\n' "$status"
  } >>"$log_file"
  rm -f "$resolve_file"
  exit "$status"
fi
work_dir=""

# The resolved ref and commit are recorded in the log by the wrapper below. They
# are written to this file rather than kept in variables because the build runs
# in a subshell: the value resolved there would not reach the log writer. The
# variable is inherited from the wrapper, so it must not be cleared here.
resolve_file="${resolve_file:-}"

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

  # A ref from the manifest is resolved to a concrete commit before cloning, so
  # "latest-tag" means one specific tag for the rest of this build. Resolving
  # twice (once to clone, once to report) could otherwise pick up a tag pushed
  # in between and report a commit that was never built.
  clone_args=(--depth 1 --quiet)
  resolved_ref=""
  resolved_sha=""
  if [[ -n "$ref_spec" ]]; then
    script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
    resolution="$("$script_dir/resolve-upstream-ref.sh" "$upstream_url" "$ref_spec")"
    resolved_ref="${resolution%%$'\t'*}"
    resolved_sha="${resolution##*$'\t'}"
    if [[ -z "$resolved_ref" || -z "$resolved_sha" ]]; then
      echo "Error: could not resolve '$ref_spec' for $upstream_url" >&2
      return 1
    fi
    clone_args+=(--branch "$resolved_ref")
    echo "Building $ref_spec -> $resolved_ref ($resolved_sha)" >&2
  fi

  echo "Cloning $upstream_url" >&2
  if ! git clone "${clone_args[@]}" "$upstream_url" "$source_dir"; then
    echo "Error: failed to clone $upstream_url" >&2
    return 1
  fi

  # A branch and a tag may share a name, and `git clone --branch` prefers the
  # branch, so a `#tag=` entry could silently build the branch tip instead. When
  # the promised commit is not what landed in the checkout, fetch the ref that
  # was actually asked for and move onto it.
  checked_out="$(git -C "$source_dir" rev-parse HEAD 2>/dev/null || true)"
  if [[ -n "$resolved_sha" && -n "$checked_out" && "$checked_out" != "$resolved_sha" ]]; then
    case "$ref_spec" in
      tag=*) wanted_ref="refs/tags/${ref_spec#tag=}" ;;
      branch=*) wanted_ref="refs/heads/${ref_spec#branch=}" ;;
      *) wanted_ref="" ;;
    esac
    if [[ -n "$wanted_ref" ]] \
      && git -C "$source_dir" fetch --depth 1 --quiet origin "$wanted_ref" 2>/dev/null; then
      git -C "$source_dir" checkout --quiet --detach FETCH_HEAD
      checked_out="$(git -C "$source_dir" rev-parse HEAD)"
    fi
  fi

  # The checkout is authoritative: if the upstream moved while being resolved, the
  # log must name the commit that was actually packaged, not the one that was
  # promised. A log that asserts the wrong commit is worse than no log.
  if [[ -n "$resolved_sha" && -n "$checked_out" && "$checked_out" != "$resolved_sha" ]]; then
    echo "Warning: $upstream_url moved while resolving '$ref_spec'" >&2
    echo "         resolved $resolved_sha, built $checked_out" >&2
  fi
  resolved_sha="${checked_out:-unknown}"

  # Persist the resolution for the log wrapper. It runs the build in a subshell,
  # so a variable set here would never reach the log writer.
  if [[ -n "${resolve_file:-}" ]]; then
    printf 'ref      : %s\n' "${resolved_ref:-(default branch)}" > "$resolve_file"
    printf 'upstream : %s\n' "${resolved_sha:-unknown}" >> "$resolve_file"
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
  local debs=("$work_dir"/*_"$arch_suffix".deb "$work_dir"/*_all.deb)
  shopt -u nullglob

  if (( ${#debs[@]} == 0 )); then
    echo "Error: no ${arch_suffix}/all .deb was produced from $upstream_url" >&2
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
