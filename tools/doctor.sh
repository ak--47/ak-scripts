#!/usr/bin/env bash
# Check that this machine can run ak-scripts.
# Usage: doctor_scripts [<name>]    (default: check every script)
# Exit: 0 nothing required is missing, 1 something required is missing.

set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"

case "${1:-}" in
    -h|--help) sed -n '2,4s/^# //p' "$0"; exit 0 ;;
esac

# Install hint for a command. Add a line here when a script adds a new dependency.
brew_hint() {
    case "$1" in
        gsutil|gcloud|bq) echo "brew install --cask gcloud-cli" ;;
        aws) echo "brew install awscli" ;;
        az) echo "brew install azure-cli" ;;
        yt-dlp) echo "brew install yt-dlp" ;;
        ffmpeg|ffprobe) echo "brew install ffmpeg" ;;
        audio-separator) echo "brew install uv && uv tool install 'audio-separator[cpu]' --python 3.12 --with audioread" ;;
        rsvg-convert) echo "brew install librsvg" ;;
        magick|convert) echo "brew install imagemagick" ;;
        pngquant) echo "brew install pngquant" ;;
        optipng) echo "brew install optipng" ;;
        wget) echo "brew install wget" ;;
        httrack) echo "brew install httrack" ;;
        claude) echo "npm install -g @anthropic-ai/claude-code" ;;
        numfmt|shuf|gdate|gtimeout) echo "brew install coreutils" ;;
        node) echo "brew install node" ;;
        gitleaks) echo "brew install gitleaks" ;;
        shellcheck) echo "brew install shellcheck" ;;
        *) echo "brew install $1" ;;
    esac
}

problems=0
warnings=0
install_cmds=""   # unique install commands for missing required tools, printed at the end
add_install() { case "$install_cmds" in *"$1"*) ;; *) install_cmds="$install_cmds$1"$'\n' ;; esac; }
ok()   { echo "  ok    $*"; }
bad()  { echo "  MISS  $*"; problems=$((problems + 1)); }
warn() { echo "  warn  $*"; warnings=$((warnings + 1)); }

header_field() { sed -n "2,15s/^# $2: *//p" "$1" | head -n 1; }

if [[ $# -gt 0 ]]; then
    scripts=("$ROOT/bin/$1.sh")
    [[ -f "${scripts[0]}" ]] || { echo "doctor_scripts: no script bin/$1.sh" >&2; exit 2; }
else
    scripts=("$ROOT"/bin/*.sh)
fi

echo "Setup"
rc_hit=""
for rc in "$HOME/.zshrc" "$HOME/.bashrc"; do
    [[ -f "$rc" ]] && grep -q 'ak-scripts\.sh' "$rc" && rc_hit="$rc_hit ${rc/#"$HOME"/\~}"
done
if [[ -n "$rc_hit" ]]; then ok "loader sourced from$rc_hit"
else bad "loader not sourced. Add to ~/.zshrc: source \"$ROOT/ak-scripts.sh\""; fi

if [[ -n "${AK_SCRIPTS_DIR:-}" && "$AK_SCRIPTS_DIR" != "$ROOT" ]]; then
    warn "AK_SCRIPTS_DIR=$AK_SCRIPTS_DIR but this repo is $ROOT. Fix the source line in your rc file."
fi

for rc in "$HOME/.zshrc" "$HOME/.bashrc" "$HOME/.zprofile" "$HOME/.bash_profile"; do
    [[ -f "$rc" ]] || continue
    if grep -nE 'autoload(_light)?\.(zsh|bash)|(~|\$HOME)/scripts/' "$rc" >/dev/null; then
        warn "old loader reference in ${rc/#"$HOME"/\~}: $(grep -nE 'autoload(_light)?\.(zsh|bash)|(~|\$HOME)/scripts/' "$rc" | head -n 1)"
    fi
done

hooks="$(git -C "$ROOT" config --get core.hooksPath || true)"
if [[ "$hooks" == ".githooks" ]]; then ok "pre-commit secret scan enabled"
else bad "pre-commit hook off. Run: git -C \"$ROOT\" config core.hooksPath .githooks"; fi

for tool in git gitleaks; do
    if command -v "$tool" >/dev/null 2>&1; then ok "$tool"
    else bad "$tool (needed by the pre-commit hook): $(brew_hint "$tool")"; add_install "$(brew_hint "$tool")"; fi
done
if command -v shellcheck >/dev/null 2>&1; then ok "shellcheck"
else warn "shellcheck (used by tools/lint.sh): $(brew_hint shellcheck)"; fi

echo
echo "Script dependencies"
# Collect "cmd<TAB>script<TAB>required|optional" rows, then group by command.
rows=""
for f in "${scripts[@]}"; do
    name="$(basename "$f" .sh)"
    deps="$(header_field "$f" deps)"
    opt="$(header_field "$f" deps-optional)"
    if [[ -z "$deps" ]]; then
        warn "$name has no '# deps:' header, cannot check it"
        continue
    fi
    for d in $deps; do [[ "$d" == none ]] || rows="$rows$d	$name	required"$'\n'; done
    for d in $opt; do rows="$rows$d	$name	optional"$'\n'; done
done

for cmd in $(printf '%s' "$rows" | cut -f1 | sort -u); do
    users="$(printf '%s' "$rows" | awk -F'\t' -v c="$cmd" '$1==c {print $2}' | sort -u | tr '\n' ' ')"
    required="$(printf '%s' "$rows" | awk -F'\t' -v c="$cmd" '$1==c && $3=="required"' | head -n 1)"
    if command -v "$cmd" >/dev/null 2>&1; then
        ok "$cmd"
    elif [[ -n "$required" ]]; then
        bad "$cmd: $(brew_hint "$cmd")   (used by: $users)"
        add_install "$(brew_hint "$cmd")"
    else
        warn "$cmd (optional): $(brew_hint "$cmd")   (used by: $users)"
    fi
done

echo
echo "Config"
found_config=0
for ex in "$ROOT"/config/*.env.example; do
    [[ -e "$ex" ]] || continue
    found_config=1
    name="$(basename "$ex" .env.example)"
    real="${ex%.example}"
    # Only check config for the scripts in scope.
    if [[ $# -gt 0 && "$name" != "$1" ]]; then continue; fi
    if [[ -f "$real" ]]; then
        perms="$(stat -f '%Lp' "$real" 2>/dev/null || stat -c '%a' "$real")"
        if [[ "$perms" == 600 ]]; then ok "config/$name.env"
        else warn "config/$name.env is mode $perms. Run: chmod 600 \"$real\""; fi
    else
        warn "$name needs config: cp \"$ex\" \"$real\" and fill it in"
    fi
done
[[ $found_config -eq 1 ]] || ok "no scripts need config"

echo
if [[ -n "$install_cmds" ]]; then
    echo "Install the missing required tools:"
    printf '%s' "$install_cmds" | sed 's/^/  /'
    echo
fi
if [[ $problems -gt 0 ]]; then
    echo "$problems required item(s) missing, $warnings warning(s)"
    exit 1
fi
echo "All required items present, $warnings warning(s)"
