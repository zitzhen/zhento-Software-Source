#!/usr/bin/env bash
# Tests for the optional repository filter of the publish workflow.
#
# Covers scripts/select-software.sh (the input validation) and
# scripts/merge-artifacts.sh (keeping published packages in the index when only
# part of the manifest is rebuilt).
set -euo pipefail

repo_root="$(cd -- "$(dirname -- "$0")/.." && pwd -P)"
select="$repo_root/scripts/select-software.sh"
merge="$repo_root/scripts/merge-artifacts.sh"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

# Count the URLs in the JSON matrix printed on stdout, ignoring the log lines the
# scripts write to stderr.
matrix_urls() {
  python3 -c 'import json,sys; print("\n".join(i["url"] for i in json.load(sys.stdin)))'
}

# --- select-software.sh ----------------------------------------------------

list="$tmp/Software.list"
cat > "$list" <<'LIST'
# A comment line.
https://github.com/zitzhen/patchsplit
https://github.com/zitzhen/GitTune
https://github.com/zitzhen/kzhento-installer-prompt
LIST

# An empty input keeps the previous behaviour: every listed entry is built.
out="$("$select" "$list" "" 2>/dev/null)"
test "$(printf '%s\n' "$out" | matrix_urls | wc -l)" -eq 3 \
  || fail "an empty filter must select every entry"
printf '%s\n' "$out" | matrix_urls | grep -qx 'https://github.com/zitzhen/GitTune' \
  || fail "an empty filter must keep the listed URLs"

# A single URL selects exactly that repository.
out="$("$select" "$list" "https://github.com/zitzhen/GitTune" 2>/dev/null)"
test "$(printf '%s\n' "$out" | matrix_urls)" = "https://github.com/zitzhen/GitTune" \
  || fail "a single URL must select one repository"

# Commas separate entries; spaces around them are ignored and the manifest order
# wins over the order they were typed in.
out="$("$select" "$list" " https://github.com/zitzhen/kzhento-installer-prompt , https://github.com/zitzhen/patchsplit " 2>/dev/null)"
test "$(printf '%s\n' "$out" | matrix_urls | paste -sd, -)" = \
  "https://github.com/zitzhen/patchsplit,https://github.com/zitzhen/kzhento-installer-prompt" \
  || fail "the matrix must follow manifest order"

# A trailing .git or / is normalised, matching the manifest rules.
out="$("$select" "$list" "https://github.com/zitzhen/patchsplit.git" 2>/dev/null)"
test "$(printf '%s\n' "$out" | matrix_urls)" = "https://github.com/zitzhen/patchsplit" \
  || fail "a trailing .git must be normalised"
out="$("$select" "$list" "https://github.com/zitzhen/patchsplit/" 2>/dev/null)"
test "$(printf '%s\n' "$out" | matrix_urls)" = "https://github.com/zitzhen/patchsplit" \
  || fail "a trailing slash must be normalised"

# Full-width commas and ideographic commas are accepted: the field is typed by
# hand in the Actions UI, where a Chinese input method produces them.
out="$("$select" "$list" "https://github.com/zitzhen/patchsplit，https://github.com/zitzhen/GitTune" 2>/dev/null)"
test "$(printf '%s\n' "$out" | matrix_urls | wc -l)" -eq 2 \
  || fail "full-width commas must separate entries"
out="$("$select" "$list" "https://github.com/zitzhen/patchsplit、https://github.com/zitzhen/GitTune" 2>/dev/null)"
test "$(printf '%s\n' "$out" | matrix_urls | wc -l)" -eq 2 \
  || fail "ideographic commas must separate entries"

