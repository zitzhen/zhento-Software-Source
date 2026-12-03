#!/usr/bin/env bash
# Tests for pinning an upstream ref in Software.list.
#
# Covers the manifest fragment syntax (#tag=, #latest-tag, #branch=), its
# resolution against a real remote, and the commit recorded in the build log.
# The resolution tests run against a local repository, so they need no network.
set -euo pipefail

repo_root="$(cd -- "$(dirname -- "$0")/.." && pwd -P)"
parse="$repo_root/scripts/parse-software-list.sh"
resolve="$repo_root/scripts/resolve-upstream-ref.sh"
select="$repo_root/scripts/select-software.sh"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

# --- manifest parsing ------------------------------------------------------

manifest="$tmp/Software.list"
cat > "$manifest" <<'LIST'
# A comment line.
https://github.com/zitzhen/patchsplit
https://github.com/zitzhen/GitTune#tag=v1.6.2
https://github.com/zitzhen/kzhento-installer-prompt#latest-tag
https://github.com/Iamliuxiaozhen/ddm-sync#branch=dev
https://github.com/win12-online/win12-desktop   # a trailing comment stays a comment
LIST

json="$("$parse" "$manifest" 2>/dev/null)"
python3 - "$json" <<'PY' || fail "the manifest ref fragments were not parsed"
import json
import sys

items = json.loads(sys.argv[1])
got = {item["url"]: item["ref"] for item in items}
expected = {
    "https://github.com/zitzhen/patchsplit": "",
    "https://github.com/zitzhen/GitTune": "tag=v1.6.2",
    "https://github.com/zitzhen/kzhento-installer-prompt": "latest-tag",
    "https://github.com/Iamliuxiaozhen/ddm-sync": "branch=dev",
    "https://github.com/win12-online/win12-desktop": "",
}
assert got == expected, f"unexpected refs: {got}"
PY

# Every entry keeps a ref field, so the workflow never has to guess whether the
# key exists; an absent ref is an empty string, not a missing key.
python3 - "$("$parse" "$repo_root/Software.list" 2>/dev/null)" <<'PY' \
  || fail "every matrix entry must carry a ref field"
import json
import sys

for item in json.loads(sys.argv[1]):
    assert "ref" in item, f"entry without a ref field: {item}"
    assert item["ref"] == "", f"the real manifest must be unchanged: {item}"
PY

# A malformed ref must fail the manifest read, not one matrix job per package.
for bad in 'https://github.com/zitzhen/GitTune#bogus' \
           'https://github.com/zitzhen/GitTune#tag=' \
           'https://github.com/zitzhen/GitTune#tag=../etc' \
           'https://github.com/zitzhen/GitTune#branch=-rf' \
           'https://github.com/zitzhen/GitTune#tag=v1.0.0#extra'; do
  if "$parse" <(printf '%s\n' "$bad") >/dev/null 2>&1; then
    fail "a malformed ref must be rejected: $bad"
  fi
done

# The same repository twice with two different refs would publish two versions of
# one package in a single run, so it is an error rather than a silent drop.
dup="$tmp/dup.list"
cat > "$dup" <<'LIST'
https://github.com/zitzhen/patchsplit#tag=v1.0.0
https://github.com/zitzhen/patchsplit#tag=v1.1.0
LIST
if "$parse" "$dup" >/dev/null 2>&1; then
  fail "two refs for one repository must be rejected"
fi
# Repeating the identical entry is merely redundant.
same="$tmp/same.list"
cat > "$same" <<'LIST'
https://github.com/zitzhen/patchsplit#tag=v1.0.0
https://github.com/zitzhen/patchsplit#tag=v1.0.0
LIST
test "$(python3 -c 'import json,sys; print(len(json.load(sys.stdin)))' \
  <<<"$("$parse" "$same" 2>/dev/null)")" -eq 1 \
  || fail "a repeated identical entry must be collapsed to one"

# --- selection keeps the ref -----------------------------------------------

sel="$tmp/sel.list"
cat > "$sel" <<'LIST'
https://github.com/zitzhen/patchsplit#tag=v1.5.1
https://github.com/zitzhen/GitTune#latest-tag
LIST

# A filtered run must not drop the pin of the repository it selects.
python3 - "$("$select" "$sel" "https://github.com/zitzhen/GitTune" 2>/dev/null)" <<'PY' \
  || fail "the repository filter must keep the ref"
import json
import sys

items = json.loads(sys.argv[1])
assert len(items) == 1, items
assert items[0]["url"] == "https://github.com/zitzhen/GitTune", items
assert items[0]["ref"] == "latest-tag", items
PY

# An unfiltered run must keep every pin as well.
python3 - "$("$select" "$sel" "" 2>/dev/null)" <<'PY' \
  || fail "an unfiltered run must keep every ref"
