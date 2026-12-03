#!/usr/bin/env bash
# Resolve a ref spec from Software.list into a concrete upstream ref and commit.
#
# Software.list entries may carry a fragment that pins what gets built instead of
# silently following the upstream default branch:
#
#   https://github.com/owner/repo#tag=v1.5.1    an exact tag
#   https://github.com/owner/repo#latest-tag    the newest stable tag
#   https://github.com/owner/repo#branch=dev    an exact branch
#
# Prints two tab-separated fields on stdout:
#
#   <ref-to-clone>	<commit-sha>
#
# The first field is what `git clone --branch` accepts (a bare tag or branch name,
# not a full ref name). The second is the commit the ref points at right now, so
# the caller can record exactly what was built: resolving a moving ref such as
# `latest-tag` twice can legitimately produce different commits, and a build log
# that only names the tag cannot tell them apart.
#
# Usage: resolve-upstream-ref.sh <upstream-url> <ref-spec>
set -euo pipefail

if [[ $# -ne 2 ]]; then
  echo "Usage: resolve-upstream-ref.sh <upstream-url> <ref-spec>" >&2
  echo "  ref-spec: latest-tag | tag=<name> | branch=<name>" >&2
  exit 1
fi

upstream_url="$1"
spec="$2"

# The URL is passed to git as a quoted argument, so this is not about shell
# injection: it rejects a value that git would read as an option, and keeps the
# usages printed above honest. build-deb.sh has already validated the strict
# GitHub form of the URL before calling here.
if [[ -z "$upstream_url" ]]; then
  echo "Error: empty upstream URL" >&2
  exit 1
fi
if [[ "$upstream_url" == -* ]]; then
  echo "Error: upstream URL must not start with '-': $upstream_url" >&2
  exit 1
fi
if [[ "$upstream_url" =~ [[:space:]] ]]; then
  echo "Error: upstream URL must not contain whitespace: $upstream_url" >&2
  exit 1
fi

# Tag and branch names that git itself allows, minus anything that could be
# mistaken for a path or an option by the callers that echo this value.
name_re='^[A-Za-z0-9][A-Za-z0-9._/@+-]*$'

# A prerelease tag is not what "the latest tag" means for a package repository:
# shipping a -rc or -beta build to apt users because it sorts highest would be a
# silent downgrade in quality. The pattern is deliberately conservative and only
# demotes names that clearly mark themselves as prereleases.
prerelease_re='(^|[-._])(alpha|beta|rc|pre|preview|dev|devel|snapshot|canary|nightly)([0-9]|[-._]|$)'

# Every remote call happens here so a network failure is reported once, in the
# same way, instead of as an opaque empty result.
ls_remote() {
  if ! git ls-remote "$@"; then
    echo "Error: could not reach $upstream_url" >&2
    return 1
  fi
}

# Tag refs, newest version first, with the *commit* each tag points at.
#
# An annotated tag points at a tag object, not at a commit: `ls-remote` reports the
# tag object's SHA on the plain refs/tags/<name> line and the commit's SHA on the
# peeled refs/tags/<name>^{} line. Recording the tag object would name a commit
# that does not exist in the upstream history, so the peeled line wins whenever
# the remote provides one. `--refs` cannot be used here because it is exactly what
# suppresses those peeled lines; `--sort=-v:refname` orders by version rather than
# by the date the ref happened to be written.
tags_newest_first() {
  ls_remote --tags --sort=-v:refname "$upstream_url" \
    | awk '
      {
        sha = $1
        ref = $2
        peeled = (ref ~ /\^\{\}$/)
        if (peeled) {
          sub(/\^\{\}$/, "", ref)
          commit[ref] = sha
          order[++n] = ref
          next
        }
        if (!(ref in order_seen)) {
          order_seen[ref] = 1
          order[++n] = ref
        }
        plain[ref] = sha
      }
      END {
        for (i = 1; i <= n; i++) {
          ref = order[i]
          sha = (ref in commit) ? commit[ref] : plain[ref]
          name = ref
          sub(/^refs\/tags\//, "", name)
          printf "%s\t%s\n", sha, name
        }
      }'
}

resolve_latest_tag() {
  local lines line sha name stable=""
  local skipped=0

  lines="$(tags_newest_first)"
  if [[ -z "$lines" ]]; then
    echo "Error: $upstream_url has no tags; cannot resolve 'latest-tag'" >&2
    echo "Hint: pin an explicit tag with #tag=<name>, or drop the ref to build" >&2
    echo "      the default branch." >&2
    return 1
  fi

  while IFS=$'\t' read -r sha name; do
    [[ -z "$name" ]] && continue
    if [[ "${name,,}" =~ $prerelease_re ]]; then
      skipped=$(( skipped + 1 ))
      continue
    fi
    stable="$name"
    STABLE_SHA="$sha"
    break
  done <<< "$lines"

  # A repository that only ever tags prereleases is still buildable; falling back
  # to the newest tag keeps the entry usable instead of failing every publish.
  if [[ -z "$stable" ]]; then
    IFS=$'\t' read -r sha name <<< "$(printf '%s\n' "$lines" | head -n 1)"
    echo "Warning: every tag of $upstream_url looks like a prerelease; using $name" >&2
    printf '%s\t%s\n' "$name" "$sha"
    return 0
  fi

  if (( skipped > 0 )); then
    echo "Note: ignored $skipped prerelease tag(s) when resolving latest-tag" >&2
  fi
  printf '%s\t%s\n' "$stable" "$STABLE_SHA"
}

resolve_named() {
  # resolve_named <kind> <name> : kind is tag or branch
  local kind="$1" name="$2" ref_prefix sha

  if [[ ! "$name" =~ $name_re ]]; then
    echo "Error: invalid $kind name in '$spec': $name" >&2
    echo "Hint: expected a name like v1.5.1 or main." >&2
    return 1
  fi

  case "$kind" in
    tag) ref_prefix="refs/tags/" ;;
    branch) ref_prefix="refs/heads/" ;;
  esac

  # Asking for an exact ref is a request for a specific thing: if the upstream
  # does not have it, fail instead of quietly building something else.
  #
  # The peeled "^{}" line is requested too, and preferred: for an annotated tag the
  # plain line carries the tag object's SHA, which is not a commit and would be
  # reported as "source" even though no such commit exists. An exact branch never
  # has a peeled line, so the same query works for both kinds.
  local output commit_sha tag_sha
  if [[ "$kind" == tag ]]; then
    output="$(ls_remote "$upstream_url" "${ref_prefix}${name}" "${ref_prefix}${name}^{}")"
    commit_sha="$(sed -n 's|^\([0-9a-f]*\)[[:space:]]*refs/tags/.*\^{}$|\1|p' <<< "$output" | head -n 1)"
    tag_sha="$(sed -n 's|^\([0-9a-f]*\)[[:space:]]*refs/tags/[^^]*$|\1|p' <<< "$output" | head -n 1)"
    sha="${commit_sha:-$tag_sha}"
  else
    sha="$(ls_remote "$upstream_url" "${ref_prefix}${name}" \
      | sed -n 's|^\([0-9a-f]*\).*|\1|p' | head -n 1)"
  fi
  if [[ -z "$sha" ]]; then
    echo "Error: $upstream_url has no $kind named '$name'" >&2
    return 1
  fi
  printf '%s\t%s\n' "$name" "$sha"
}

case "$spec" in
  '')
    echo "Error: empty ref spec" >&2
    exit 1
    ;;
  latest-tag)
    resolve_latest_tag
    ;;
  tag=?*)
    resolve_named tag "${spec#tag=}"
    ;;
  branch=?*)
    resolve_named branch "${spec#branch=}"
    ;;
  *)
    echo "Error: unknown ref spec: $spec" >&2
    echo "Expected one of: latest-tag | tag=<name> | branch=<name>" >&2
    exit 1
    ;;
esac