# Brackets around the whole value are optional sugar, dropped by a shell that
# strips the value, so they must not change the result.
out="$("$select" "$list" "[https://github.com/zitzhen/patchsplit, https://github.com/zitzhen/GitTune]" 2>/dev/null)"
test "$(printf '%s\n' "$out" | matrix_urls | wc -l)" -eq 2 \
  || fail "surrounding brackets must be ignored"

# Repeated URLs select the repository once.
out="$("$select" "$list" "https://github.com/zitzhen/GitTune,https://github.com/zitzhen/GitTune" 2>/dev/null)"
test "$(printf '%s\n' "$out" | matrix_urls | wc -l)" -eq 1 \
  || fail "a repeated URL must be selected once"

# A repository that is not listed must fail the run instead of building it, and
# must not fall back to building everything.
if ! error="$("$select" "$list" "https://github.com/not/listed" 2>&1 >/dev/null)"; then
  :
else
  fail "an unlisted repository must be rejected"
fi
printf '%s\n' "$error" | grep -q 'not listed' \
  || fail "the rejection must say the repository is not listed"

# One bad entry rejects the whole input: a partial build would silently skip a
# package the operator asked for.
if ! error="$("$select" "$list" "https://github.com/zitzhen/GitTune,https://github.com/not/listed" 2>&1 >/dev/null)"; then
  :
else
  fail "a mixed input containing an unlisted repository must be rejected"
fi
printf '%s\n' "$error" | grep -q 'https://github.com/not/listed' \
  || fail "the rejection must name the offending entry"

# Anything that is not a GitHub repository URL is rejected too, so a typo such as
# an owner-only URL cannot be mistaken for a listed repository.
for bad in "not-a-url" "https://github.com/onlyowner" "https://gitlab.com/a/b"; do
  if "$select" "$list" "$bad" >/dev/null 2>&1; then
    fail "malformed entry must be rejected: $bad"
  fi
done

# A missing manifest is an error rather than an empty matrix.
if "$select" "$tmp/absent.list" "" >/dev/null 2>&1; then
  fail "a missing Software.list must be rejected"
fi

# --- merge-artifacts.sh ----------------------------------------------------

make_deb() {
  # make_deb <output-dir> <package> <version> [arch] -> creates the .deb
  local out_dir="$1" package="$2" version="$3" arch="${4:-amd64}"
  local root
  root="$(mktemp -d)"
  mkdir -p "$root/DEBIAN"
  chmod 0755 "$root/DEBIAN"
  cat > "$root/DEBIAN/control" <<CONTROL
Package: $package
Version: $version
Architecture: $arch
Maintainer: Test <test@example.com>
Description: test package
CONTROL
  mkdir -p "$out_dir"
  dpkg-deb --build "$root" "$out_dir/${package}_${version}_${arch}.deb" >/dev/null 2>&1
  rm -rf "$root"
}

built="$tmp/built"
published="$tmp/published/pool/main/g/gittune"
mkdir -p "$built" "$published"

# This run rebuilt gittune for amd64; the pool still holds an older amd64
# gittune, an arm64 gittune, and the packages that were not rebuilt.
make_deb "$built" gittune 2.0 amd64 >/dev/null
make_deb "$published" gittune 1.0 amd64 >/dev/null
make_deb "$published" gittune 1.0 arm64 >/dev/null
make_deb "$published" patchsplit 1.4 amd64 >/dev/null
make_deb "$published" patchsplit 1.3 amd64 >/dev/null
make_deb "$published" patchsplit 1.4 arm64 >/dev/null
make_deb "$published" ddm-sync 0.9 all >/dev/null

"$merge" "$built" "$tmp/published/pool" >/dev/null 2>"$tmp/merge.log"

# The rebuilt amd64 package replaces its published amd64 version, while the
# published arm64 package of the same name is preserved.
test -f "$built/gittune_2.0_amd64.deb" || fail "the rebuilt package must be kept"
test ! -e "$built/gittune_1.0_amd64.deb" \
  || fail "the superseded version of a rebuilt package must be dropped"
test -f "$built/gittune_1.0_arm64.deb" \
  || fail "an unrebuilt architecture of a rebuilt package must be preserved"
# Unrebuilt packages are preserved across architectures so the index still lists them.
test -f "$built/patchsplit_1.4_amd64.deb" || fail "unrebuilt amd64 packages must be preserved"
test -f "$built/patchsplit_1.4_arm64.deb" || fail "unrebuilt arm64 packages must be preserved"
test -f "$built/ddm-sync_0.9_all.deb" || fail "unrebuilt arch-all packages must be preserved"
# Only the newest published version is preserved, as in a full rebuild.
test ! -e "$built/patchsplit_1.3_amd64.deb" \
  || fail "only the newest published version of a package may be preserved"

grep -q 'Preserved 4 previously published package' "$tmp/merge.log" \
  || fail "the merge must report how many packages it preserved"

# A missing published tree (first ever publish) is not an error.
mkdir -p "$tmp/fresh"
make_deb "$tmp/fresh" patchsplit 1.4 >/dev/null
"$merge" "$tmp/fresh" "$tmp/absent" >/dev/null 2>&1 \
  || fail "a missing published tree must not fail the run"
test "$(find "$tmp/fresh" -name '*.deb' | wc -l)" -eq 1 \
  || fail "a missing published tree must leave the artifacts untouched"

# An empty artifacts directory is an error: publishing nothing would empty the
# index, which is exactly what this script exists to prevent.
mkdir -p "$tmp/empty"
if "$merge" "$tmp/empty" "$tmp/published/pool" >/dev/null 2>&1; then
  fail "an empty artifacts directory must be rejected"
fi
if "$merge" "$tmp/absent" "$tmp/published/pool" >/dev/null 2>&1; then
  fail "a missing artifacts directory must be rejected"
fi
if "$merge" >/dev/null 2>&1; then
  fail "the script must require both arguments"
fi

# --- workflow wiring -------------------------------------------------------

# The publish workflow must expose the optional input and route it to the
# selection script; the build matrix alone previously came from the manifest.
workflow="$repo_root/.github/workflows/publish-apt.yml"
python3 - "$workflow" <<'PY'
import sys
import yaml

doc = yaml.safe_load(open(sys.argv[1]))
dispatch = doc[True]["workflow_dispatch"]
inputs = dispatch.get("inputs") or {}
assert "repositories" in inputs, "workflow_dispatch must declare a repositories input"
assert inputs["repositories"]["required"] is False, "the input must be optional"

steps = {step.get("name"): step for step in doc["jobs"]["prepare"]["steps"]}
parse = steps["Build the package matrix"]
assert "select-software.sh" in parse["run"], \
    "the matrix must come from select-software.sh, which validates the input"
assert parse["env"]["REPOSITORIES"] == "${{ inputs.repositories }}", \
    "the input must be passed as an environment variable, not spliced into the script"
assert "filtered=true" in parse["run"], \
    "the prepare job must report whether the matrix is a partial rebuild"
outputs = doc["jobs"]["prepare"]["outputs"]
assert "filtered" in outputs, "the filtered flag must be a prepare job output"

publish_steps = {step.get("name"): step for step in doc["jobs"]["publish"]["steps"]}
restore = publish_steps["Restore the packages already published"]
assert restore["if"] == "needs.prepare.outputs.filtered == 'true'", \
    "restoring published packages must only happen for a filtered run"
assert "merge-artifacts.sh" in restore["run"], \
    "the restore step must merge published packages into the artifacts"
assert "prepare" in doc["jobs"]["publish"]["needs"], \
    "publish must list prepare in needs to read the filtered flag"
PY

echo "PASS: repository filter and artifact merge behave as expected"