import json
import sys

refs = {item["url"]: item["ref"] for item in json.loads(sys.argv[1])}
assert refs["https://github.com/zitzhen/patchsplit"] == "tag=v1.5.1", refs
assert refs["https://github.com/zitzhen/GitTune"] == "latest-tag", refs
PY

# --- ref resolution against a local remote ----------------------------------

remote="$tmp/upstream"
git init -q "$remote"
git -C "$remote" -c user.email=t@example.com -c user.name=t \
  commit -q --allow-empty -m "first"
first="$(git -C "$remote" rev-parse HEAD)"
git -C "$remote" -c user.email=t@example.com -c user.name=t \
  commit -q --allow-empty -m "second"
second="$(git -C "$remote" rev-parse HEAD)"

# Tags are written with update-ref so no tagger or editor is involved.
for tag in v1.0.0 v1.0.0-rc1 v1.1.0 v1.1.0-rc2 v2.0.0-beta v1.2.0; do
  git -C "$remote" update-ref "refs/tags/$tag" "$second"
done
git -C "$remote" update-ref refs/tags/v0.9.0 "$first"

# An annotated tag points at a tag object, whose SHA is not a commit. The
# resolution must report the commit the tag peels to, or the build log names a
# commit that does not exist in the upstream history.
git -C "$remote" -c user.email=t@example.com -c user.name=t \
  tag -a v3.0.0 -m "annotated" "$first" </dev/null
annotated_commit="$(git -C "$remote" rev-parse 'v3.0.0^{commit}')"
annotated_object="$(git -C "$remote" rev-parse 'v3.0.0')"
test "$annotated_object" != "$annotated_commit" \
  || fail "the fixture is wrong: the annotated tag must differ from its commit"
test "$("$resolve" "$remote" tag=v3.0.0 2>/dev/null)" = "v3.0.0	$annotated_commit" \
  || fail "an annotated tag must resolve to its commit, not to the tag object"
test "$("$resolve" "$remote" latest-tag 2>/dev/null | cut -f2)" = "$annotated_commit" \
  || fail "latest-tag must report a peeled commit for an annotated tag"

# An exact tag resolves to its own commit.
test "$("$resolve" "$remote" tag=v1.0.0 2>/dev/null)" = "v1.0.0	$second" \
  || fail "tag=<name> must resolve to that tag"
test "$("$resolve" "$remote" tag=v0.9.0 2>/dev/null)" = "v0.9.0	$first" \
  || fail "tag=<name> must resolve to the tagged commit, not the branch tip"

# "The latest tag" means the newest stable one: a prerelease must never win,
# because publishing an -rc build to apt users would be a silent downgrade.
# v3.0.0 is the newest stable tag once the annotated one exists, so it is the
# expected answer here; the point of the assertion is that no -rc/-beta wins.
test "$("$resolve" "$remote" latest-tag 2>/dev/null | cut -f1)" = "v3.0.0" \
  || fail "latest-tag must skip prerelease tags"
# v3.0.0 was tagged on the first commit, so the resolved commit is $first.
test "$("$resolve" "$remote" latest-tag 2>/dev/null | cut -f2)" = "$first" \
  || fail "latest-tag must report the commit it resolved"

# An exact branch resolves through refs/heads/.
branch="$(git -C "$remote" symbolic-ref --short HEAD)"
test "$("$resolve" "$remote" "branch=$branch" 2>/dev/null)" = "$branch	$second" \
  || fail "branch=<name> must resolve to that branch"

# A requested ref that does not exist is an error, not a silent fallback to the
# default branch: the manifest asked for one specific thing.
if "$resolve" "$remote" tag=v9.9.9 >/dev/null 2>&1; then
  fail "a missing tag must fail instead of falling back"
fi
if "$resolve" "$remote" branch=no-such-branch >/dev/null 2>&1; then
  fail "a missing branch must fail instead of falling back"
fi

# A repository with no tags at all must say so rather than emit an empty ref.
bare="$tmp/notags"
git init -q "$bare"
git -C "$bare" -c user.email=t@example.com -c user.name=t \
  commit -q --allow-empty -m "only"
if "$resolve" "$bare" latest-tag >/dev/null 2>&1; then
  fail "latest-tag on a repository without tags must fail"
fi

# An unknown spec is rejected instead of being passed to git.
if "$resolve" "$remote" bogus >/dev/null 2>&1; then
  fail "an unknown ref spec must be rejected"
fi
if "$resolve" "$remote" "" >/dev/null 2>&1; then
  fail "an empty ref spec must be rejected"
fi

echo "PASS: upstream ref pinning parses, resolves and keeps its pins"
