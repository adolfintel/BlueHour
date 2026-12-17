#!/usr/bin/env bash
#
# run.sh - start ONE of the NVIDIA tech demos this toolchain was built for.
#
#   ./run.sh <demo>
#
# Called with no argument it lists the configs found in confs/ and, when stdin is a
# terminal, asks for a demo number or key.
#
# The launcher has three parts:
#   1. a block of exports that are the same for every demo;
#   2. a small set of helpers that resolve paths, display files and arguments;
#   3. one confs/<demo>.conf file per demo.
#
# Each config file contains the knobs and the executable path for its demo. Keeping
# those values in one file makes it possible to inspect a demo's launch configuration
# without reading the whole launcher. The history and measurements behind each knob
# stay in docs/; the config files keep the short reason needed next to the setting.
#
# The Wine prefix is the one created by install_demos.sh. The executable path is
# spelled out per demo, so the choice of copy is explicit and never decided by the
# order of a find(1) walk. That matters for Nalu: it ships byte-identical mermaid.exe
# in Nalu/bin and Nalu/bin6600, but the installed copies are not equivalent because
# their demoparams.txt files differ.
#
# Two environment variables are honoured, because builds and prefixes are exactly
# what a developer needs to swap:
#   NV_BUILD        which build to use. When unset, run.sh chooses ./build if it exists,
#                   otherwise ./build-release. A relative NV_BUILD is resolved against
#                   this repository directory.
#   NV_WINEPREFIX   which prefix to use (default: ./wineprefix, the one that
#                   install_demos.sh fills)
#
# Fullscreen presentation (the Wine fullscreen hack, patches/wine/0001) is enabled for
# every demo. The launcher does not normally force WINE_NV_FSHACK_MODE: the demo chooses
# its own mode through ChangeDisplaySettings or through its fullscreen window geometry,
# and Wine follows that mode. Setting WINE_NV_FSHACK_MODE manually is a deliberate debug
# override: sysparams then marks it as the base mode and the X window piece does not
# auto-derive from window geometry. WINE_NV_EMULATE_MODESET is implied by WINE_NV_FSHACK
# once a mode is active, so it is not set here.
#
# Debug and diagnostic knobs (MESA_NV_TRACE_*, WINE_NV_TRACE_*, dumps) exist only in a
# debug build; in ./build-release they are not in the binaries at all. They remain
# reachable through the normal environment:
#   MESA_NV_TRACE_FB_SIZE=1 ./run.sh nalu
set -euo pipefail

DIR=$(cd "$(dirname "$0")" && pwd)

# ---------------------------------------------------------------------------
# Which build and which prefix
# ---------------------------------------------------------------------------
# Pick the build. The normal development default remains ./build when both builds
# exist. If a user only produced ./build-release with `./build.sh --release`, run.sh
# must find it instead of failing later on a missing wine binary.
if [ -z "${NV_BUILD:-}" ]; then
    if [ -x "$DIR/build/wine/bin/wine" ]; then
        NV_BUILD=$DIR/build
    elif [ -x "$DIR/build-release/wine/bin/wine" ]; then
        NV_BUILD=$DIR/build-release
    else
        NV_BUILD=$DIR/build
    fi
elif [ "${NV_BUILD#/}" = "$NV_BUILD" ]; then
    # A relative path such as `NV_BUILD=./build-release ./run.sh nalu` used to be
    # resolved against the demo directory after cd, not against the repository.
    NV_BUILD=$DIR/$NV_BUILD
fi
WINE=$NV_BUILD/wine/bin/wine
MESA_DIR=$NV_BUILD/mesa
export WINEPREFIX=${NV_WINEPREFIX:-$DIR/wineprefix}

