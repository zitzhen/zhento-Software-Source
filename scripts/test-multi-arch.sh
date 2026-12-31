#!/usr/bin/env bash
# Tests for ARM64 toggle parsing, build matrix expansion, PR diff detection,
# and multi-architecture APT repository indexing.
set -euo pipefail

repo_root="$(cd -- "$(dirname -- "$0")/.." && pwd -P)"
parse="$repo_root/scripts/parse-software-list.sh"
select="$repo_root/scripts/select-software.sh"
expand="$repo_root/scripts/expand-build-matrix.sh"
diff_list="$repo_root/scripts/diff-software-list.sh"
publish="$repo_root/scripts/publish-repo.sh"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

# --- 1. Software.list arm64=true/false parsing -----------------------------

manifest="$tmp/Software.list"
cat > "$manifest" <<'LIST'
# Comment line
https://github.com/zitzhen/patchsplit arm64=true
https://github.com/zitzhen/GitTune#tag=v1.6.2 arm64=true   # inline comment # extra hash
https://github.com/zitzhen/BlockIDE#tag=v1.0.5-3 arm64=false
https://github.com/zitzhen/calamares-settings-zhento       # omitted defaults to false
LIST

parsed="$("$parse" "$manifest" 2>/dev/null)"
python3 - "$parsed" <<'PY' || fail "parse-software-list.sh did not parse arm64 flags correctly"
import json, sys

items = json.loads(sys.argv[1])
assert items == [
    {"url": "https://github.com/zitzhen/patchsplit", "ref": "", "arm64": True},
    {"url": "https://github.com/zitzhen/GitTune", "ref": "tag=v1.6.2", "arm64": True},
    {"url": "https://github.com/zitzhen/BlockIDE", "ref": "tag=v1.0.5-3", "arm64": False},
    {"url": "https://github.com/zitzhen/calamares-settings-zhento", "ref": "", "arm64": False},
], items
PY

# Invalid flags and duplicate flags must be rejected.
for bad in \
  'https://github.com/zitzhen/patchsplit arm64=yes' \
  'https://github.com/zitzhen/patchsplit arm64=1' \
  'https://github.com/zitzhen/patchsplit arm=true' \
  'https://github.com/zitzhen/patchsplit arm64=true arm64=false'; do
  if "$parse" <(printf '%s\n' "$bad") >/dev/null 2>&1; then
    fail "invalid option line must be rejected: $bad"
  fi
done

# Conflicting arm64 flags on duplicate URL must be rejected.
conflict="$tmp/conflict.list"
cat > "$conflict" <<'LIST'
https://github.com/zitzhen/patchsplit arm64=true
https://github.com/zitzhen/patchsplit arm64=false
LIST
if "$parse" "$conflict" >/dev/null 2>&1; then
  fail "conflicting arm64 flags for the same URL must be rejected"
fi

# select-software.sh must preserve the arm64 flag.
selected="$("$select" "$manifest" "https://github.com/zitzhen/GitTune,https://github.com/zitzhen/BlockIDE" 2>/dev/null)"
python3 - "$selected" <<'PY' || fail "select-software.sh must preserve arm64 flags"
import json, sys
items = json.loads(sys.argv[1])
assert items == [
    {"url": "https://github.com/zitzhen/GitTune", "ref": "tag=v1.6.2", "arm64": True},
    {"url": "https://github.com/zitzhen/BlockIDE", "ref": "tag=v1.0.5-3", "arm64": False},
], items
PY

# --- 2. expand-build-matrix.sh ---------------------------------------------

expanded="$("$expand" "$selected")"
python3 - "$expanded" <<'PY' || fail "expand-build-matrix.sh produced wrong matrix"
import json, sys
items = json.loads(sys.argv[1])
assert items == [
    {"url": "https://github.com/zitzhen/GitTune", "ref": "tag=v1.6.2", "arch": "amd64", "runner": "ubuntu-latest"},
    {"url": "https://github.com/zitzhen/GitTune", "ref": "tag=v1.6.2", "arch": "arm64", "runner": "ubuntu-26.04-arm"},
    {"url": "https://github.com/zitzhen/BlockIDE", "ref": "tag=v1.0.5-3", "arch": "amd64", "runner": "ubuntu-latest"},
], items
PY

