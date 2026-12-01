#!/usr/bin/env bash
# desc: __DESC__
# usage: __NAME__ [--parallel N] [--dry-run] <target>
# deps: none
#
# Contract: see AGENTS.md "Script contract". tools/lint.sh checks it.

set -euo pipefail

NAME="__NAME__"

usage() {
    cat <<EOF
Usage: $NAME [--parallel N] [--dry-run] <target>

__DESC__

Arguments:
  target        What to act on.

Options:
  --parallel N  Run N jobs at once. Default: 8
  --dry-run     Show what would happen. Change nothing.
  -h, --help    Show this help.
EOF
}

die() { echo "$NAME: $*" >&2; exit 1; }
usage_error() { echo "$NAME: $*" >&2; usage >&2; exit 2; }
log() { echo "$*" >&2; }

# Fails unless the flag in $1 has a value in $2. Call it directly, not in $( ), so the exit stops the script.
need_value() {
    [[ $# -ge 2 && -n "$2" && "$2" != --* ]] || usage_error "$1 needs a value"
}

# Fails with an install hint if a command is missing. List the same commands in "# deps:".
need() {
    command -v "$1" >/dev/null 2>&1 || die "missing dependency '$1'. Run tools/doctor.sh for install hints."
}

main() {
    local dry_run=0 parallel=8
    local -a args=()

    while [[ $# -gt 0 ]]; do
        case "$1" in
            -h|--help) usage; exit 0 ;;
            --parallel) need_value "$@"; parallel="$2"; shift 2 ;;
            --dry-run) dry_run=1; shift ;;
            --) shift; args+=("$@"); break ;;
            -*) usage_error "unknown option: $1" ;;
            *) args+=("$1"); shift ;;
        esac
    done

    [[ ${#args[@]} -eq 1 ]] || usage_error "expected 1 argument, got ${#args[@]}"
    local target="${args[0]}"
    [[ "$parallel" =~ ^[1-9][0-9]*$ ]] || usage_error "--parallel must be a positive integer"

    # need some_command

    if [[ $dry_run -eq 1 ]]; then
        log "dry run: would act on $target with $parallel jobs"
        exit 0
    fi

    # Results go to stdout. Progress goes to stderr through log.
    echo "$target"
}

main "$@"
