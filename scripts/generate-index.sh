#!/usr/bin/env bash
# Generate Apache-style directory indexes (index.html) for a published tree so
# that the repository root and every subdirectory can be browsed over HTTP.
set -euo pipefail

if [[ $# -lt 1 || $# -gt 2 ]]; then
  echo "Usage: generate-index.sh <publish-root> [footer]" >&2
  exit 1
fi

if [[ ! -d "$1" ]]; then
  echo "Error: publish root not found: $1" >&2
  exit 1
fi

publish_root="$(cd "$1" && pwd -P)"
footer="${2:-zhento-Software-Source}"

export LC_ALL=C

# Bash 5.2+ expands "&" in a ${var//pat/repl} replacement to the matched text,
# which would corrupt every HTML entity below; restore the historic behaviour.
shopt -u patsub_replacement 2>/dev/null || true

# Escape the characters that are significant in HTML text and attributes.
html_escape() {
  local s="$1"
  s="${s//&/&amp;}"
  s="${s//</&lt;}"
  s="${s//>/&gt;}"
  s="${s//\"/&quot;}"
  s="${s//\'/&#39;}"
  printf '%s' "$s"
}

# Percent-encode the characters that would otherwise break a relative URL.
url_escape() {
  local s="$1"
  s="${s//%/\%25}"
  s="${s// /\%20}"
  s="${s//#/\%23}"
  s="${s//\?/\%3F}"
  s="${s//&/\%26}"
  s="${s//</\%3C}"
  s="${s//>/\%3E}"
  s="${s//\"/\%22}"
  s="${s//\'/\%27}"
  s="${s//+/\%2B}"
  printf '%s' "$s"
}

# Render the human-readable size of a regular file; directories report "-".
format_size() {
  local bytes="$1"
  awk -v b="$bytes" 'BEGIN {
    split("K M G T", unit, " ")
    if (b < 1024) { printf "%d\n", b; exit }
    i = 0
    while (b >= 1024 && i < 4) { b /= 1024; i++ }
    printf "%.1f%s\n", b, unit[i]
  }'
}

# Emit one <tr> for a single directory entry.
render_row() {
  local dir="$1" name="$2"
  local href label kind size modified

  if [[ -d "$dir/$name" ]]; then
    href="$(url_escape "$name")/"
    label="$(html_escape "$name")/"
    kind="dir"
    size="-"
    modified="$(date -u -r "$dir/$name" '+%Y-%m-%d %H:%M' 2>/dev/null || printf '%s' '-')"
  else
    href="$(url_escape "$name")"
    label="$(html_escape "$name")"
    kind="file"
    size="$(format_size "$(wc -c <"$dir/$name")")"
    modified="$(date -u -r "$dir/$name" '+%Y-%m-%d %H:%M' 2>/dev/null || printf '%s' '-')"
  fi

  printf '      <tr class="%s"><td class="name"><a href="%s">%s</a></td><td class="date">%s</td><td class="size">%s</td></tr>\n' \
    "$kind" "$href" "$label" "$modified" "$size"
}

# Write the index for one directory. $1 is the absolute path, $2 the URL path
# relative to the publish root (empty for the root itself).
write_index() {
  local dir="$1" rel="$2"
  local index="$dir/index.html"
  local dirs=() files=()
  local entry name

  shopt -s nullglob
  for entry in "$dir"/*; do
    [[ -e "$entry" ]] || continue
    name="${entry##*/}"
    # Never index a half-written index left behind by an interrupted run.
    [[ "$name" == "index.html" ]] && continue
    if [[ -d "$entry" ]]; then
      dirs+=("$name")
    else
      files+=("$name")
    fi
  done
  shopt -u nullglob

  local title_path="/"
  [[ -n "$rel" ]] && title_path="/$rel/"

  {
    printf '<!DOCTYPE html>\n'
    printf '<html lang="en">\n'
    printf '<head>\n'
    printf '<meta charset="utf-8">\n'
    printf '<meta name="viewport" content="width=device-width, initial-scale=1">\n'
    # Tint the browser UI to match the scheme the reader's system prefers. A
    # browser that ignores the media attribute falls back to the first tag, which
    # is the light background, so the light page keeps its old address-bar colour.
    printf '<meta name="theme-color" content="#fff" media="(prefers-color-scheme: light)">\n'
    printf '<meta name="theme-color" content="#0d1117" media="(prefers-color-scheme: dark)">\n'
    printf '<title>Index of %s</title>\n' "$(html_escape "$title_path")"
    cat <<'CSS'
<style>
  /* Every colour is declared once as a custom property so the dark scheme below
     only has to restate the palette, never the rules that use it. Keeping the
     literals out of the rule blocks is load-bearing: a hard-coded colour there
     would survive into the dark scheme and render without enough contrast. */
  :root {
    color-scheme: light dark;
    --fg: #111;
    --bg: #fff;
    --muted: #555;
    --faint: #666;
    --link: #0645ad;
    --rule: #ddd;
  }
  @media (prefers-color-scheme: dark) {
    :root {
      --fg: #e6edf3;
      --bg: #0d1117;
      --muted: #9198a1;
      --faint: #8b949e;
      --link: #4493f8;
      --rule: #30363d;
    }
  }
  body { margin: 0 auto; max-width: 60rem; padding: 1.5rem 1rem 3rem;
         font-family: "Helvetica Neue", Arial, "Noto Sans", sans-serif;
         color: var(--fg); background: var(--bg); }
  h1 { font-size: clamp(1.6rem, 5vw, 2.4rem); margin: 0 0 1.5rem; word-break: break-word; }
  table { width: 100%; border-collapse: collapse; }
  th { text-align: left; font-weight: 600; padding: .35rem .5rem;
       border-bottom: 1px solid var(--rule); }
  td { padding: .3rem .5rem; vertical-align: bottom; }
  td.date, td.size { color: var(--muted); font-size: .85rem; white-space: nowrap; }
  td.size { text-align: right; }
  td.date { text-align: right; }
  th.size { text-align: right; }
  a { color: var(--link); text-decoration: none; }
  a:hover, a:focus { text-decoration: underline; }
  tr.dir td.name a::before { content: "\1F4C1\00a0"; }
  tr.file td.name a::before { content: "\1F4C4\00a0"; }
  tr.parent td.name a::before { content: "\2191\00a0"; }
  footer { margin-top: 2rem; padding-top: 1rem; border-top: 1px solid var(--rule);
           color: var(--faint); font-size: .8rem; }
</style>
CSS
    printf '</head>\n<body>\n'
    printf '<h1>Index of %s</h1>\n' "$(html_escape "$title_path")"
    printf '<table>\n'
    printf '  <thead><tr><th>Name</th><th class="date">Last modified</th><th class="size">Size</th></tr></thead>\n'
    printf '  <tbody>\n'
    if [[ -n "$rel" ]]; then
      printf '      <tr class="parent"><td class="name"><a href="../">Parent Directory</a></td><td class="date">-</td><td class="size">-</td></tr>\n'
    fi
    if (( ${#dirs[@]} > 0 )); then
      while IFS= read -r name; do
        render_row "$dir" "$name"
      done < <(printf '%s\n' "${dirs[@]}" | sort)
    fi
    if (( ${#files[@]} > 0 )); then
      while IFS= read -r name; do
        render_row "$dir" "$name"
      done < <(printf '%s\n' "${files[@]}" | sort)
    fi
    if (( ${#dirs[@]} == 0 && ${#files[@]} == 0 )); then
      printf '      <tr><td class="name" colspan="3"><em>This directory is empty.</em></td></tr>\n'
    fi
    printf '  </tbody>\n'
    printf '</table>\n'
    printf '<footer>%s</footer>\n' "$(html_escape "$footer")"
    printf '</body>\n</html>\n'
  } >"$index"
}

echo "Generating directory indexes under $publish_root" >&2

index_count=0
while IFS= read -r -d '' dir; do
  rel="${dir#"$publish_root"}"
  rel="${rel#/}"
  write_index "$dir" "$rel"
  index_count=$((index_count + 1))
done < <(find "$publish_root" -type d -print0 | sort -z)

echo "Wrote $index_count index.html file(s)" >&2
