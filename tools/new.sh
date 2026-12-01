#!/usr/bin/env bash
# Create bin/<name>.sh from templates/script.sh.
# Usage: tools/new.sh <name> "<one-line description>"

set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"

usage() { echo "Usage: new_script <name> \"<one-line description>\""; }

case "${1:-}" in
    -h|--help) usage; exit 0 ;;
esac

if [[ $# -ne 2 ]]; then
    usage >&2
    exit 2
fi

name="$1"
desc="$2"

if [[ ! "$name" =~ ^[a-z0-9_]+$ ]]; then
    echo "new_script: name must match [a-z0-9_]+ (got '$name')" >&2
    exit 2
fi
if [[ -z "$desc" || "$desc" == *$'\n'* ]]; then
    echo "new_script: description must be one non-empty line" >&2
    exit 2
fi

dest="$ROOT/bin/$name.sh"
if [[ -e "$dest" ]]; then
    echo "new_script: $dest already exists" >&2
    exit 1
fi

# Escape characters that are special in a sed replacement.
esc_desc="$(printf '%s' "$desc" | sed 's/[&|\\]/\\&/g')"
sed -e "s|__NAME__|$name|g" -e "s|__DESC__|$esc_desc|g" "$ROOT/templates/script.sh" > "$dest"
chmod +x "$dest"

echo "$dest"
echo "Created. Edit it, then run: tools/lint.sh bin/$name.sh && reload_scripts" >&2
