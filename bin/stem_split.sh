#!/bin/bash
# desc: Split audio files into stems (vocals, drums, bass, other) locally
# usage: stem_split [-m MODEL|--fast] [-f FMT] [-o DIR] [-l [TEXT]] [-h] <file-or-folder>...
# deps: audio-separator
#
# Uses audio-separator (the UVR engine) on the Apple GPU (MPS).
# Accepts files and folders. Default model: htdemucs_ft. --fast uses htdemucs.
# Output: <dir-of-input>/<name>_<timestamp>/<name>_<model>_<stem>.mp3

stem_split() {
    local model="htdemucs_ft"
    local format="mp3"
    local outroot=""
    local model_dir="$HOME/.cache/audio-separator"

    while [[ $# -gt 0 ]]; do
        case "$1" in
            -m|--model)
                model="$2"; shift 2 ;;
            --fast)
                model="htdemucs"; shift ;;
            -f|--format)
                format="$2"; shift 2 ;;
            -o|--out)
                outroot="$2"; shift 2 ;;
            -l|--list)
                audio-separator --list_models --list_filter "${2:-}" ; return $? ;;
            -h|--help)
                _stem_split_usage; return 0 ;;
            --)
                shift; break ;;
            -*)
                echo "Error: unknown flag '$1'"; _stem_split_usage; return 1 ;;
            *)
                break ;;
        esac
    done

    if [[ $# -eq 0 ]]; then
        _stem_split_usage
        return 1
    fi

    if ! command -v audio-separator &> /dev/null; then
        echo "Error: audio-separator not installed. Install with:"
        echo "  uv tool install 'audio-separator[cpu]' --python 3.12 --with audioread"
        return 1
    fi

    # Short names map to audio-separator model files.
    local model_file="$model"
    case "$model" in
        htdemucs|htdemucs_ft|htdemucs_6s|hdemucs_mmi) model_file="$model.yaml" ;;
    esac

    local fmt_upper
    fmt_upper="$(echo "$format" | tr '[:lower:]' '[:upper:]')"
    local fmt_lower
    fmt_lower="$(echo "$format" | tr '[:upper:]' '[:lower:]')"

    # Expand folders into their .mp3/.wav files (top level only).
    local inputs=() arg f
    for arg in "$@"; do
        if [[ -d "$arg" ]]; then
            local found=0
            for f in "${arg%/}"/*; do
                [[ -f "$f" ]] || continue
                case "$(echo "${f##*.}" | tr '[:upper:]' '[:lower:]')" in
                    mp3|wav) inputs+=("$f"); found=1 ;;
                esac
            done
            [[ $found -eq 0 ]] && echo "Warning: no .mp3 or .wav files in folder: $arg"
        else
            inputs+=("$arg")
        fi
    done

    if [[ ${#inputs[@]} -eq 0 ]]; then
        echo "Error: no input files to process."
        return 1
    fi

    local ok=0 total=${#inputs[@]} failed=()
    local input
    for input in "${inputs[@]}"; do
        if [[ ! -f "$input" ]]; then
            echo "Error: file not found: $input"
            failed+=("$input")
            continue
        fi

        local abs name parent outdir
        abs="$(cd "$(dirname "$input")" && pwd)/$(basename "$input")"
        name="$(basename "${abs%.*}")"
        parent="${outroot:-$(dirname "$abs")}"
        outdir="$parent/${name}_$(date +%Y%m%dT%H%M%S)"
        mkdir -p "$outdir"

        echo "===> [$model] $name -> $outdir"
        local start=$SECONDS
        if ! audio-separator "$abs" \
                -m "$model_file" \
                --output_format "$fmt_upper" \
                --output_dir "$outdir" \
                --model_file_dir "$model_dir" \
                --log_level warning; then
            echo "FAILED: $input"
            failed+=("$input")
            continue
        fi

        # Rename "Expand_(Vocals)_htdemucs.mp3" -> "Expand_htdemucs_vocals.mp3"
        local f base stem
        for f in "$outdir"/*."$fmt_lower"; do
            [[ -f "$f" ]] || continue
            base="$(basename "$f")"
            if [[ "$base" =~ \(([^\)]+)\) ]]; then
                stem="$(echo "${BASH_REMATCH[1]}" | tr '[:upper:]' '[:lower:]' | tr ' ' '_')"
                mv "$f" "$outdir/${name}_${model}_${stem}.${fmt_lower}"
            fi
        done

        echo "     done in $((SECONDS - start))s:"
        ls -1 "$outdir" | sed 's/^/       /'
        ok=$((ok + 1))
    done

    echo ""
    echo "===> Summary: $ok/$total succeeded."
    if [[ ${#failed[@]} -gt 0 ]]; then
        printf '  failed: %s\n' "${failed[@]}"
        return 1
    fi
}

_stem_split_usage() {
    cat <<'EOF'
stem_split - split songs into stems (vocals, drums, bass, other) on this Mac.

Usage:
  stem_split [options] <file-or-folder> [more files or folders...]

Inputs:
  file      Any audio file (mp3, wav, flac, m4a, ...).
  folder    Every .mp3 and .wav file directly in that folder (not subfolders).
  Mix files and folders freely. Files run one after another.

Options:
  --fast              Use the fast model (htdemucs). About 4x faster, a bit less clean.
                      This is the model uvrvocalremover.com uses.
  -m, --model MODEL   Pick a model. Short names:
                        htdemucs_ft   4 stems, best quality (DEFAULT)
                        htdemucs      4 stems, fast (same as --fast)
                        htdemucs_6s   6 stems (adds guitar, piano)
                      Any audio-separator model filename also works (see -l).
  -f, --format FMT    Output format: mp3 (default), wav, flac.
  -o, --out DIR       Parent folder for output. Default: next to each input file.
  -l, --list [TEXT]   List all available models, optionally filtered by TEXT.
  -h, --help          Show this help.

Output:
  <out>/<name>_<YYYYMMDDTHHMMSS>/<name>_<model>_<stem>.<fmt>
  Example: Expand_20261102T140000/Expand_htdemucs_ft_vocals.mp3

Examples:
  stem_split ~/tmp/Expand.mp3
  stem_split ~/Music/album/                  # all mp3/wav in the folder
  stem_split --fast ~/tmp/a.mp3 ~/tmp/b.wav
  stem_split -f wav -o ~/Music/stems ~/Music/album/
  stem_split -m htdemucs_6s song.mp3
  stem_split -l roformer

Setup (one time):
  uv tool install 'audio-separator[cpu]' --python 3.12 --with audioread
  Models download to ~/.cache/audio-separator on first use.
EOF
}

export -f stem_split
export -f _stem_split_usage

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    stem_split "$@"
fi
