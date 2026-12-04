#!/usr/bin/env bash
# Compare the top-level entries of a release artefact with the repo's allowlist.
#
# Usage:
#   check-allowlist.sh [--allowlist FILE] (--artefact PATH | --git-archive true)
#                      [--strip-prefix auto|none|DIR]
#
# Exit codes: 0 the artefact matches (warnings allowed), 1 the artefact holds
# unlisted entries, 2 bad input.
set -euo pipefail
export LC_ALL=C

allowlist=.release-allowlist
artefact=
git_archive=false
strip=auto

annotate() { # level title message
    local msg=${3//%/%25}
    echo "::$1 file=$allowlist,title=$2::$msg"
}
bad_input() {
    echo "::error title=artefact-allowlist::${1//%/%25}"
    exit 2
}

while [[ $# -gt 0 ]]; do
    [[ $# -ge 2 ]] || bad_input "$1 needs a value"
    case "$1" in
    --allowlist) allowlist=$2 ;;
    --artefact) artefact=$2 ;;
    --git-archive) git_archive=$2 ;;
    --strip-prefix) strip=$2 ;;
    *) bad_input "unknown argument: $1" ;;
    esac
    shift 2
done

[[ -f "$allowlist" ]] || bad_input "allowlist not found: $allowlist"
case "$git_archive" in
true)
    [[ -z "$artefact" ]] || bad_input "set artefact or git-archive, not both"
    git rev-parse --verify -q HEAD >/dev/null ||
        bad_input "git-archive needs a checkout with a HEAD commit"
    ;;
false)
    [[ -n "$artefact" ]] || bad_input "set artefact or git-archive: true"
    [[ -e "$artefact" ]] || bad_input "artefact not found: $artefact"
    [[ -d "$artefact" ]] || unzip -Z1 "$artefact" >/dev/null 2>&1 ||
        bad_input "artefact is not a readable zip: $artefact"
    ;;
*) bad_input "git-archive must be true or false, got: $git_archive" ;;
esac

# Every path in the artefact, one per line. Directories may end in "/".
list_paths() {
    if [[ "$git_archive" == true ]]; then
        git archive --format=tar HEAD | tar -tf -
    elif [[ -d "$artefact" ]]; then
        find "$artefact" -mindepth 1 \( -type d -printf '%P/\n' \) -o -printf '%P\n'
    else
        unzip -Z1 "$artefact"
    fi
}

# "src/a.php" and "src/" become "src/"; "LICENSE" stays "LICENSE".
top_level() { sed -E 's#^([^/]+)/.*#\1/#' | sort -u; }

paths=$(list_paths | sed -E 's#^\./##; /^$/d')
[[ -n "$paths" ]] || bad_input "artefact is empty"
# A ".." component or a leading "/" writes outside the install directory when
# extracted, whatever the top-level entry looks like.
escaping=$(/usr/bin/grep -E '^/|(^|/)\.\.(/|$)' <<<"$paths" || true)
[[ -z "$escaping" ]] || bad_input "artefact path escapes its root: ${escaping%%$'\n'*}"
tops=$(top_level <<<"$paths")

case "$strip" in
auto) if [[ "$tops" != *$'\n'* && "$tops" == */ ]]; then prefix=$tops; else prefix=; fi ;;
none) prefix= ;;
*) prefix=${strip%/}/ ;;
esac

if [[ -n "$prefix" ]]; then
    outside=$(awk -v p="$prefix" 'index($0, p) != 1' <<<"$paths")
    [[ -z "$outside" ]] || bad_input "strip-prefix $prefix does not wrap: ${outside%%$'\n'*}"
    paths=$(awk -v p="$prefix" '{ print substr($0, length(p) + 1) }' <<<"$paths" | sed '/^$/d')
    [[ -n "$paths" ]] || bad_input "artefact is empty under $prefix"
    tops=$(top_level <<<"$paths")
    echo "Stripped wrapping directory $prefix"
fi

# Drop CRs, comments (whole-line, or after whitespace) and blank lines.
allowed=$(sed -E 's/\r$//; s/(^|[[:space:]])#.*$//; s/^[[:space:]]+//; s/[[:space:]]+$//; /^$/d' "$allowlist" | sort -u)
invalid=$(/usr/bin/grep -E '[][*?]|/.' <<<"$allowed" || true)
[[ -z "$invalid" ]] || bad_input "allowlist entries must be exact top-level names, not globs or nested paths: ${invalid//$'\n'/, }"

# printf, not echo: echo would take an entry named -n or -e as a flag.
unlisted=$(comm -23 <(printf '%s\n' "$tops") <(printf '%s\n' "$allowed") | sed '/^$/d')
missing=$(comm -13 <(printf '%s\n' "$tops") <(printf '%s\n' "$allowed") | sed '/^$/d')

while IFS= read -r entry; do
    [[ -z "$entry" ]] || annotate warning "Listed entry missing from artefact" "$entry is in $allowlist but not in the artefact"
done <<<"$missing"
while IFS= read -r entry; do
    [[ -z "$entry" ]] || annotate error "Unlisted entry in artefact" "$entry is in the artefact but not in $allowlist"
done <<<"$unlisted"

if [[ -n "$unlisted" ]]; then
    echo "Top-level entries in the artefact but not in $allowlist: $(wc -l <<<"$unlisted")"
    exit 1
fi
echo "The artefact matches $allowlist. Top-level entries: $(wc -l <<<"$tops")"
