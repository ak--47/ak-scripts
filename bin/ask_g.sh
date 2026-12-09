#!/bin/bash
# desc: Ask Gemini a question from the terminal
# usage: ask_g <prompt>
# deps: node
# Streams the response to stdout with Google Search grounding enabled

ask_g() {
    if [[ "$1" == "-h" || "$1" == "--help" ]]; then
        echo "Usage: ask_g <prompt>"
        echo "  Sends prompt to Gemini (default gemini-3.8-flash) with Google Search grounding"
        echo "  Streams the response to stdout"
        echo ""
        echo "  Environment:"
        echo "    AK_AI_WRAPPERS_DIR  Wrappers checkout (default: \$HOME/code/ak-ai-wrappers)"
        echo "    MODEL    Override the default model (e.g., MODEL=gemini-2.5-pro ask_g <prompt>)"
        return 0
    fi

    if [[ $# -eq 0 ]]; then
        echo "❌ No prompt provided. Usage: ask_g <prompt>" >&2
        return 1
    fi

    # cli.js defaults to a retired model, so pass a current one unless MODEL is set.
    (cd "${AK_AI_WRAPPERS_DIR:-$HOME/code/ak-ai-wrappers}/ak-gemini" && MODEL="${MODEL:-gemini-3.8-flash}" node scripts/cli.js "$*")
}

export -f ask_g

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    ask_g "$@"
fi
