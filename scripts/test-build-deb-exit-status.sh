#!/usr/bin/env bash
# Regression test for build-deb.sh exit statuses.
#
# An EXIT trap's status replaces the status the script was reporting. When the
# cleanup trap ended on a failing `[[ -n "$work_dir" ]]` test, a successful build
# exited 1: every build was reported as failed, `publish` was skipped, and the
# repository was never updated. This test pins both directions, plus the case
# where the build succeeds but produces no amd64 package.
set -euo pipefail

if [[ $# -gt 1 ]]; then
  echo "Usage: test-build-deb-exit-status.sh [build-deb.sh]" >&2
  exit 1
fi

repo_root="$(cd -- "$(dirname -- "$0")/.." && pwd -P)"
script="${1:-$repo_root/scripts/build-deb.sh}"

if [[ ! -f "$script" ]]; then
  echo "Error: build script not found: $script" >&2
  exit 1
fi

stub_dir="$(mktemp -d)"
out_dir="$(mktemp -d)"
trap 'rm -rf "$stub_dir" "$out_dir"' EXIT

# stub git: create a source tree that looks packaged
cat >"$stub_dir/git" <<'EOF'
#!/usr/bin/env bash
# Only emulate what build-deb.sh asks for. An unscoped stub would also answer its
# `git -C <dir> rev-parse HEAD` call by creating a directory literally named HEAD
# in the working tree, which is how this test once littered the repository root.
if [[ "$1" == "-C" ]]; then
  echo "0123456789abcdef0123456789abcdef01234567"
  exit 0
fi
dest="${!#}"; mkdir -p "$dest/debian"; exit 0
EOF

# stub sudo: pretend the package indexes and build deps are installed. It must
# not run the command: the test may not touch the host's apt database.
cat >"$stub_dir/sudo" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF

# stub dpkg-buildpackage: drop a package above the source tree, whose name
# controls whether the script finds an amd64 package.
cat >"$stub_dir/dpkg-buildpackage" <<'EOF'
#!/usr/bin/env bash
: > "../fake_1.0_${FAKE_ARCH:-amd64}.deb"
EOF

chmod +x "$stub_dir/git" "$stub_dir/sudo" "$stub_dir/dpkg-buildpackage"

tmp_dirs() {
  find "${TMPDIR:-/tmp}" -maxdepth 1 -name 'tmp.*' -type d 2>/dev/null | wc -l
}

fail=0

echo "--- a successful build must exit 0"
mkdir -p "$out_dir/success-debs"
set +e
PATH="$stub_dir:$PATH" bash "$script" \
  "https://github.com/zitzhen/patchsplit" "$out_dir/success-debs" >/dev/null 2>&1
status=$?
set -e
if (( status != 0 )); then
  echo "FAIL: a successful build exited $status, expected 0" >&2
  fail=1
fi
if ! compgen -G "$out_dir/success-debs/*.deb" >/dev/null; then
  echo "FAIL: no .deb was copied to the output directory" >&2
  fail=1
fi

echo "--- an invalid URL must exit 1, not be masked by the cleanup trap"
# The URL is rejected before a scratch directory exists, so work_dir is still
# empty when the EXIT trap runs. A trap whose last command is a failing test
# replaces the reported status with that failure, and `set -u` on an unset
# variable aborts the cleanup instead; both used to misreport builds.
set +e
bash "$script" "https://example.com/not-github" "$out_dir/invalid-debs" \
  >"$out_dir/invalid.out" 2>&1
status=$?
set -e
if (( status != 1 )); then
  echo "FAIL: an invalid URL exited $status, expected 1" >&2
  fail=1
fi
if grep -qi 'unbound variable' "$out_dir/invalid.out"; then
  echo "FAIL: the cleanup trap aborted with 'unbound variable'" >&2
  fail=1
fi

echo "--- a build with no amd64 package must exit non-zero"
mkdir -p "$out_dir/other-arch-debs"
set +e
FAKE_ARCH=i386 PATH="$stub_dir:$PATH" bash "$script" \
  "https://github.com/zitzhen/patchsplit" "$out_dir/other-arch-debs" >/dev/null 2>&1
status=$?
set -e
if (( status == 0 )); then
  echo "FAIL: a build that produced only an i386 package exited 0" >&2
  fail=1
fi
if compgen -G "$out_dir/other-arch-debs/*.deb" >/dev/null; then
  echo "FAIL: a non-amd64 package was copied to the output directory" >&2
  fail=1
fi

echo "--- a failing clone must exit 1"
cat >"$stub_dir/git" <<'EOF'
#!/usr/bin/env bash
exit 1
EOF
chmod +x "$stub_dir/git"
# A clone failure happens after work_dir exists, which is the path where a
# cleanup trap that ends on a failing test turns a reported 1 into something else.
set +e
PATH="$stub_dir:$PATH" bash "$script" \
  "https://github.com/zitzhen/patchsplit" "$out_dir/clone-debs" \
  >"$out_dir/clone.out" 2>&1
status=$?
set -e
if (( status != 1 )); then
  echo "FAIL: a failing clone exited $status, expected 1" >&2
  fail=1
fi
if grep -qi 'unbound variable' "$out_dir/clone.out"; then
  echo "FAIL: the cleanup trap aborted with 'unbound variable'" >&2
  fail=1
fi

echo "--- a log file must record the build and its status"
mkdir -p "$out_dir/log-debs"
cat >"$stub_dir/git" <<'EOF'
#!/usr/bin/env bash
# Only emulate what build-deb.sh asks for. An unscoped stub would also answer its
# `git -C <dir> rev-parse HEAD` call by creating a directory literally named HEAD
# in the working tree, which is how this test once littered the repository root.
if [[ "$1" == "-C" ]]; then
  echo "0123456789abcdef0123456789abcdef01234567"
  exit 0
fi
dest="${!#}"; mkdir -p "$dest/debian"; exit 0
EOF
chmod +x "$stub_dir/git"
set +e
PATH="$stub_dir:$PATH" bash "$script" \
  "https://github.com/zitzhen/patchsplit" "$out_dir/log-debs" "$out_dir/success.log" \
  >/dev/null 2>&1
status=$?
set -e
if (( status != 0 )); then
  echo "FAIL: a logged build exited $status, expected 0" >&2
  fail=1
fi
if ! grep -q '^exit     : 0$' "$out_dir/success.log" 2>/dev/null; then
  echo "FAIL: the log does not record 'exit     : 0'" >&2
  fail=1
fi
if ! grep -q '^upstream : https://github.com/zitzhen/patchsplit$' "$out_dir/success.log" 2>/dev/null; then
  echo "FAIL: the log does not name the upstream repository" >&2
  fail=1
fi

echo "--- a pinned ref must be resolved, built and recorded in the log"
# The log wrapper re-executes the script without a log, so the ref spec has to
# travel as an argument; a wrapper that dropped it would build the default branch
# while the log claimed the tag. The stub answers the two git calls the
# resolution makes: `ls-remote` (peeled and plain ref lines) and `-C ... rev-parse`.
cat >"$stub_dir/git" <<'EOF'
#!/usr/bin/env bash
pinned=abcdef0123456789abcdef0123456789abcdef01
case "$1" in
  ls-remote)
    printf '%s\trefs/tags/v1.0.0^{}\n' "$pinned"
    printf '%s\trefs/tags/v1.0.0\n' "$pinned"
    exit 0
    ;;
  -C)
    echo "$pinned"
    exit 0
    ;;
