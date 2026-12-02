#!/usr/bin/env bash
# Mint a GitHub App installation token and print it on stdout.
#
# The token is scoped to the installations of the app and expires within an hour,
# which is what the log repository push and release steps need. The private key and
# the resulting token are never written to disk or echoed.
set -euo pipefail

if [[ $# -ne 2 ]]; then
  echo "Usage: github-app-token.sh <app-id> <installation-id>" >&2
  echo "  The private key is read from the APP_KEY environment variable." >&2
  exit 1
fi

app_id="$1"
installation_id="$2"

if [[ -z "${APP_KEY:-}" ]]; then
  echo "Error: APP_KEY is not set" >&2
  exit 1
fi

if [[ ! "$app_id" =~ ^[0-9]+$ ]]; then
  echo "Error: invalid app id: $app_id" >&2
  exit 1
fi
if [[ ! "$installation_id" =~ ^[0-9]+$ ]]; then
  echo "Error: invalid installation id: $installation_id" >&2
  exit 1
fi

tmp_dir="$(mktemp -d)"
trap 'rm -rf "$tmp_dir"' EXIT

key_file="$tmp_dir/app.pem"
# APP_KEY may hold the PEM with normalized newlines or escaped \n sequences,
# depending on how the secret was pasted.
printf '%s\n' "$APP_KEY" >"$key_file"
if ! grep -q '^-----BEGIN' "$key_file"; then
  printf '%b\n' "$APP_KEY" >"$key_file"
fi
chmod 600 "$key_file"

b64url() {
  # base64url without padding, as required by the JWT spec.
  openssl base64 -A | tr '+/' '-_' | tr -d '='
}

now="$(date +%s)"
# GitHub rejects a JWT whose iat is in the future or older than 10 minutes.
iat="$((now - 60))"
exp="$((now + 540))"

header="$(printf '{"alg":"RS256","typ":"JWT"}' | b64url)"
payload="$(printf '{"iat":%s,"exp":%s,"iss":"%s"}' "$iat" "$exp" "$app_id" | b64url)"
signature="$(printf '%s.%s' "$header" "$payload" \
  | openssl dgst -sha256 -sign "$key_file" -binary | b64url)"
jwt="$header.$payload.$signature"

response="$(curl -fsS -X POST \
  -H 'Accept: application/vnd.github+json' \
  -H "Authorization: Bearer $jwt" \
  "https://api.github.com/app/installations/$installation_id/access_tokens")"

token="$(printf '%s' "$response" \
  | python3 -c 'import json,sys; print(json.load(sys.stdin).get("token",""))')"

if [[ -z "$token" ]]; then
  echo "Error: the installation token response did not contain a token" >&2
  exit 1
fi

printf '%s\n' "$token"
