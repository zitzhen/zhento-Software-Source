#!/usr/bin/env bash
# Tests for the log repository mirror and its per-run releases.
#
# Two things here are easy to get wrong and expensive to discover in production:
# a release that is published before its assets are uploaded (the log repository
# has immutable releases, so the upload is then rejected with HTTP 422), and an
# asset name carrying a '+' from a Debian version, which a query string would
# decode as a space. Both are pinned below with a stub curl that records the
# order and the content type of every request.
set -euo pipefail

repo_root="$(cd -- "$(dirname -- "$0")/.." && pwd -P)"
cd "$repo_root"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

# --- staging one run into the log repository ------------------------------
git init -q "$tmp/logrepo"
printf '# seed\n' >"$tmp/logrepo/README.md"

mkdir -p "$tmp/logs"
printf 'run a\n' >"$tmp/logs/zitzhen-patchsplit.log"
./scripts/stage-log-repo.sh "$tmp/logrepo" "$tmp/logs" 2026-12-01-46640252167 >/dev/null 2>&1
test -f "$tmp/logrepo/2026-12-01-46640252167/zitzhen-patchsplit.log" \
  || fail "the log was not staged into the run directory"

mkdir -p "$tmp/logs2"
printf 'run b\n' >"$tmp/logs2/zitzhen-calamares.log"
./scripts/stage-log-repo.sh "$tmp/logrepo" "$tmp/logs2" 2026-12-02-47000000000 >/dev/null 2>&1

SOURCE_REPO=zitzhen/zhento-Software-Source APT_REPO_URL=https://apt.zhento.zitzhen.cn \
  ./scripts/render-log-readme.sh "$tmp/logrepo" zitzhen/ZSS-build-History >/dev/null 2>&1
grep -q '2026-12-02-47000000000' "$tmp/logrepo/README.md" || fail "the README lost the newer run"
grep -q '2026-12-01-46640252167' "$tmp/logrepo/README.md" || fail "the README lost the older run"
grep -q 'zitzhen/zhento-Software-Source' "$tmp/logrepo/README.md" \
  || fail "the README must name the source repository"
grep -q 'apt.zhento.zitzhen.cn' "$tmp/logrepo/README.md" \
  || fail "the README must name the public apt URL"
head -n 1 <(grep -o '2026-[0-9-]*' "$tmp/logrepo/README.md" | sort -u -r) \
  | grep -q '2026-12-02-47000000000' || fail "the README index must be newest first"

# Path traversal and malformed run directories must be rejected: the name becomes
# a directory in a public git repository.
./scripts/stage-log-repo.sh "$tmp/logrepo" "$tmp/logs" ../escape 2>/dev/null \
  && fail "a traversing run directory must be rejected"
./scripts/stage-log-repo.sh "$tmp/logrepo" "$tmp/logs" latest 2>/dev/null \
  && fail "a non-run-directory name must be rejected"

# --- release guards -------------------------------------------------------
./scripts/publish-log-release.sh 'bad/slug/here' 2026-12-01-1 /tmp tok 2>/dev/null \
  && fail "a malformed repository slug must be rejected"
./scripts/publish-log-release.sh owner/repo not-a-run-dir /tmp tok 2>/dev/null \
  && fail "a malformed run directory must be rejected"
./scripts/publish-log-release.sh owner/repo 2026-12-01-1 /tmp '' 2>/dev/null \
  && fail "an empty token must be rejected"
./scripts/publish-log-release.sh owner/repo 2026-12-01-1 /nonexistent-checkout tok 2>/dev/null \
  && fail "a missing checkout must be rejected"
mkdir -p "$tmp/rel/2026-12-01-1"
printf 'a\n' >"$tmp/rel/2026-12-01-1/pkg.log"
# An explicit but missing package directory is a caller mistake: the run must fail
# rather than publish a release that silently lacks its .deb.
./scripts/publish-log-release.sh owner/repo 2026-12-01-1 "$tmp/rel" tok \
  "$tmp/no-such-debs" 2>/dev/null \
  && fail "an explicit but missing package directory must be rejected"