esac
dest="${!#}"; mkdir -p "$dest/debian"; exit 0
EOF
chmod +x "$stub_dir/git"
mkdir -p "$out_dir/ref-debs"
set +e
PATH="$stub_dir:$PATH" bash "$script" \
  "https://github.com/zitzhen/patchsplit" "$out_dir/ref-debs" \
  "$out_dir/ref.log" "tag=v1.0.0" >/dev/null 2>&1
status=$?
set -e
if (( status != 0 )); then
  echo "FAIL: a build pinned to a tag exited $status, expected 0" >&2
  fail=1
fi
if ! grep -q '^request  : tag=v1.0.0$' "$out_dir/ref.log" 2>/dev/null; then
  echo "FAIL: the log does not record the requested ref" >&2
  fail=1
fi
if ! grep -q '^ref      : v1.0.0$' "$out_dir/ref.log" 2>/dev/null; then
  echo "FAIL: the log does not record the resolved ref" >&2
  fail=1
fi
if ! grep -q '^source   : abcdef0123456789abcdef0123456789abcdef01$' \
     "$out_dir/ref.log" 2>/dev/null; then
  echo "FAIL: the log does not record the commit that was packaged" >&2
  fail=1
fi

echo "--- a failing build must still leave a log that says why"
set +e
bash "$script" "https://example.com/not-github" "$out_dir/log-fail-debs" \
  "$out_dir/failure.log" >/dev/null 2>&1
