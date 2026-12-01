#!/bin/bash
# desc: Compress PNG and JPEG images without reducing dimensions
# usage: small_images [-h|--help] [directory|file]
# deps: none
# deps-optional: pngquant optipng numfmt
#
# Uses pngquant, optipng, or sips (macOS fallback). Default target is the
# current directory (top level only).
#
# Examples:
#   small_images              # compress images in current directory
#   small_images ./assets     # compress images in ./assets
#   small_images photo.png    # compress a single file

small_images() {
    if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
        echo "Usage: small_images [-h|--help] [directory|file]"
        echo ""
        echo "Compress .png, .jpg, .jpeg images in place without reducing dimensions."
        echo "Default target is the current directory (top level only)."
        echo "PNG tool: pngquant, optipng, or sips. JPG tool: sips."
        echo ""
        echo "Examples:"
        echo "  small_images              # compress images in current directory"
        echo "  small_images ./assets     # compress images in ./assets"
        echo "  small_images photo.png    # compress a single file"
        return 0
    fi

    local target="${1:-.}"
    local single_file=false

    # If target is a file, process just that file
    if [[ -f "$target" ]]; then
        single_file=true
    elif [[ ! -d "$target" ]]; then
        echo "Error: '$target' is not a file or directory"
        return 1
    fi

    # Detect PNG compression tool
    local png_tool=""
    if command -v pngquant &> /dev/null; then
        png_tool="pngquant"
    elif command -v optipng &> /dev/null; then
        png_tool="optipng"
    elif command -v sips &> /dev/null; then
        png_tool="sips"
    else
        echo "Warning: No PNG compression tool found (tried pngquant, optipng, sips)"
    fi

    # Detect JPG compression tool
    local jpg_tool=""
    if command -v sips &> /dev/null; then
        jpg_tool="sips"
    else
        echo "Warning: sips not found, cannot compress JPG files"
    fi

    if [[ -z "$png_tool" && -z "$jpg_tool" ]]; then
        echo "Error: No image compression tools available"
        return 1
    fi

    echo "PNG tool: ${png_tool:-none}"
    echo "JPG tool: ${jpg_tool:-none}"
    echo ""

    local total_before=0
    local total_after=0
    local processed=0
    local skipped=0

    # Process a single image file
    compress_file() {
        local file="$1"
        local ext="${file##*.}"
        ext=$(echo "$ext" | tr '[:upper:]' '[:lower:]')

        local before_size=$(stat -f%z "$file" 2>/dev/null || stat -c%s "$file" 2>/dev/null)

        case "$ext" in
            png)
                if [[ -z "$png_tool" ]]; then
                    skipped=$((skipped + 1))
                    return
                fi
                case "$png_tool" in
                    pngquant)
                        pngquant --force --ext .png --quality 65-80 --skip-if-larger "$file" 2>/dev/null
                        ;;
                    optipng)
                        optipng -o2 -quiet "$file" 2>/dev/null
                        ;;
                    sips)
                        sips -s format png -s formatOptions low "$file" --out "$file" &>/dev/null
                        ;;
                esac
                ;;
            jpg|jpeg)
                if [[ -z "$jpg_tool" ]]; then
                    skipped=$((skipped + 1))
                    return
                fi
                sips -s formatOptions 80 "$file" --out "$file" &>/dev/null
                ;;
            *)
                return
                ;;
        esac

        local after_size=$(stat -f%z "$file" 2>/dev/null || stat -c%s "$file" 2>/dev/null)
        local saved=$((before_size - after_size))
        local pct=0
        if [[ $before_size -gt 0 ]]; then
            pct=$((saved * 100 / before_size))
        fi

        printf "%-40s %8s -> %8s (%d%%)\n" \
            "$(basename "$file")" \
            "$(numfmt --to=iec $before_size 2>/dev/null || echo "${before_size}B")" \
            "$(numfmt --to=iec $after_size 2>/dev/null || echo "${after_size}B")" \
            "$pct"

        total_before=$((total_before + before_size))
        total_after=$((total_after + after_size))
        processed=$((processed + 1))
    }

    if $single_file; then
        compress_file "$target"
    else
        while IFS= read -r file; do
            [[ -z "$file" ]] && continue
            compress_file "$file"
        done < <(find "$target" -maxdepth 1 -type f \( -iname "*.png" -o -iname "*.jpg" -o -iname "*.jpeg" \))
    fi

    echo ""
    if [[ $processed -eq 0 ]]; then
        echo "No image files found in '$target'"
        return 0
    fi

    local total_saved=$((total_before - total_after))
    local total_pct=0
    if [[ $total_before -gt 0 ]]; then
        total_pct=$((total_saved * 100 / total_before))
    fi

    echo "Summary:"
    echo "--------"
    echo "Files processed: $processed"
    [[ $skipped -gt 0 ]] && echo "Files skipped:   $skipped"
    echo "Total before:    $(numfmt --to=iec $total_before 2>/dev/null || echo "${total_before}B")"
    echo "Total after:     $(numfmt --to=iec $total_after 2>/dev/null || echo "${total_after}B")"
    echo "Saved:           $(numfmt --to=iec $total_saved 2>/dev/null || echo "${total_saved}B") (${total_pct}%)"

    return 0
}

export -f small_images

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    small_images "$@"
fi