./scripts/publish-log-release.sh owner/repo 2026-12-01-1 "$tmp/rel" tok a b 2>/dev/null \
  && fail "too many arguments must be rejected"

# --- asset upload order and content types ---------------------------------
mkdir -p "$tmp/debs" "$tmp/bin"
printf 'b\n' >"$tmp/rel/2026-12-01-1/pkg2.log"
# A '+' in the version is the case that a query string would mangle.
printf 'deb\n' >"$tmp/debs/pkg_1.0+git1_amd64.deb"

cat >"$tmp/bin/curl" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$CURL_CALLS"
out=""
wfmt=""
prev=""
bodyfile=""
ctype=""
for arg in "$@"; do
  [[ "$prev" == "-o" ]] && out="$arg"
  [[ "$prev" == "-w" ]] && wfmt="$arg"
  [[ "$prev" == "--data-binary" ]] && bodyfile="${arg#@}"
  # The header value itself contains a space ("text/plain; charset=utf-8"), so it
  # is taken whole from the argument rather than matched with a [^ ]* pattern.
  [[ "$prev" == "-H" && "$arg" == Content-Type:* ]] && ctype="${arg#Content-Type: }"
  prev="$arg"
done
if [[ -n "$bodyfile" ]]; then
  printf 'Content-Type: %s BODY: %s\n' \
    "$ctype" "$(head -n 1 "$bodyfile" 2>/dev/null)" >> "$CURL_CALLS.assets"
fi
# Keep the JSON body of the release creation so its text can be asserted on.
case "$*" in
  *"-X POST"*"/releases"*)
    for arg in "$@"; do
      [[ "$prev" == "--data" ]] && printf '%s' "$arg" > "$CURL_CALLS.create"
      prev="$arg"
    done
    ;;
esac
body='{}'
status="200"
case "$*" in
  *"/releases/tags/"*) exit 22 ;;
  *"-X POST"*"/releases"*) body='{"id": 555, "draft": true}' ;;
  *"/assets?per_page"*) body='[]' ;;
  *"uploads.github.com"*) body='{"id": 7}' ;;
  *"-X PATCH"*) body='{"id": 555, "draft": false}' ;;
esac
if [[ -n "$out" ]]; then
  printf '%s' "$body" > "$out"
  [[ "$wfmt" == '%{http_code}' ]] && printf '%s' "$status"
else
  printf '%s\n' "$body"
fi
STUB
chmod +x "$tmp/bin/curl"

export CURL_CALLS="$tmp/calls.log"
: >"$CURL_CALLS"
SOURCE_REPO=zitzhen/zhento-Software-Source APT_REPO_URL=https://apt.zhento.zitzhen.cn \
  PATH="$tmp/bin:$PATH" ./scripts/publish-log-release.sh \
  owner/repo 2026-12-01-1 "$tmp/rel" tok "$tmp/debs" >/dev/null 2>&1

create_line="$(grep -n 'api.github.com/repos/owner/repo/releases$' "$CURL_CALLS" \
  | head -1 | cut -d: -f1)"
first_upload="$(grep -n 'uploads.github.com' "$CURL_CALLS" | head -1 | cut -d: -f1)"
test -n "$create_line" || fail "no draft release was created"
test -n "$first_upload" || fail "no asset was uploaded"
test "$create_line" -lt "$first_upload" \
  || fail "the draft release must be created before any asset upload"

# Two logs plus one package.
test "$(grep -c 'uploads.github.com' "$CURL_CALLS")" -eq 3 \
  || fail "every log and every package must be uploaded"
# Publishing is the last call, and the only request that flips draft to false.
test "$(wc -l <"$CURL_CALLS")" -eq "$(grep -n '"draft": false' "$CURL_CALLS" | cut -d: -f1)" \
  || fail "the release must be published last"

