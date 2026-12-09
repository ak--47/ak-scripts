#!/bin/bash
# desc: Download YouTube URLs as MP3 (or MP4) in parallel into ~/tmp
# usage: tube_dl [-c N] [--mp4] [-h|--help] <url[,url,...]> [more-urls...]
# deps: yt-dlp ffmpeg
# deps-optional: brew

tube_dl() {
    local concurrency=10
    local mp4=0

    while [[ $# -gt 0 ]]; do
        case "$1" in
            -c|--concurrency)
                concurrency="$2"
                if ! [[ "$concurrency" =~ ^[0-9]+$ ]] || [[ "$concurrency" -lt 1 ]]; then
                    echo "Error: -c requires a positive integer (got '$concurrency')"
                    return 1
                fi
                shift 2
                ;;
            --mp4)
                mp4=1
                shift
                ;;
            -h|--help)
                _tube_dl_usage
                return 0
                ;;
            --)
                shift
                break
                ;;
            -*)
                echo "Error: unknown flag '$1'"
                _tube_dl_usage
                return 1
                ;;
            *)
                break
                ;;
        esac
    done

    if [[ $# -eq 0 ]]; then
        _tube_dl_usage
        return 1
    fi

    if ! command -v yt-dlp &> /dev/null; then
        echo "Error: yt-dlp not installed. Install with: brew install yt-dlp"
        return 1
    fi

    if ! command -v ffmpeg &> /dev/null; then
        echo "Error: ffmpeg not installed. Install with: brew install ffmpeg"
        return 1
    fi

    mkdir -p ~/tmp

    local urls=()
    local arg part
    for arg in "$@"; do
        local IFS=','
        for part in $arg; do
            part="${part#"${part%%[![:space:]]*}"}"
            part="${part%"${part##*[![:space:]]}"}"
            [[ -n "$part" ]] && urls+=("$part")
        done
    done

    if [[ ${#urls[@]} -eq 0 ]]; then
        echo "Error: no URLs provided after parsing."
        return 1
    fi

    local total=${#urls[@]}
    if [[ "$concurrency" -gt "$total" ]]; then
        concurrency="$total"
    fi

    local fmt="MP3"
    [[ "$mp4" -eq 1 ]] && fmt="MP4"
    echo "===> Downloading $total URL(s) as $fmt with concurrency=$concurrency"

    local tmpdir
    tmpdir="$(mktemp -d -t tube_dl.XXXXXX)" || {
        echo "Error: mktemp failed"; return 1;
    }
    trap 'rm -rf "$tmpdir"' RETURN

    export TUBE_DL_TMPDIR="$tmpdir"
    export TUBE_DL_OUT="$HOME/tmp"
    export TUBE_DL_MP4="$mp4"

    local i
    for ((i=0; i<total; i++)); do
        printf '%s\n' "${urls[i]}" > "$tmpdir/$((i+1)).url"
    done

    local all_idx=()
    for ((i=1; i<=total; i++)); do all_idx+=("$i"); done
    _tube_dl_run "$concurrency" "${all_idx[@]}"

    # On failure, upgrade yt-dlp and retry the failed URLs once.
    # YouTube changes often break older yt-dlp versions.
    local retry_idx=()
    for ((i=1; i<=total; i++)); do
        [[ "$(cat "$tmpdir/$i.exit" 2>/dev/null)" == "0" ]] || retry_idx+=("$i")
    done
    if [[ ${#retry_idx[@]} -gt 0 ]]; then
        local old_ver new_ver
        old_ver="$(yt-dlp --version)"
        echo ""
        echo "===> ${#retry_idx[@]} failed. Checking for a newer yt-dlp (current: $old_ver)"
        if command -v brew &> /dev/null && brew list --formula yt-dlp &> /dev/null; then
            brew upgrade yt-dlp
        else
            yt-dlp -U
        fi
        new_ver="$(yt-dlp --version)"
        if [[ "$new_ver" != "$old_ver" ]]; then
            echo "===> Upgraded yt-dlp $old_ver -> $new_ver. Retrying ${#retry_idx[@]} URL(s)."
            _tube_dl_run "$concurrency" "${retry_idx[@]}"
        else
            echo "===> yt-dlp $old_ver is the latest. No retry."
        fi
    fi

    local ok=0
    local failed=()
    for ((i=1; i<=total; i++)); do
        local ec="1"
        [[ -f "$tmpdir/$i.exit" ]] && ec="$(cat "$tmpdir/$i.exit")"
        local url=""
        [[ -f "$tmpdir/$i.url" ]] && url="$(cat "$tmpdir/$i.url")"
        if [[ "$ec" == "0" ]]; then
            ok=$((ok + 1))
        else
            failed+=("$url|$i")
        fi
    done

    echo ""
    echo "===> Summary: $ok/$total succeeded. Saved to ~/tmp/"

    if [[ ${#failed[@]} -gt 0 ]]; then
        echo "Failed URLs (last 20 log lines each):"
        local entry url_part idx_part
        for entry in "${failed[@]}"; do
            url_part="${entry%|*}"
            idx_part="${entry##*|}"
            echo ""
            echo "  - [$idx_part] $url_part"
            if [[ -f "$tmpdir/$idx_part.log" ]]; then
                sed 's/^/      /' "$tmpdir/$idx_part.log" | tail -20
            fi
        done
        return 1
    fi
}

_tube_dl_run() {
    # Run yt-dlp for the given URL indices in parallel.
    # Reads $TUBE_DL_TMPDIR/<idx>.url. Writes <idx>.log and <idx>.exit.
    local concurrency="$1"; shift
    local idx
    for idx in "$@"; do
        printf '%s\t%s\0' "$idx" "$(cat "$TUBE_DL_TMPDIR/$idx.url")"
    done | xargs -0 -P "$concurrency" -n 1 bash -c '
        entry="$1"
        idx="${entry%%	*}"
        url="${entry#*	}"
        log="$TUBE_DL_TMPDIR/$idx.log"

        echo "[$idx] start: $url"

        if [[ "$url" == *"list="* || "$url" == *"/playlist"* ]]; then
            tpl="$TUBE_DL_OUT/%(playlist_title)s/%(playlist_index)03d - %(title)s.%(ext)s"
        else
            tpl="$TUBE_DL_OUT/%(title)s.%(ext)s"
        fi

        if [[ "$TUBE_DL_MP4" == "1" ]]; then
            fmt_args=(-f "bv*+ba/b" -S "ext:mp4:m4a" --merge-output-format mp4)
        else
            fmt_args=(-x --audio-format mp3 --audio-quality 0)
        fi

        yt-dlp \
            "${fmt_args[@]}" \
            --embed-thumbnail \
            --embed-metadata \
            --yes-playlist \
            --ignore-errors \
            --force-overwrites \
            --no-progress \
            -o "$tpl" \
            "$url" > "$log" 2>&1
        ec=$?
        echo "$ec" > "$TUBE_DL_TMPDIR/$idx.exit"
        if [[ $ec -eq 0 ]]; then
            echo "[$idx] done: $url"
        else
            echo "[$idx] FAILED (exit $ec): $url"
        fi
    ' _
}

_tube_dl_usage() {
    cat <<'EOF'
Usage: tube_dl [-c N] [--mp4] <url[,url,...]> [more-urls...]

Options:
  -c, --concurrency N   Parallel downloads (default: 10).
      --mp4             Download video as MP4 instead of MP3 audio.
  -h, --help            Show this help.

Accepts a single URL, comma-separated list, multiple args, or any mix.
Single video and playlist URLs both work; per-URL playlist detection.

Examples:
  tube_dl 'https://www.youtube.com/watch?v=dQw4w9WgXcQ'
  tube_dl 'https://youtu.be/aaa,https://youtu.be/bbb,https://youtu.be/ccc'
  tube_dl -c 4 'https://youtu.be/aaa' 'https://youtu.be/bbb'
  tube_dl --mp4 'https://www.youtube.com/watch?v=dQw4w9WgXcQ'
EOF
}

export -f tube_dl
export -f _tube_dl_run
export -f _tube_dl_usage

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    tube_dl "$@"
fi
