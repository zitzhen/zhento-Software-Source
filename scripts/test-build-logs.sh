#!/usr/bin/env bash
# Tests for the per-run build log layout.
#
# The published logs live under /log/<date>-<run-id>/, are listed from /log/, and
# must keep older runs browsable while never overwriting a per-run index. The
# names come from an upstream URL and end up as path components in a public
# bucket, so every rejection path is pinned here too.
set -euo pipefail

repo_root="$(cd -- "$(dirname -- "$0")/.." && pwd -P)"
cd "$repo_root"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

fail=0
check() {
  local description="$1"
  shift
  if "$@"; then
    echo "ok: $description"
  else
    echo "FAIL: $description" >&2
    fail=1
  fi
}
rejects() {
  local description="$1"
  shift
  if "$@" 2>/dev/null; then
    echo "FAIL: $description did not fail" >&2
    fail=1
  else
    echo "ok: $description is rejected"
  fi
}

# --- log file names -------------------------------------------------------
check "a plain URL becomes owner-repo.log" \
  test "$(./scripts/log-file-name.sh https://github.com/zitzhen/patchsplit)" = \
  "zitzhen-patchsplit.log"
check "a trailing .git is normalized away" \
  test "$(./scripts/log-file-name.sh https://github.com/zitzhen/patchsplit.git)" = \
  "zitzhen-patchsplit.log"
check "a trailing slash is accepted" \
  test "$(./scripts/log-file-name.sh https://github.com/zitzhen/patchsplit/)" = \
  "zitzhen-patchsplit.log"
check "an architecture suffix is appended for amd64" \
  test "$(./scripts/log-file-name.sh https://github.com/zitzhen/patchsplit amd64)" = \
  "zitzhen-patchsplit-amd64.log"
check "an architecture suffix is appended for arm64" \
  test "$(./scripts/log-file-name.sh https://github.com/zitzhen/patchsplit arm64)" = \
  "zitzhen-patchsplit-arm64.log"
rejects "a non-GitHub URL" ./scripts/log-file-name.sh https://example.com/a/b
rejects "a URL without a repository" ./scripts/log-file-name.sh https://github.com/onlyowner
rejects "an invalid architecture" ./scripts/log-file-name.sh https://github.com/zitzhen/patchsplit ../bad

# --- run directory names --------------------------------------------------
check "a run id and a date make the directory name" \
  test "$(./scripts/log-run-dir.sh 46640252167 2026-12-01)" = "2026-12-01-46640252167"
check "an ISO timestamp is reduced to its date" \
  test "$(./scripts/log-run-dir.sh 42 2026-12-01T11:50:08Z)" = "2026-12-01-42"
# The workflow passes no date: the clock inside the script is the only source,
# because the context field it used to pass does not exist and expanded to "".
check "a run id alone uses today in UTC" \
  test "$(./scripts/log-run-dir.sh 46640252167)" = "$(date -u '+%Y-%m-%d')-46640252167"
rejects "an empty run id" ./scripts/log-run-dir.sh ""
rejects "a run id with a path traversal" ./scripts/log-run-dir.sh ../../etc
rejects "a non-numeric run id" ./scripts/log-run-dir.sh abc
rejects "an impossible month" ./scripts/log-run-dir.sh 42 2026-13-99
rejects "an impossible day" ./scripts/log-run-dir.sh 42 2026-02-31
check "a leap day is a real date" ./scripts/log-run-dir.sh 42 2024-02-29 >/dev/null

# --- staging logs into the published tree ---------------------------------
mkdir -p "$tmp/logs" "$tmp/repo"
printf 'run a\n' >"$tmp/logs/zitzhen-patchsplit.log"

check "a log lands in log/<run-dir>/" \
  ./scripts/collect-logs.sh "$tmp/logs" "$tmp/repo" 2026-12-01-46640252167
check "the log file exists where it was collected" \
  test -f "$tmp/repo/log/2026-12-01-46640252167/zitzhen-patchsplit.log"
rejects "a run directory with a path traversal" \
  ./scripts/collect-logs.sh "$tmp/logs" "$tmp/repo" ../escape
rejects "an empty run directory name" \
  ./scripts/collect-logs.sh "$tmp/logs" "$tmp/repo" ""

./scripts/generate-index.sh "$tmp/repo" test >/dev/null 2>&1
check "the root index lists log/" grep -q 'href="log/"' "$tmp/repo/index.html"
check "the per-run index lists its log" \
  grep -q 'zitzhen-patchsplit.log' \
  "$tmp/repo/log/2026-12-01-46640252167/index.html"

# --- rebuilding the /log/ listing ----------------------------------------
./scripts/stage-log-index.sh "$tmp/logindex" \
  2026-11-29-46000000000 2026-12-01-46640252167 >/dev/null 2>&1
check "the listing keeps an older run" \
  grep -q '2026-11-29-46000000000/' "$tmp/logindex/index.html"
check "the listing includes the current run" \
  grep -q '2026-12-01-46640252167/' "$tmp/logindex/index.html"
check "the listing calls itself /log/" \
  grep -q '<title>Index of /log/</title>' "$tmp/logindex/index.html"
check "the listing links back to the repository root" \
  grep -q 'href="../">Parent Directory' "$tmp/logindex/index.html"
# Only the top-level index is emitted: syncing a per-run "empty directory" index
# over the real one used to blank every published run.
check "the listing does not emit a per-run index" \
  test ! -e "$tmp/logindex/2026-12-01-46640252167/index.html"

if (( fail != 0 )); then
  exit 1
fi
echo "PASS: build logs are named, staged and listed as expected"