# The prefix layout produced by install_demos.sh. Both spellings seen in the wild are
# tried. The search is case-insensitive because Windows paths are: guessing the case
# once produced a lookup that always failed, and the fallback then selected the wrong
# demo copy by find(1) order.
DEMO_ROOT=""
for cand in \
    "$WINEPREFIX/drive_c/Program Files (x86)/Nvidia Corporation/Nvidia Demos" \
    "$WINEPREFIX/drive_c/Program Files (x86)/Nvidia Corporation/NVIDIA Demos" \
    "$WINEPREFIX/drive_c/Program Files (x86)/NVIDIA Corporation/Nvidia Demos" \
    "$WINEPREFIX/drive_c/Program Files (x86)/NVIDIA Corporation/NVIDIA Demos" \
    "$WINEPREFIX/drive_c/Program Files (x86)/NVIDIA Corporation/NVidia demos" \
    "$WINEPREFIX/drive_c/Program Files (x86)/nvidia corporation/nvidia demos" \
    "$WINEPREFIX/drive_c/Program Files (x86)/nvidia corporation/Nvidia Demos" \
    "$WINEPREFIX/drive_c/Program Files/Nvidia Corporation/Nvidia Demos" \
    "$WINEPREFIX/drive_c/Program Files/Nvidia Corporation/NVIDIA Demos" \
    "$WINEPREFIX/drive_c/Program Files/NVIDIA Corporation/Nvidia Demos" \
    "$WINEPREFIX/drive_c/Program Files/NVIDIA Corporation/NVIDIA Demos" \
    "$WINEPREFIX/drive_c/Program Files/NVIDIA Corporation/NVidia demos" \
    "$WINEPREFIX/drive_c/Program Files/nvidia corporation/nvidia demos" \
    "$WINEPREFIX/drive_c/Program Files/nvidia corporation/Nvidia Demos"
do
    if [ -d "$cand" ]; then DEMO_ROOT=$cand; break; fi
done
if [ -z "$DEMO_ROOT" ]; then
    DEMO_ROOT=$(find "$WINEPREFIX/drive_c/Program Files" -maxdepth 4 -type d \
                -ipath '*nvidia*/demos*' 2>/dev/null | head -1)
fi

# ---------------------------------------------------------------------------
# How a demo is started
# ---------------------------------------------------------------------------
die() { echo "ERROR: $*" >&2; exit 1; }

if [ ! -x "$WINE" ]; then
    die "no usable build found at $NV_BUILD. Build it with ./build.sh --release (or ./build.sh), or set NV_BUILD to a directory containing wine/bin/wine and mesa/lib64."
fi

CONF_DIR=$DIR/confs
# shellcheck source=tools/nv_display_mode.sh
. "$DIR/tools/nv_display_mode.sh"

# Common exports are applied after the demo config has been read. The order matters:
# a config may override a global default, and a caller may override a config where the
# config is written as NAME=${NAME:-value}. Keeping this function below the config
# loading step is what lets demo exceptions such as MESA_NV_ARRAY_ONCE=1 for Vulcan
# survive the global default of 0.
apply_common_exports() {
    export LD_LIBRARY_PATH="$MESA_DIR/lib64${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
    export LIBGL_DRIVERS_PATH="$MESA_DIR/lib64/dri"
    export MESA_LOADER_DRIVER_OVERRIDE=zink      # OpenGL over Vulkan
    # mesa_glthread reorders NV paths, so the product default is off. Some single-threaded
    # demos (Nalu is the current candidate) can move the GL work off the main thread, so the
    # caller may override it explicitly for A/B runs.
    export mesa_glthread=${mesa_glthread:-false}
    export WINE_USE_EGL=0                        # our Wine talks GLX, not EGL
    export MESA_NV_ATTR_MAP=${MESA_NV_ATTR_MAP:-0}
    # The NV->ARB RCP/RSQ finite clamp is Squid-specific. Luna regresses with it,
    # and Tidepool has been verified acceptable without it.
    export MESA_NV_RCP_CLAMP=${MESA_NV_RCP_CLAMP:-0}
    # DRI3 forced vsync. Users without VRR reported demos whose own WGL swap
    # control turns vsync off, while VRR made the problem invisible. Value 2
    # forces interval 1 in our Mesa DRI3 path and selects the normal three-back
    # buffer flip path. FPS measurement wrappers must override this to 0 with
    # NV_NO_VSYNC=1 or MESA_NV_VSYNC=0.
    export MESA_NV_VSYNC=${MESA_NV_VSYNC:-2}
    if [ -n "${NV_NO_VSYNC:-}" ] && [ "${NV_NO_VSYNC:-}" != "0" ]; then
        export MESA_NV_VSYNC=0
        export vblank_mode=0
    fi
    export MESA_MAXFPS=${MESA_MAXFPS:-60}
    export MESA_NV_IMM_SWZ=${MESA_NV_IMM_SWZ:-1}
    export MESA_NV_ARRAY_ONCE=${MESA_NV_ARRAY_ONCE:-0}
    # Accepted copy-side optimizations. BGRA is active only when the pbuffer source pixel
    # format really is BGRA; the parameter cache skips exact repeated direct NV writes. Pass
    # =0 or =off to either one for an A/B run.
    export WINE_NV_PBUFFER_RT_BGRA=${WINE_NV_PBUFFER_RT_BGRA:-1}
    export WINE_NV_PROGRAM_PARAM_CACHE=${WINE_NV_PROGRAM_PARAM_CACHE:-1}
    # Fixed-function material compatibility measured on the GeForce 9800 reference:
    # Zoltar sends GL_SHININESS=134.4 and 166.4, the old NVIDIA path reports an error
    # but uses an exponent clamped to the reported max (128). This mode clamps positive
    # out-of-range shininess values without rejecting the rest of the material state.
    export MESA_NV_SHININESS_CLAMP=${MESA_NV_SHININESS_CLAMP:-1}
    export MESA_SHADER_CACHE_DISABLE=true        # a stale cache hides shader fixes
    export WINE_NV_FSHACK=${WINE_NV_FSHACK:-1}   # scaled and centered presentation
    # WINE_NV_FSHACK=0 selects native-surface presentation, the gamescope path documented
    # in tools/nv_gamescope.sh. With the hack off, WINE_NV_EMULATE_MODESET is not implied,
    # so the surface stays native and the demo shows it as-is.
    export WINE_NV_FSHACK_NOGRAB=1               # do not grab the pointer
    # WINEDEBUG is deliberately not set here. Wine already shows err and fixme by default,
    # and our patches report through those channels. Setting -all would hide the real
    # errors along with the noise. Ask for more only when needed:
    #   WINEDEBUG=+wgl ./run.sh nalu
}

