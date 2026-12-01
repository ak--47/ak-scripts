#!/usr/bin/env bash
# Check scripts in bin/ against the contract in AGENTS.md.
# Usage: tools/lint.sh [bin/<name>.sh ...]    (default: every bin/*.sh)
# Exit: 0 all pass, 1 any failure.

set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT" || exit 1

case "${1:-}" in
    -h|--help) sed -n '2,4s/^# //p' "$0"; exit 0 ;;
esac

if [[ $# -gt 0 ]]; then
    files=("$@")
else
    files=(bin/*.sh)
fi

# Portable timeout: GNU timeout or gtimeout if present, else perl alarm.
run_with_timeout() {
    local secs="$1"; shift
    if command -v timeout >/dev/null 2>&1; then timeout "$secs" "$@"
    elif command -v gtimeout >/dev/null 2>&1; then gtimeout "$secs" "$@"
    else perl -e 'alarm shift; exec @ARGV' "$secs" "$@"
    fi
}

have_shellcheck=0
command -v shellcheck >/dev/null 2>&1 && have_shellcheck=1

failures=0
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT

for f in "${files[@]}"; do
    f="${f#"$ROOT"/}"   # accept absolute paths inside the repo
    errs=()
    name="$(basename "$f" .sh)"

    [[ -f "$f" ]] || { echo "FAIL $f: not a file"; failures=$((failures + 1)); continue; }
    [[ "$name" =~ ^[a-z0-9_]+$ ]] || errs+=("name must match [a-z0-9_]+")
    [[ -x "$f" ]] || errs+=("not executable (chmod +x)")

    shebang="$(head -n 1 "$f")"
    case "$shebang" in
        '#!/usr/bin/env bash'|'#!/bin/bash') shell=bash ;;
        '#!/usr/bin/env zsh'|'#!/bin/zsh') shell=zsh ;;
        *) shell=""; errs+=("shebang must be #!/usr/bin/env bash (got: $shebang)") ;;
    esac

    # Header keys must sit in the first comment block.
    header="$(sed -n '2,15p' "$f")"
    for key in desc usage deps; do
        grep -qE "^# $key: .+" <<<"$header" || errs+=("missing '# $key:' header line near the top")
    done

    if [[ -n "$shell" ]] && ! "$shell" -n "$f" 2>"$scratch/syntax"; then
        errs+=("syntax error: $(head -n 1 "$scratch/syntax")")
    fi

    if [[ $have_shellcheck -eq 1 && "$shell" == bash ]]; then
        if ! shellcheck -S error "$f" >"$scratch/sc" 2>&1; then
            errs+=("shellcheck errors: run 'shellcheck -S error $f'")
        fi
    fi

    if grep -nE '/Users/[A-Za-z]' "$f" >"$scratch/paths"; then
        errs+=("absolute home path, use \$HOME: $(head -n 1 "$scratch/paths")")
    fi

    # Help must exit 0 and print to stdout. Only run it when the script mentions --help,
    # so a script without help handling is never executed for real.
    if grep -q -- '--help' "$f"; then
        if ! (cd "$scratch" && run_with_timeout 10 "$ROOT/$f" --help >"$scratch/help" 2>/dev/null </dev/null); then
            errs+=("'--help' did not exit 0")
        elif [[ ! -s "$scratch/help" ]]; then
            errs+=("'--help' printed nothing to stdout")
        fi
    else
        errs+=("no -h/--help handling")
    fi

    if [[ ${#errs[@]} -eq 0 ]]; then
        echo "ok   $f"
    else
        failures=$((failures + 1))
        for e in "${errs[@]}"; do echo "FAIL $f: $e"; done
    fi
done

if [[ -d config ]]; then
    for ex in config/*.env.example; do
        [[ -e "$ex" ]] || continue
        if git ls-files --error-unmatch "${ex%.example}" >/dev/null 2>&1; then
            echo "FAIL ${ex%.example}: real config file is tracked by git. Remove it: git rm --cached ${ex%.example}"
            failures=$((failures + 1))
        fi
    done
fi

[[ $have_shellcheck -eq 1 ]] || echo "note: shellcheck not installed, skipped. brew install shellcheck"

echo
if [[ $failures -gt 0 ]]; then
    echo "$failures script(s) failed"
    exit 1
fi
echo "all ${#files[@]} script(s) pass"
