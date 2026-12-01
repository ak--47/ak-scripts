# ak-scripts loader. Works in bash and zsh.
#
# Add ONE line to ~/.zshrc or ~/.bashrc:
#   source "$HOME/code/ak-scripts/ak-scripts.sh"
#
# What it does:
#   - Sets AK_SCRIPTS_DIR to the folder that holds this file.
#   - Defines one shell function per bin/<name>.sh, so you type `<name> args`.
#   - Defines list_scripts, reload_scripts, doctor_scripts, new_script.
#
# Scripts are executed, never sourced, so they cannot change your shell state.

if [ -n "${BASH_VERSION:-}" ]; then
    AK_SCRIPTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
elif [ -n "${ZSH_VERSION:-}" ]; then
    # %x = path of the file being sourced; :A = absolute, symlinks resolved; :h = dirname
    # shellcheck disable=SC2296,SC2298  # zsh-only expansion, this branch never runs in bash
    AK_SCRIPTS_DIR="${${(%):-%x}:A:h}"
else
    echo "ak-scripts: unsupported shell (need bash or zsh)" >&2
    return 1
fi
export AK_SCRIPTS_DIR

# Names of the script functions defined by the last load. reload_scripts uses it to clean up.
_AK_SCRIPTS_LOADED=""

_ak_scripts_load() {
    local f name count=0
    for f in "$AK_SCRIPTS_DIR"/bin/*.sh; do
        [ -f "$f" ] || continue
        name="$(basename "$f" .sh)"
        # Names become shell functions, so only allow [a-z0-9_]. tools/lint.sh enforces the same rule.
        case "$name" in
            *[!a-z0-9_]*) echo "ak-scripts: skipped bin/$name.sh (name must match [a-z0-9_]+)" >&2; continue ;;
        esac
        # An old alias with the same name would block the function definition.
        unalias "$name" 2>/dev/null || true
        eval "${name}() { \"\$AK_SCRIPTS_DIR/bin/${name}.sh\" \"\$@\"; }"
        _AK_SCRIPTS_LOADED="$_AK_SCRIPTS_LOADED $name"
        count=$((count + 1))
    done
    _AK_SCRIPTS_COUNT=$count
}

list_scripts() {
    local f name desc
    echo "ak-scripts in $AK_SCRIPTS_DIR/bin"
    echo
    for f in "$AK_SCRIPTS_DIR"/bin/*.sh; do
        [ -f "$f" ] || continue
        name="$(basename "$f" .sh)"
        desc="$(sed -n 's/^# desc: *//p' "$f" | head -n 1)"
        printf '  %-22s %s\n' "$name" "${desc:-(no '# desc:' header)}"
    done
    echo
    echo "Run '<name> --help' for usage. Helpers: reload_scripts, doctor_scripts, new_script."
}

reload_scripts() {
    # eval splits the list the same way in bash and zsh (zsh does not split unquoted variables).
    eval "unset -f $_AK_SCRIPTS_LOADED" 2>/dev/null || true
    _AK_SCRIPTS_LOADED=""
    _ak_scripts_load
    echo "Reloaded $_AK_SCRIPTS_COUNT scripts from $AK_SCRIPTS_DIR/bin"
}

doctor_scripts() {
    "$AK_SCRIPTS_DIR/tools/doctor.sh" "$@"
}

new_script() {
    "$AK_SCRIPTS_DIR/tools/new.sh" "$@"
}

_ak_scripts_load