# --- 3. diff-software-list.sh ----------------------------------------------

git_repo="$tmp/gitrepo"
mkdir -p "$git_repo"
git -C "$git_repo" init -q
git -C "$git_repo" config user.name "Test"
git -C "$git_repo" config user.email "test@example.com"
git -C "$git_repo" config commit.gpgsign false
cat > "$git_repo/Software.list" <<'LIST'
https://github.com/zitzhen/patchsplit
https://github.com/zitzhen/GitTune#tag=v1.0.0 arm64=true
https://github.com/zitzhen/BlockIDE
LIST
git -C "$git_repo" add Software.list
git -C "$git_repo" commit -q -m "base"

# Flip patchsplit to arm64=true, bump GitTune ref, add calamares-settings-zhento with arm64=true, leave BlockIDE unchanged.
cat > "$git_repo/Software.list" <<'LIST'
https://github.com/zitzhen/patchsplit arm64=true
https://github.com/zitzhen/GitTune#tag=v2.0.0 arm64=true
https://github.com/zitzhen/BlockIDE
https://github.com/zitzhen/calamares-settings-zhento arm64=true
LIST

diff_out="$(cd "$git_repo" && "$diff_list" HEAD Software.list 2>/dev/null)"
python3 - "$diff_out" <<'PY' || fail "diff-software-list.sh produced unexpected build matrix"
import json, sys
items = json.loads(sys.argv[1])
assert items == [
    {"url": "https://github.com/zitzhen/patchsplit", "ref": "", "arch": "arm64", "runner": "ubuntu-26.04-arm"},
    {"url": "https://github.com/zitzhen/GitTune", "ref": "tag=v2.0.0", "arch": "amd64", "runner": "ubuntu-latest"},
    {"url": "https://github.com/zitzhen/GitTune", "ref": "tag=v2.0.0", "arch": "arm64", "runner": "ubuntu-26.04-arm"},
    {"url": "https://github.com/zitzhen/calamares-settings-zhento", "ref": "", "arch": "amd64", "runner": "ubuntu-latest"},
    {"url": "https://github.com/zitzhen/calamares-settings-zhento", "ref": "", "arch": "arm64", "runner": "ubuntu-26.04-arm"},
], items
PY

# --- 4. publish-repo.sh multi-arch indexing --------------------------------

if command -v dpkg-deb >/dev/null && command -v dpkg-scanpackages >/dev/null; then
  stub_bin="$tmp/stub-bin"
  mkdir -p "$stub_bin"
  if ! command -v apt-ftparchive >/dev/null; then
    cat > "$stub_bin/apt-ftparchive" <<'STUB'
#!/usr/bin/env bash
arch_field=""
prev=""
for arg in "$@"; do
  if [[ "$prev" == "-o" && "$arg" == APT::FTPArchive::Release::Architectures=* ]]; then
    arch_field="${arg#APT::FTPArchive::Release::Architectures=}"
  fi
  prev="$arg"
