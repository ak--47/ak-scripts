#!/usr/bin/env bash
# Claude Code PreToolUse hook (Bash). Before any `git commit` or `git push`, run a gitleaks
# secret scan and block the command (exit 2) when it finds a secret. This repo is public.
# Scans: staged changes, unstaged changes (covers `git commit -a`), and every commit in history
# (covers pushes). Other Bash commands pass through untouched.

set -euo pipefail

cmd="$(jq -r '.tool_input.command // empty')"

# Only act on git commit / git push, including chained forms like `git add . && git commit ...`.
if ! printf '%s' "$cmd" | grep -Eq '(^|[^[:alnum:]_-])git([[:space:]]+-[^[:space:]]+([[:space:]]+[^-[:space:]][^[:space:]]*)?)*[[:space:]]+(commit|push)([[:space:]]|$)'; then
    exit 0
fi

if ! command -v gitleaks >/dev/null 2>&1; then
    echo "secret_scan hook: gitleaks is not installed, so the secret scan cannot run. Install it (brew install gitleaks) before committing or pushing in this public repo." >&2
    exit 2
fi

root="${CLAUDE_PROJECT_DIR:-$(git rev-parse --show-toplevel)}"
report=""
run() {
    local label="$1"; shift
    local out
    if ! out="$("$@" --redact --no-banner 2>&1)"; then
        report="$report"$'\n'"== $label"$'\n'"$out"
    fi
}
run "staged changes" gitleaks git --pre-commit --staged "$root"
run "unstaged changes" gitleaks git --pre-commit "$root"
run "git history" gitleaks git "$root"

if [[ -n "$report" ]]; then
    {
        echo "secret_scan hook: BLOCKED. gitleaks found possible secrets. Do not commit or push."
        echo "Remove the secret (or move it to an ignored config/<name>.env file), then try again."
        echo "If it is a false positive, ask the user before adding a gitleaks:allow comment."
        echo "$report"
    } >&2
    exit 2
fi
exit 0
