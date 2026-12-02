#!/usr/bin/env bash
# nv_display_args_build.sh - builds the Windows args parser.
#
# The resulting program runs under Wine and does not need xrandr.  It is kept
# in the same tools/ directory as the other small native probes used by this
# project.
set -u
DIR=$(cd "$(dirname "$0")/.." && pwd)
SRC=$DIR/tools/nv_display_args.c
OUT=$DIR/tools/nv_display_args.exe

[ -f "$SRC" ] || { echo "missing source: $SRC" >&2; exit 1; }

command -v i686-w64-mingw32-gcc >/dev/null || {
    echo "i686-w64-mingw32-gcc is required to build nv_display_args.exe" >&2
    exit 1
}

i686-w64-mingw32-gcc -O2 -Wall -Wextra -std=c11 -o "$OUT" "$SRC"
echo "built: $OUT"