done
printf 'Origin: ZIT Studio\nSuite: stable\nArchitectures: %s\n' "$arch_field"
STUB
    chmod +x "$stub_bin/apt-ftparchive"
  fi
  export PATH="$stub_bin:$PATH"

  export GNUPGHOME="$tmp/gnupg"
  mkdir -p "$GNUPGHOME"
  chmod 700 "$GNUPGHOME"
  gpg --batch --pinentry-mode loopback --passphrase '' \
    --quick-gen-key 'zhento-Software-Source multi-arch test' ed25519 sign 1d >/dev/null 2>&1 \
    || fail "could not generate test GPG key"
  fpr="$(gpg --batch --with-colons --list-secret-keys \
    | awk -F: '$1 == "fpr" { print $10; exit }')"

  make_deb() {
    local out_dir="$1" pkg="$2" ver="$3" arch="$4"
    local root
    root="$(mktemp -d)"
    mkdir -p "$root/DEBIAN"
    chmod 0755 "$root/DEBIAN"
    cat > "$root/DEBIAN/control" <<CONTROL
Package: $pkg
Version: $ver
Architecture: $arch
Maintainer: Test <test@example.com>
Description: test package
CONTROL
    mkdir -p "$out_dir"
    dpkg-deb --build "$root" "$out_dir/${pkg}_${ver}_${arch}.deb" >/dev/null 2>&1
    rm -rf "$root"
  }

  # 4a. amd64-only artifacts -> only binary-amd64 is published.
  arts_amd64="$tmp/arts-amd64"
  repo_amd64="$tmp/repo-amd64"
  make_deb "$arts_amd64" patchsplit 1.0 amd64
  "$publish" "$arts_amd64" "$repo_amd64" "$fpr" >/dev/null 2>&1 \
    || fail "amd64-only publish failed"
  test -f "$repo_amd64/dists/stable/main/binary-amd64/Packages" \
    || fail "binary-amd64/Packages missing"
  test ! -d "$repo_amd64/dists/stable/main/binary-arm64" \
    || fail "binary-arm64 must not be created when no arm64 debs exist"
  grep -qx 'Architectures: amd64' "$repo_amd64/dists/stable/Release" \
    || fail "Release must declare Architectures: amd64"

  # 4b. amd64 + arm64 + all artifacts -> separate per-arch indexes, shared all.
  arts_multi="$tmp/arts-multi"
  repo_multi="$tmp/repo-multi"
  make_deb "$arts_multi" patchsplit 1.0 amd64
  make_deb "$arts_multi" patchsplit 1.0 arm64
  make_deb "$arts_multi" onlyamd 1.0 amd64
  make_deb "$arts_multi" common-data 1.0 all
  "$publish" "$arts_multi" "$repo_multi" "$fpr" >/dev/null 2>&1 \
    || fail "multi-arch publish failed"

  amd64_pkgs="$repo_multi/dists/stable/main/binary-amd64/Packages"
  arm64_pkgs="$repo_multi/dists/stable/main/binary-arm64/Packages"
  test -f "$amd64_pkgs" || fail "binary-amd64/Packages missing in multi-arch publish"
  test -f "$arm64_pkgs" || fail "binary-arm64/Packages missing in multi-arch publish"

  grep -qx 'Architectures: amd64 arm64' "$repo_multi/dists/stable/Release" \
    || fail "Release must declare Architectures: amd64 arm64"

  # binary-amd64 must contain amd64 and all packages, never arm64.
  grep -qx 'Package: onlyamd' "$amd64_pkgs" || fail "onlyamd missing from binary-amd64"
  grep -qx 'Package: common-data' "$amd64_pkgs" || fail "common-data missing from binary-amd64"
  ! grep -qx 'Architecture: arm64' "$amd64_pkgs" || fail "arm64 package leaked into binary-amd64"

  # binary-arm64 must contain arm64 and all packages, never amd64.
  grep -qx 'Package: patchsplit' "$arm64_pkgs" || fail "patchsplit missing from binary-arm64"
  grep -qx 'Package: common-data' "$arm64_pkgs" || fail "common-data missing from binary-arm64"
  ! grep -qx 'Package: onlyamd' "$arm64_pkgs" || fail "amd64-only package leaked into binary-arm64"
  ! grep -qx 'Architecture: amd64' "$arm64_pkgs" || fail "amd64 package leaked into binary-arm64"
else
  echo "Skipping publish-repo.sh integration test (dpkg-scanpackages/apt-ftparchive not installed)" >&2
fi

echo "PASS: multi-architecture support behaves as expected"