grep -q 'name=pkg_1.0%2Bgit1_amd64.deb' "$CURL_CALLS" \
  || fail "a '+' in the asset name must be percent-encoded"
grep -q 'Content-Type: application/vnd.debian.binary-package BODY: deb' "$CURL_CALLS.assets" \
  || fail "a package must be uploaded as a Debian binary package"
grep -q 'Content-Type: text/plain; charset=utf-8 BODY: a' "$CURL_CALLS.assets" \
  || fail "a log must be uploaded as text/plain"
test ! -e "$tmp/rel/2026-12-01-1/pkg_1.0+git1_amd64.deb" \
  || fail "the package must not be copied into the log repository tree"

# The body must send a reader back to the run and to the browsable copy; both are
# configurable, so a stray hard-coded URL would be a silent misdirection.
grep -q 'zitzhen/zhento-Software-Source/actions/runs/' "$CURL_CALLS.create" \
  || fail "the release body must link the source repository's run"
grep -q 'apt.zhento.zitzhen.cn/log/2026-12-01-1/' "$CURL_CALLS.create" \
  || fail "the release body must link the browsable log copy"

# An already published release is left alone: it is immutable, so patching it
# would fail and re-uploading its assets is impossible.
cat >"$tmp/bin/curl" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$CURL_CALLS"
case "$*" in
  *"/releases/tags/"*) echo '{"id": 555, "draft": false, "immutable": true}' ;;
  *) echo '{}' ;;
esac
STUB
chmod +x "$tmp/bin/curl"
: >"$CURL_CALLS"
PATH="$tmp/bin:$PATH" ./scripts/publish-log-release.sh \
  owner/repo 2026-12-01-1 "$tmp/rel" tok "$tmp/debs" >/dev/null 2>&1
test "$(wc -l <"$CURL_CALLS")" -eq 1 \
  || fail "a published release must not be modified"

# Calling without a package directory still works, for logs alone.
cat >"$tmp/bin/curl" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$CURL_CALLS"
out=""
wfmt=""
prev=""
for arg in "$@"; do
  [[ "$prev" == "-o" ]] && out="$arg"
  [[ "$prev" == "-w" ]] && wfmt="$arg"
  prev="$arg"
done
body='{}'
case "$*" in
  *"/releases/tags/"*) exit 22 ;;
  *"-X POST"*"/releases"*) body='{"id": 555, "draft": true}' ;;
  *"/assets?per_page"*) body='[]' ;;
  *"uploads.github.com"*) body='{"id": 7}' ;;
esac
if [[ -n "$out" ]]; then
  printf '%s' "$body" > "$out"
  [[ "$wfmt" == '%{http_code}' ]] && printf '200'
else
  printf '%s\n' "$body"
fi
STUB
chmod +x "$tmp/bin/curl"
: >"$CURL_CALLS"
PATH="$tmp/bin:$PATH" ./scripts/publish-log-release.sh \
  owner/repo 2026-12-01-1 "$tmp/rel" tok >/dev/null 2>&1
test "$(grep -c 'uploads.github.com' "$CURL_CALLS")" -eq 2 \
  || fail "a logs-only release must upload exactly the logs"

# --- the token script must fail closed ------------------------------------
env -u APP_KEY ./scripts/github-app-token.sh 6025852 188263074 2>/dev/null \
  && fail "a missing APP_KEY must fail instead of emitting an empty token"
APP_KEY=x ./scripts/github-app-token.sh not-a-number 188263074 2>/dev/null \
  && fail "a non-numeric app id must be rejected"
APP_KEY=x ./scripts/github-app-token.sh 6025852 not-a-number 2>/dev/null \
  && fail "a non-numeric installation id must be rejected"

echo "PASS: the log repository mirror and its releases behave as expected"