start() {   # start <path-relative-to-DEMO_ROOT> [args for the executable...]
    local rel=$1; shift
    local exe="$DEMO_ROOT/$rel"
    [ -n "$DEMO_ROOT" ] || die "no NVIDIA demos directory inside $WINEPREFIX.
       Install the demos first:  ./install_demos.sh"
    [ -f "$exe" ] || die "demo executable not found: $exe
       Expected the prefix to contain it. Check: $WINEPREFIX
       (install or reinstall with: ./install_demos.sh)"
    # The demos resolve their models as ../models/..., so the working directory
    # has to be the one that contains the executable.  Wolfman is the opposite
    # shape: its shipped runme.bat changes directory into models/ before calling
    # the executable in the parent.  DEMO_WORKDIR lets a config state that
    # working directory without inventing a fake executable path.
    if [ -n "${DEMO_WORKDIR:-}" ]; then
        [ -d "$DEMO_ROOT/$DEMO_WORKDIR" ] || die "work directory not found: $DEMO_ROOT/$DEMO_WORKDIR"
        cd "$DEMO_ROOT/$DEMO_WORKDIR"
    else
        cd "$(dirname "$exe")"
    fi
    echo "=== wine   : $WINE ($("$WINE" --version 2>/dev/null | head -1))"
    echo "=== mesa   : $MESA_DIR ($(ls "$MESA_DIR"/lib64/libgallium-*.so 2>/dev/null | head -1 | xargs -r basename))"
    echo "=== prefix : $WINEPREFIX"
    echo "=== demo   : $rel"
    echo "=== present: WINE_NV_FSHACK=$WINE_NV_FSHACK WINE_NV_FSHACK_MODE=${WINE_NV_FSHACK_MODE:-not set}"
    # NV_WINEOPTS lets a tool inject a wrapper in front of the executable.
    # tools/nv_record_trace.sh uses it to run the Windows apitrace under our stack.
    # The rewritten run.sh had dropped this and silently broke that tool: the parity
    # gate compares environment variables, it cannot see an invocation contract.
    # With DEMO_WORKDIR the executable is not necessarily in the current directory
    # (Wolfman's runme.bat starts from models/), so the Windows-visible argv[0]
    # must be made relative to the chosen working directory.
    local rel winexe
    rel=$(realpath --relative-to="$PWD" "$exe" 2>/dev/null || basename "$exe")
    case "$rel" in
        /*) winexe="$rel" ;;
        *)  winexe="./$rel" ;;
    esac
    exec "$WINE" ${NV_WINEOPTS:-} "$winexe" "$@"
}

# ---------------------------------------------------------------------------
# Demo configs
# ---------------------------------------------------------------------------
load_config() {
    local cfg=$1
    DEMO_KEY=''
    DEMO_LABEL=''
    DEMO_EXEC=''
    DEMO_ARGS=()
    DEMO_WORKDIR=''
    DEMO_DISPLAY_ARGS=''
    DEMO_DISPLAY_ARGS_CONTENT=''
    DEMO_MODE_FILE=''
    DEMO_MODE_REGEX=''
    DEMO_MODE_LOCKS_AUTO=''
    # shellcheck source=/dev/null
    . "$cfg"
}

demo_entries() {
    local cfg
    for cfg in "$CONF_DIR"/*.conf; do
        [ -e "$cfg" ] || continue
        (
            load_config "$cfg"
            local status=invalid
            if [ -z "$DEMO_KEY" ] || [ -z "$DEMO_EXEC" ]; then
                status=config-error
            elif [ -f "$DEMO_ROOT/$DEMO_EXEC" ]; then
                status=installed
            else
                status=not-installed
            fi
            printf '%s\t%s\t%s\t%s\n' "$DEMO_KEY" "$status" "${DEMO_LABEL:-$DEMO_KEY}" "$DEMO_EXEC"
        )
    done | sort
}

print_demo_entries() {
    local row key status label exe
    while IFS=$'\t' read -r key status label exe; do
        [ -n "$key" ] || continue
        printf '  %-15s %-14s %s\n' "$key" "$status" "$label"
    done
}

choose_demo() {
    local rows=() keys=() display=() choice i key status label exe
    mapfile -t rows < <(demo_entries)
    if [ "${#rows[@]}" -eq 0 ]; then
        die "no demo configs found in $CONF_DIR"
    fi

    printf 'Usage: ./run.sh <demo>\n\n'
    printf 'Demo configs in confs/:\n'
    printf '%s\n' "${rows[@]}" | print_demo_entries

    if [ ! -t 0 ]; then
        printf '\nEnvironment you may want to set before the call:\n'
        printf '  NV_BUILD=./build-release   use the features-only build\n'
        printf '  NV_WINEPREFIX=/path        use another prefix\n'
        printf '  WINEDEBUG=+wgl             Wine trace instead of the default -all\n'
        exit 2
    fi

    i=0
    for row in "${rows[@]}"; do
        IFS=$'\t' read -r key status label exe <<<"$row"
        keys+=("$key")
        i=$((i+1))
        display+=("$i) $key - $status - $label")
    done

    printf '\nAvailable demos:\n'
    for row in "${display[@]}"; do
        printf '  %s\n' "$row"
    done
    printf '\nChoose a demo number or key: '
    read -r choice

    case "$choice" in
        ''|*[!0-9]*) DEMO=$choice ;;
        *)
            if [ "$choice" -ge 1 ] && [ "$choice" -le "${#keys[@]}" ]; then
                DEMO=${keys[$((choice-1))]}
            else
                DEMO=$choice
            fi
            ;;
    esac
}

# A demo may write the resolution it selected into one of its own files but not announce
# it through ChangeDisplaySettings or through a smaller window geometry. Cascades is the
# current case: it maximizes its window before the D3D code selects the mode. Parsing the
# file here keeps the size under the demo's control; the launcher does not hard-code WxH.
resolve_display_mode() {
    [ -n "$DEMO_MODE_FILE" ] || return 0
    [ -z "${WINE_NV_FSHACK_MODE:-}" ] || return 0
    local path="$DEMO_ROOT/$DEMO_MODE_FILE"
    local mode
    [ -n "$DEMO_ROOT" ] || return 0
    mode=$(nv_parse_display_mode "$path" "$DEMO_MODE_REGEX")
    if [ -n "$mode" ]; then
        export WINE_NV_FSHACK_MODE=$mode
        if [ -n "$DEMO_MODE_LOCKS_AUTO" ]; then
            export WINE_NV_FSHACK_AUTO_MODE=0
        fi
    fi
}

ensure_display_args() {
    [ -n "$DEMO_DISPLAY_ARGS" ] || return 0
    [ -n "$DEMO_DISPLAY_ARGS_CONTENT" ] || return 0
    local path="$DEMO_ROOT/$DEMO_DISPLAY_ARGS"
    [ -n "$DEMO_ROOT" ] || return 0
    if [ ! -f "$path" ]; then
        mkdir -p "$(dirname "$path")"
        printf '%s\n' "$DEMO_DISPLAY_ARGS_CONTENT" > "$path"
    fi
}

# The Windows args helper is generated, not committed.  build.sh produces it, but
# run.sh also builds it on demand so a source checkout can run directly after an
# installer setup or after deleting the generated helper.
ensure_display_args_helper() {
    local script=$DIR/tools/nv_display_args_build.sh
    local source=$DIR/tools/nv_display_args.c
    local exe=$DIR/tools/nv_display_args.exe

    if [ -x "$exe" ]; then
        if [ -f "$source" ] && [ "$source" -nt "$exe" ]; then
            bash "$script" || die "failed to build tools/nv_display_args.exe"
        fi
        return 0
    fi

    [ -f "$source" ] || return 0
    [ -f "$script" ] || return 0
    command -v i686-w64-mingw32-gcc >/dev/null 2>&1 ||
        die "i686-w64-mingw32-gcc is required to build tools/nv_display_args.exe"
    bash "$script" || die "failed to build tools/nv_display_args.exe"
}

# Enhanced configs need the size of the primary display before they write the demo args
# file.  They use the same Win32 display-mode path that the demos use, through
# nv_display_args.exe.  Host X11 helpers such as xdotool/xrandr are deliberately avoided:
# they are outside the Wine path and are less relevant for the Wayland-era future.
detect_display_size() {
    NV_DISPLAY_WIDTH=''
    NV_DISPLAY_HEIGHT=''
    local out

    out=$(timeout 45 "$WINE" "$DIR/tools/nv_display_args.exe" detect 2>/dev/null | tr -d '\r') || return 1
    read -r NV_DISPLAY_WIDTH NV_DISPLAY_HEIGHT <<<"$out"

    case "$NV_DISPLAY_WIDTH$NV_DISPLAY_HEIGHT" in
        *[!0-9]*) return 1 ;;
    esac

    [ -n "$NV_DISPLAY_WIDTH" ] && [ -n "$NV_DISPLAY_HEIGHT" ] || return 1
    [ "$NV_DISPLAY_WIDTH" -gt 0 ] && [ "$NV_DISPLAY_HEIGHT" -gt 0 ]
}

# ---------------------------------------------------------------------------
# Which demo
# ---------------------------------------------------------------------------
DEMO=${1:-}
if [ -z "$DEMO" ]; then
    choose_demo
fi

# The single argument is either one of the demo keys, or the path of an executable.
# The path form exists because old scripts and shortcuts call it that way; it gets
# the common environment and none of the per-demo knobs, and it says so out loud
# instead of pretending.
if [ -f "$DEMO" ]; then
    echo "NOTE: starting an executable path directly: the common environment is set,"
    echo "      and the per-demo knobs from confs are NOT applied."
    # WINE_NV_FSHACK without WINE_NV_FSHACK_MODE does nothing at all. Wine reports:
    # "FSHACK: WINE_NV_FSHACK is set but WINE_NV_FSHACK_MODE missing: no effect".
    # Demo configs set a size per demo; in path mode there is no demo key, so take
    # the size most demos ask for and let the caller override it in the environment.
    apply_common_exports
    # Path mode intentionally does not invent a WINE_NV_FSHACK_MODE. If a caller needs a
    # manual virtual desktop, it can set the variable explicitly.
    # Same contract as start(): NV_WINEOPTS must stay, nv_record_trace.sh depends on it.
    start_abs() {
        local e=$1
        shift
        [ -f "$e" ] || die "not found: $e"
        cd "$(dirname "$e")"
        exec "$WINE" ${NV_WINEOPTS:-} "./$(basename "$e")" "$@"
    }
    # Extra words on the command line are forwarded to the executable. Mad Mod Mike
    # needs two tokens (an arguments file and its -gldebug switch): quoting them into a
    # single argument would hand the demo one argv entry containing a space, which its
    # option parser does not accept. With one or two words the behaviour is exactly the
    # old one: the second word, or an empty argument when there is no second word.
    # A measured lesson from 2026-11-09: a first version of this block passed an empty
    # extra word even when the second word existed, which replaced the arguments file with
    # an empty string; the demo then printed 'CBubba: Data file "" not valid' and stopped
    # before compiling any shader. Two measurements looked like findings about the demo and
    # were findings about this launcher, which is why the argument passing is stated here.
    if [ "$#" -ge 3 ]; then
        extra=("${@:3}")
    else
        extra=("${2:-}")
    fi
    start_abs "$DEMO" "${extra[@]}"
fi

CFG=$CONF_DIR/$DEMO.conf
[ -f "$CFG" ] || {
    printf 'ERROR: unknown demo %s. Available configs:\n' "$DEMO" >&2
    demo_entries | print_demo_entries >&2
    exit 2
}

load_config "$CFG"
[ "$DEMO_KEY" = "$DEMO" ] || die "config $CFG declares DEMO_KEY=$DEMO_KEY, expected $DEMO"
[ -n "$DEMO_EXEC" ] || die "config $CFG does not declare DEMO_EXEC"

apply_common_exports
if grep -q 'tools/nv_display_args\.exe' "$CFG"; then
    ensure_display_args_helper
fi
resolve_display_mode
ensure_display_args

if [ "${#DEMO_ARGS[@]}" -eq 0 ]; then
    start "$DEMO_EXEC"
fi
start "$DEMO_EXEC" "${DEMO_ARGS[@]}"
