#!/bin/bash
# desc: Flip Claude Code auth between Vertex AI and enterprise OAuth login
# usage: toggle_cc [-h|--help] [vertex|enterprise|status]
# deps: jq
#
#   toggle_cc              Toggle to the other mode
#   toggle_cc vertex        Force Vertex AI mode
#   toggle_cc enterprise    Force enterprise OAuth mode
#   toggle_cc status        Show current mode, don't change anything

# How it works:
# - Writes CLAUDE_CODE_USE_VERTEX / ANTHROPIC_VERTEX_PROJECT_ID / CLOUD_ML_REGION
#   or CLAUDE_CODE_OAUTH_TOKEN into the "env" block of ~/.claude/settings.json.
# - settings.json env vars apply to Claude Code in the terminal AND the VS Code
#   extension (both read the same file), unlike zshrc exports which only
#   apply to new shells.
# - Credentials are read from config/toggle_cc.env (gitignored).
#   Copy config/toggle_cc.env.example to config/toggle_cc.env and fill in real values.
#
# Notes:
# - Requires jq.
# - Any already-running Claude Code session (terminal or VS Code) needs a
#   restart/new window to pick up the change.

toggle_cc() {
    local script_dir
    script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    local creds_file="$script_dir/../config/toggle_cc.env"
    local settings_file="$HOME/.claude/settings.json"
    local mode="$1"

    if [[ "$mode" == "-h" || "$mode" == "--help" ]]; then
        echo "Usage: toggle_cc [vertex|enterprise|status]"
        echo ""
        echo "No argument: toggle to the other mode."
        echo "  vertex       Force Vertex AI mode"
        echo "  enterprise   Force enterprise OAuth mode"
        echo "  status       Show current mode only"
        return 0
    fi

    if ! command -v jq >/dev/null 2>&1; then
        echo "❌ jq is required (brew install jq)"
        return 1
    fi

    if [[ ! -f "$settings_file" ]]; then
        echo "❌ Not found: $settings_file"
        return 1
    fi

    if ! jq empty "$settings_file" >/dev/null 2>&1; then
        echo "❌ $settings_file is not valid JSON — refusing to touch it"
        return 1
    fi

    local cur_vertex cur_token current
    cur_vertex=$(jq -r '.env.CLAUDE_CODE_USE_VERTEX // empty' "$settings_file")
    cur_token=$(jq -r '.env.CLAUDE_CODE_OAUTH_TOKEN // empty' "$settings_file")
    if [[ -n "$cur_vertex" ]]; then
        current="vertex"
    elif [[ -n "$cur_token" ]]; then
        current="enterprise"
    else
        current="none"
    fi

    if [[ "$mode" == "status" ]]; then
        echo "Current Claude Code auth mode: $current"
        return 0
    fi

    local target
    case "$mode" in
        vertex|enterprise)
            target="$mode"
            ;;
        "")
            if [[ "$current" == "vertex" ]]; then
                target="enterprise"
            else
                target="vertex"
            fi
            ;;
        *)
            echo "❌ Unknown mode: $mode"
            echo "Usage: toggle_cc [vertex|enterprise|status]"
            return 1
            ;;
    esac

    if [[ ! -f "$creds_file" ]]; then
        echo "❌ Missing $creds_file"
        echo "   Copy config/toggle_cc.env.example to config/toggle_cc.env and fill in real values."
        return 1
    fi
    chmod 600 "$creds_file" 2>/dev/null

    local VERTEX_PROJECT_ID VERTEX_REGION ENTERPRISE_OAUTH_TOKEN
    # shellcheck disable=SC1090
    source "$creds_file"

    local newenv_json
    if [[ "$target" == "vertex" ]]; then
        if [[ -z "$VERTEX_PROJECT_ID" || -z "$VERTEX_REGION" ]]; then
            echo "❌ VERTEX_PROJECT_ID / VERTEX_REGION not set in $creds_file"
            return 1
        fi
        newenv_json=$(jq -n --arg proj "$VERTEX_PROJECT_ID" --arg region "$VERTEX_REGION" \
            '{CLAUDE_CODE_USE_VERTEX:"1", ANTHROPIC_VERTEX_PROJECT_ID:$proj, CLOUD_ML_REGION:$region}')
    else
        if [[ -z "$ENTERPRISE_OAUTH_TOKEN" ]]; then
            echo "❌ ENTERPRISE_OAUTH_TOKEN not set in $creds_file"
            return 1
        fi
        newenv_json=$(jq -n --arg tok "$ENTERPRISE_OAUTH_TOKEN" \
            '{CLAUDE_CODE_OAUTH_TOKEN:$tok}')
    fi

    local tmp
    tmp=$(mktemp)
    if jq --argjson newenv "$newenv_json" '
            .env = ((.env // {})
                | del(.CLAUDE_CODE_USE_VERTEX, .ANTHROPIC_VERTEX_PROJECT_ID, .CLOUD_ML_REGION, .CLAUDE_CODE_OAUTH_TOKEN)
                + $newenv)
        ' "$settings_file" > "$tmp" && jq empty "$tmp" >/dev/null 2>&1; then
        mv "$tmp" "$settings_file"
    else
        rm -f "$tmp"
        echo "❌ Failed to update $settings_file"
        return 1
    fi

    echo "✅ Claude Code auth set to: $target"
    echo "   Restart any running terminal/VS Code Claude Code session to pick it up."
}

# Export function
export -f toggle_cc

# Run directly if executed
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    toggle_cc "$@"
fi