status=$?
set -e
if (( status != 1 )); then
  echo "FAIL: a logged invalid URL exited $status, expected 1" >&2
  fail=1
fi
if ! grep -q '^exit     : 1$' "$out_dir/failure.log" 2>/dev/null; then
  echo "FAIL: the failure log does not record 'exit     : 1'" >&2
  fail=1
fi
if grep -qi 'unbound variable' "$out_dir/failure.log"; then
  echo "FAIL: the logged build aborted with 'unbound variable'" >&2
  fail=1
fi

echo "--- the cleanup trap must not leak a scratch directory"
cat >"$stub_dir/git" <<'EOF'
#!/usr/bin/env bash
# Only emulate what build-deb.sh asks for. An unscoped stub would also answer its
# `git -C <dir> rev-parse HEAD` call by creating a directory literally named HEAD
# in the working tree, which is how this test once littered the repository root.
if [[ "$1" == "-C" ]]; then
  echo "0123456789abcdef0123456789abcdef01234567"
  exit 0
fi
dest="${!#}"; mkdir -p "$dest/debian"; exit 0
EOF
chmod +x "$stub_dir/git"
before="$(tmp_dirs)"
PATH="$stub_dir:$PATH" bash "$script" \
  "https://github.com/zitzhen/patchsplit" "$out_dir/leak-debs" >/dev/null 2>&1 || true
after="$(tmp_dirs)"
if (( after > before )); then
  echo "FAIL: the cleanup trap leaked a temporary directory ($before -> $after)" >&2
  fail=1
fi

echo "--- target architecture argument collects both <arch> and all .deb outputs"
cat >"$stub_dir/dpkg-buildpackage" <<'EOF'
#!/usr/bin/env bash
: > "../fake_1.0_arm64.deb"
: > "../fake-data_1.0_all.deb"
EOF
chmod +x "$stub_dir/dpkg-buildpackage"
mkdir -p "$out_dir/arm64-debs"
arm64_log="$out_dir/arm64.log"
if ! PATH="$stub_dir:$PATH" bash "$script" \
     "https://github.com/zitzhen/patchsplit" "$out_dir/arm64-debs" "$arm64_log" "" "arm64" \
     >/dev/null 2>&1; then
  echo "FAIL: arm64 build should succeed" >&2
  fail=1
fi
if [[ ! -f "$out_dir/arm64-debs/fake_1.0_arm64.deb" || ! -f "$out_dir/arm64-debs/fake-data_1.0_all.deb" ]]; then
  echo "FAIL: arm64 build must collect both _arm64.deb and _all.deb" >&2
  fail=1
fi
if ! grep -q '^arch     : arm64$' "$arm64_log" 2>/dev/null; then
  echo "FAIL: arm64 log must record 'arch     : arm64'" >&2
  fail=1
fi

if (( fail != 0 )); then
  exit 1
fi

echo "PASS: build-deb.sh reports success, failure and cleanup correctly"
