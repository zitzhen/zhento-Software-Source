#!/usr/bin/env bash
# Guard against shell-level mistakes in the workflow's build step.
#
# This exists because `${matrix.url#...}` was once written inline in the `run:`
# block. GitHub substitutes ${{ matrix.url }} and hands the result to bash, so
# "${matrix.url#https://github.com/}" became a parameter expansion on a variable
# that does not exist, failing with "bad substitution" and breaking every build.
# The workflow text is now extracted and executed here so that class of mistake
# is caught before it reaches a real CI run.
set -euo pipefail

if [[ $# -lt 1 || $# -gt 4 ]]; then
  echo "Usage: test-workflow-build-step.sh <workflow.yml> [matrix-url] [matrix-ref] [matrix-arch]" >&2
  exit 1
fi

workflow="$1"
matrix_url="${2:-https://github.com/zitzhen/patchsplit}"
# The ref the manifest pins for this entry, empty for the default branch.
matrix_ref="${3:-}"
matrix_arch="${4:-amd64}"

if [[ ! -f "$workflow" ]]; then
  echo "Error: workflow not found: $workflow" >&2
  exit 1
fi

repo_root="$(cd -- "$(dirname -- "$0")/.." && pwd -P)"

tmp_dir="$(mktemp -d)"
trap 'rm -rf "$tmp_dir"' EXIT

# Pull the run block out of the YAML without needing a YAML parser.
python3 - "$workflow" >"$tmp_dir/step.sh" <<'PY'
import re
import sys

lines = open(sys.argv[1]).read().splitlines()
start = next(i for i, l in enumerate(lines) if l.strip() == "- name: Build the binary package")

# Collect the block scalar that follows `run: |`.
body = []
seen_run = False
indent = None
for line in lines[start + 1:]:
    if not seen_run:
        if line.strip() == "run: |":
            seen_run = True
        continue
    if not line.strip():
        body.append("")
        continue
    current = len(line) - len(line.lstrip())
    if indent is None:
        indent = current
    if current < indent:
        break
    body.append(line[indent:])

print("\n".join(body))
PY

# GitHub substitutes the expression before bash ever sees the script.
sed -i "s|\${{ matrix.url }}|${matrix_url}|g" "$tmp_dir/step.sh"
sed -i "s|\${{ matrix.ref }}|${matrix_ref}|g" "$tmp_dir/step.sh"
sed -i "s|\${{ matrix.arch }}|${matrix_arch}|g" "$tmp_dir/step.sh"

if grep -q '\${{' "$tmp_dir/step.sh"; then
  echo "FAIL: an unsubstituted \${{ ... }} expression remains in the run block:" >&2
  grep -n '\${{' "$tmp_dir/step.sh" >&2
  exit 1
fi

# Every matrix URL must survive the shell and produce a usable log path.
mkdir -p "$tmp_dir/runner_temp/logs" "$tmp_dir/bin"
cat >"$tmp_dir/bin/fake-build" <<'EOF'
#!/usr/bin/env bash
printf 'BUILD url=%s out=%s log=%s ref=%s arch=%s\n' "$1" "$2" "$3" "${4:-}" "${5:-}"
EOF
chmod +x "$tmp_dir/bin/fake-build"

# Replace the real invocation with the fake one.
sed -i 's|\./scripts/build-deb\.sh "|"'"$tmp_dir"'/bin/fake-build" "|g' \
  "$tmp_dir/step.sh"

# The log path must be rooted at RUNNER_TEMP, not at the filesystem root:
# an unset RUNNER_TEMP would silently write to "/logs/...".
output="$tmp_dir/output.txt"
if ! ( cd "$repo_root" && RUNNER_TEMP="$tmp_dir/runner_temp" bash -e "$tmp_dir/step.sh" ) >"$output" 2>&1; then
  cat "$output" >&2
  echo "FAIL: the workflow build step does not run under bash" >&2
  exit 1
fi
cat "$output"

if ! grep -q "log=$tmp_dir/runner_temp/logs/.*-${matrix_arch}\.log " "$output"; then
  echo "FAIL: the log path is not rooted at RUNNER_TEMP with arch suffix '${matrix_arch}'" >&2
  exit 1
fi

# The ref and arch must reach the build script as their own arguments.
if ! grep -q "ref=$matrix_ref arch=$matrix_arch$" "$output"; then
  echo "FAIL: ref '$matrix_ref' and arch '$matrix_arch' did not reach build-deb.sh as arguments" >&2
  grep 'BUILD ' "$output" >&2
  exit 1
fi

echo "PASS: build step runs cleanly for $matrix_url (ref='$matrix_ref', arch='$matrix_arch')"
