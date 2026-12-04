#!/usr/bin/env bash
# Table-driven tests for check-allowlist.sh. Run: bash artefact-allowlist/tests/test.sh
set -euo pipefail

check=$(cd "$(dirname "$0")/.." && pwd)/check-allowlist.sh

# One case per line: mode | strip-prefix | files | allowlist | exit | output regex | description
#   mode:      zip, dir or git (git commits the files and runs with --git-archive true);
#              raw writes a zip whose entry names are the paths exactly as given
#              (zip itself would normalise "../x"); corrupt passes a file that is
#              not a zip.
#   files:     comma-separated paths. A ".gitattributes" gets export-ignore lines
#              for docker-compose.yml and itself; "name->target" is a symlink
#              (stored as a link in a zip); every other file gets dummy content.
#   allowlist: lines separated by ";"
#   regex:     an extended regex the output must match. Every exit-0 case must also
#              print no ::error annotation.
cases=$(
    cat <<'EOF'
zip | auto | src/a.php,LICENSE,composer.json | src/;LICENSE;composer.json | 0 | artefact matches | clean zip passes
zip | auto | src/a.php,LICENSE,docker-compose.yml | src/;LICENSE | 1 | ::error.*docker-compose\.yml is in the artefact | extra file fails
zip | auto | src/a.php,LICENSE,.env | src/;LICENSE | 1 | ::error.*\.env is in the artefact | extra dotfile fails
zip | auto | src/a.php,LICENSE | src/;LICENSE;README.md | 0 | ::warning.*README\.md is in .* but not in the artefact | listed-but-missing entry warns
zip | auto | my-plugin/src/a.php,my-plugin/LICENSE | src/;LICENSE | 0 | Stripped wrapping directory my-plugin/ | wrapped zip is stripped automatically
zip | auto | my-plugin/src/a.php,my-plugin/.env | src/ | 1 | ::error.*::\.env is in the artefact | wrapped zip names unlisted entries without the wrapper
zip | none | my-plugin/src/a.php | src/ | 1 | ::error.*my-plugin/ is in the artefact | strip-prefix none keeps the wrapper
zip | my-plugin | my-plugin/src/a.php | src/ | 0 | artefact matches | explicit strip-prefix strips the wrapper
zip | other | my-plugin/src/a.php | src/ | 2 | does not wrap | explicit strip-prefix that does not wrap is bad input
zip | auto | src/a.php,LICENSE,.release-allowlist | src/;LICENSE | 1 | ::error.*\.release-allowlist is in the artefact | allowlist shipped in the artefact fails
dir | auto | src/a.php,LICENSE | src/;LICENSE | 0 | artefact matches | directory artefact passes
dir | auto | src/a.php,LICENSE,tests/t.php | src/;LICENSE | 1 | ::error.*tests/ is in the artefact | directory artefact with an extra directory fails
git | auto | src/a.php,LICENSE,docker-compose.yml,.gitattributes | src/;LICENSE | 0 | artefact matches | git-archive honours export-ignore
git | auto | src/a.php,LICENSE,docker-compose.yml | src/;LICENSE | 1 | ::error.*docker-compose\.yml is in the artefact | git-archive without export-ignore fails
zip | auto | src/a.php,LICENSE | # Shipped to merchants;;  src/   # plugin code;LICENSE; | 0 | artefact matches | comments and blank lines are ignored
zip | auto | src/a.php | src/* | 2 | exact top-level names | globs in the allowlist are bad input
zip | auto | src/a.php | src/a.php | 2 | exact top-level names | nested paths in the allowlist are bad input
raw | auto | -n | LICENSE | 1 | ::error.*::-n is in the artefact | entry named like an echo flag fails
raw | auto | -e,LICENSE | -e;LICENSE | 0 | artefact matches | allowlist entry named like an echo flag matches
raw | auto | ../LICENSE | LICENSE | 2 | escapes its root | a .. wrapper is bad input, not stripped
raw | none | src/a.php,src/../.env | src/ | 2 | escapes its root: src/\.\./\.env | a .. inside a listed directory is bad input
raw | none | src/a.php,/etc/passwd | src/ | 2 | escapes its root: /etc/passwd | an absolute path is bad input
corrupt | auto | src/a.php | src/ | 2 | not a readable zip | a corrupt zip is bad input
zip | auto | src/a.php,evil->/etc | src/ | 1 | ::error.*::evil is in the artefact | a symlink in a zip is an entry like any other
dir | auto | src/a.php,evil->/etc | src/ | 1 | ::error.*::evil is in the artefact | a symlink in a directory is an entry like any other
EOF
)

trim() {
    local s=$1
    s=${s#"${s%%[![:space:]]*}"}
    printf '%s\n' "${s%"${s##*[![:space:]]}"}"
}

# Build the artefact for one case in $1 and print the arguments that select it.
build() {
    local work=$1 mode=$2 files=$3 tree=$1/tree path
    mkdir -p "$tree"
    IFS=, read -ra paths <<<"$files"
    case "$mode" in
    raw)
        python3 -I -c 'import sys, zipfile
with zipfile.ZipFile(sys.argv[1], "w") as z:
    for name in sys.argv[2:]:
        z.writestr(name, "dummy\n")' "$work/artefact.zip" "${paths[@]}"
        echo "--artefact $work/artefact.zip"
        return
        ;;
    corrupt)
        echo "not a zip" >"$work/artefact.zip"
        echo "--artefact $work/artefact.zip"
        return
        ;;
    esac
    for path in "${paths[@]}"; do
        if [[ "$path" == *"->"* ]]; then
            ln -s "${path#*->}" "$tree/${path%%->*}"
            continue
        fi
        mkdir -p "$tree/$(dirname "$path")"
        if [[ "$path" == .gitattributes ]]; then
            printf 'docker-compose.yml export-ignore\n.gitattributes export-ignore\n' >"$tree/$path"
        else
            echo dummy >"$tree/$path"
        fi
    done
    case "$mode" in
    zip)
        (cd "$tree" && zip -qry "$work/artefact.zip" .)
        echo "--artefact $work/artefact.zip"
        ;;
    dir) echo "--artefact $tree" ;;
    git)
        (cd "$tree" && git init -q && git add -A &&
            git -c user.name=test -c user.email=test@example.com -c core.hooksPath=/dev/null \
                -c commit.gpgsign=false commit -qm fixture)
        echo "--git-archive true"
        ;;
    esac
}

passed=0 failed=0
while IFS='|' read -r mode strip files allow code expect desc; do
    mode=$(trim "$mode") strip=$(trim "$strip") files=$(trim "$files")
    allow=$(trim "$allow") code=$(trim "$code") expect=$(trim "$expect") desc=$(trim "$desc")
    work=$(mktemp -d)
    tr ';' '\n' <<<"$allow" >"$work/allowlist"
    read -ra select <<<"$(build "$work" "$mode" "$files")"
    actual=0
    output=$(cd "$work/tree" && bash "$check" --allowlist "$work/allowlist" --strip-prefix "$strip" "${select[@]}" 2>&1) || actual=$?
    problem=
    if [[ "$actual" != "$code" ]]; then
        problem="exit $actual, want $code"
    elif ! /usr/bin/grep -Eq -- "$expect" <<<"$output"; then
        problem="output does not match: $expect"
    elif [[ "$code" == 0 ]] && /usr/bin/grep -q '^::error' <<<"$output"; then
        problem="exit 0 but printed an ::error annotation"
    fi
    if [[ -z "$problem" ]]; then
        passed=$((passed + 1))
        echo "ok   $desc"
    else
        failed=$((failed + 1))
        echo "FAIL $desc: $problem"
        mapfile -t lines <<<"$output"
        printf '     | %s\n' "${lines[@]}"
    fi
    rm -rf "$work"
done <<<"$cases"

echo "$passed passed, $failed failed"
[[ "$failed" == 0 ]]
