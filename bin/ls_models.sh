#!/bin/bash
# desc: List Claude models available on Vertex AI Model Garden, with context window info
# usage: ls_models [project]
# deps: gcloud python3
# deps-optional: claude
# Examples:
#     ls_models
#     ls_models my-gcp-project
# Notes:
# - Requires gcloud, authenticated via Application Default Credentials (ADC).
# - Project: the argument, else $ANTHROPIC_VERTEX_PROJECT_ID, else the gcloud
#   config project. Exits 2 if none is set.
# - Prints the exact model ID string to type into Claude Code's /model command.
# - Context window / 1M-context info is read from the local Claude Code binary's
#   own model registry (strings-extracted), not from any Vertex API; Vertex's
#   Model Garden metadata does not expose context window size at all.
# - The "1M mode" column:
#     native   -> ships with a 1M token window by default, no suffix needed
#     [1m]     -> append "[1m]" to the model id to opt into the 1M beta
#     no       -> not supported at this window size
# - Sonnet 4.5 and Sonnet 4 report 1M-beta support in the registry, but Vertex
#   itself rejects the "[1m]" suffix for those two models (400 error). This is
#   a known Vertex-only restriction, called out separately below.

ls_models() {
    if [[ "$1" == "-h" || "$1" == "--help" ]]; then
        echo "Usage: ls_models [project]"
        echo ""
        echo "List Claude models available on Vertex AI Model Garden, with context window info."
        echo "Prints the exact model ID to type into Claude Code's /model command."
        echo ""
        echo "Arguments:"
        echo "  project   GCP project ID (default: \$ANTHROPIC_VERTEX_PROJECT_ID, else the gcloud config project)"
        return 0
    fi

    if ! command -v gcloud >/dev/null 2>&1; then
        echo "❌ gcloud is required"
        return 1
    fi

    local project="${1:-${ANTHROPIC_VERTEX_PROJECT_ID:-$(gcloud config get-value project 2>/dev/null)}}"
    if [[ -z "$project" ]]; then
        echo "Error: no GCP project. Pass one, set ANTHROPIC_VERTEX_PROJECT_ID, or run 'gcloud config set project'." >&2
        return 2
    fi

    if ! command -v python3 >/dev/null 2>&1; then
        echo "❌ python3 is required"
        return 1
    fi

    echo "🔍 Querying Model Garden for project: $project"

    local raw
    raw=$(gcloud ai model-garden models list \
        --model-filter=claude \
        --project="$project" \
        --billing-project="$project" \
        --limit=unlimited \
        --format="value(name,versionId)" 2>&1)

    if [[ $? -ne 0 ]]; then
        echo "❌ Failed to query Model Garden:"
        echo "$raw"
        return 1
    fi

    local claude_bin=""
    if command -v claude >/dev/null 2>&1; then
        claude_bin=$(readlink -f "$(command -v claude)" 2>/dev/null || command -v claude)
    fi

    if [[ -z "$claude_bin" || ! -f "$claude_bin" ]]; then
        echo "⚠️  Claude Code binary not found — showing model IDs without context window info."
        echo ""
        echo "$raw" | while IFS=$'\t' read -r name version; do
            echo "${name#publishers/anthropic/models/}@${version}"
        done | sort
        return 0
    fi

    echo "✅ Claude models for /model ($project):"
    echo ""

    echo "$raw" | python3 -c "
import re, subprocess, sys

vertex_models = []
for line in sys.stdin:
    line = line.rstrip('\n')
    if not line:
        continue
    name, version = line.split('\t')
    base_id = name.replace('publishers/anthropic/models/', '')
    vertex_models.append((base_id, version))

claude_bin = '$claude_bin'
try:
    data = subprocess.run(['strings', '-a', claude_bin], capture_output=True, text=True, check=True).stdout
except Exception as e:
    print(f'⚠️  Could not read Claude Code binary for context info: {e}')
    for base_id, version in sorted(vertex_models):
        print(f'{base_id}@{version}')
    sys.exit(0)

ids = [(m.start(), m.group(1)) for m in re.finditer(r'\{id:\"(claude-[a-z0-9.-]+)\"', data)]
ctxs = [(m.start(), m.group(1)) for m in re.finditer(r'context:\{([^}]*)\}', data)]

registry = {}
for i, (pos, cid) in enumerate(ids):
    if cid in registry:
        continue
    nxt = ids[i + 1][0] if i + 1 < len(ids) else pos + 2000
    for cpos, cval in ctxs:
        if pos < cpos < nxt and 'window:' in cval:
            registry[cid] = cval
            break

# Vertex-only carve-out: these report 1M-beta support in the registry (which
# reflects Anthropic's first-party API), but Vertex rejects the [1m] suffix
# for them with a 400. Confirmed from a warning string embedded in the binary.
vertex_1m_blocked = {'claude-sonnet-4-5', 'claude-sonnet-4-0', 'claude-sonnet-4'}

rows = []
for base_id, version in vertex_models:
    info = registry.get(base_id, '')
    window = '?'
    mode = '?'
    m = re.search(r'window:(1e6|[0-9]+)', info)
    if m:
        window = '1,000,000' if m.group(1) == '1e6' else f'{int(m.group(1)):,}'
    if 'native_1m:!0' in info:
        mode = 'native'
    elif 'supports_1m_beta:!0' in info:
        mode = '[1m]' if base_id not in vertex_1m_blocked else 'no (Vertex-blocked)'
    elif info:
        mode = 'no'
    rows.append((f'{base_id}@{version}', window, mode))

id_w = max(len(r[0]) for r in rows) + 2
win_w = max(len(r[1]) for r in rows) + 2
print(f\"{'MODEL ID (for /model)':<{id_w}}{'WINDOW':<{win_w}}1M MODE\")
for model_id, window, mode in sorted(rows):
    print(f'{model_id:<{id_w}}{window:<{win_w}}{mode}')
"
}

# Export function
export -f ls_models

# Run directly if executed
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    ls_models "$@"
fi
