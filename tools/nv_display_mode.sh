#!/usr/bin/env bash
# Shared helper for a demo mode that is written in one of its own files.
# The launcher must not hard-code a virtual desktop size. When an application keeps its
# selected size in a configuration file but does not announce that size through the Win32
# display-mode APIs, parsing the file is the only way to make Wine scale the demo to the
# resolution the demo itself chose.
#
# Usage:
#   . tools/nv_display_mode.sh
#   mode=$(nv_parse_display_mode "$file" "$regex")
#
# The regex must begin with one or two whitespace-separated numbers:
#   ^[0-9]{3,4}[[:space:]]+[0-9]{3,4}[[:space:]]+// fullscreen mode resolution
# It prints WxH, or nothing if no valid pair is found.

nv_parse_display_mode() {
    local file="$1"
    local regex="$2"
    local line w h

    [ -n "$file" ] || return 0
    [ -n "$regex" ] || regex='^[0-9]{3,4}[[:space:]]+[0-9]{3,4}([[:space:]]|//)'
    [ -f "$file" ] || return 0

    line=$(grep -m1 -E "$regex" "$file" 2>/dev/null || true)
    [ -n "$line" ] || return 0

    # shellcheck disable=SC2086
    set -- $line
    w=$1
    h=$2

    case "$w" in ''|*[!0-9]*) return 0 ;; esac
    case "$h" in ''|*[!0-9]*) return 0 ;; esac
    if [ "$w" -lt 320 ] || [ "$h" -lt 200 ] || [ "$w" -gt 8192 ] || [ "$h" -gt 8192 ]; then
        return 0
    fi
    printf '%sx%s\n' "$w" "$h"
}
