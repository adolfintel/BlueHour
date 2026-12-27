#!/usr/bin/env bash
# run_gui.sh - graphical launcher for the installed NVIDIA legacy tech demos.
#
# The launcher reads confs/*.conf, shows only entries whose executable exists in
# the Wine prefix, calls ./run.sh with the selected key, and returns to the menu
# when the demo closes.

set -euo pipefail

DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
CONF_DIR=$DIR/confs
# The GUI is the end-user launcher. If NV_BUILD is not explicitly supplied and a
# release build exists, use it. ./build may be a development tree without the
# latest product patches or with diagnostic builds.
if [ -z "${NV_BUILD:-}" ] && [ -x "$DIR/build-release/wine/bin/wine" ]; then
    NV_BUILD="$DIR/build-release"
fi
export NV_BUILD
# Match run.sh: the launcher selects a prefix with NV_WINEPREFIX. The inherited
# WINEPREFIX value may point at the sandbox default and is not enough here.
NV_WINEPREFIX=${NV_WINEPREFIX:-$DIR/wineprefix}
# shellcheck source=tools/nv_demo_paths.sh
. "$DIR/tools/nv_demo_paths.sh"
GUI_TITLE='NVIDIA legacy techdemos'
GUI_TEXT='Installed demos'

if ! command -v zenity >/dev/null 2>&1; then
    printf 'zenity is required for run_gui.sh. Install it, or use ./run.sh directly.\n' >&2
    exit 2
fi

extract_single_quoted() {
    local file=$1
    local name=$2
    sed -n "s/^${name}='\(.*\)'$/\1/p" "$file" | head -n 1
}

zen_escape() {
    local s=$1
    printf '%s' "${s//&/&&}"
}

# Some vendor configuration programs are intentionally hidden from the GUI
# because their vanilla key starts the same launcher/configuration program. The
# conf files remain available through run.sh as explicit aliases. Gate tooling
# reads this list so hidden run.sh-only profiles are not reported as stale.
hidden_gui_config_keys() {
    case "$1" in
        endlesscity-config|stonegiant-config|alienvstriangles-config|anewdawn-config|faceworks-config)
            return 0 ;;
        *) return 1 ;;
    esac
}

# Some vendor launchers are short-lived: they start a child `.exe`, the Wine
# parent returns, and the GUI would immediately show zenity again while the
# real demo is still running. These keys need an explicit child watcher. Other
# demos are started directly by `run.sh`, whose Wine process stays alive until
# the demo window closes.
child_watching_keys() {
    case "$1" in
        anewdawn|alienvstriangles|endlesscity|faceworks|stonegiant)
            return 0 ;;
        *) return 1 ;;
    esac
}

target_pattern_for_key() {
    local key=$1 cfg exec_path rel_dir root n existing found maxdepth
    cfg=$CONF_DIR/$key.conf
    [ -f "$cfg" ] || return 1
    exec_path=$(extract_single_quoted "$cfg" DEMO_EXEC)
    [ -n "$exec_path" ] || return 1
    rel_dir=$(dirname "$exec_path")

    # Stone Giant's native launcher lives in the product root while its payload
    # child lives in `exe/`. Scanning one extra level lets the GUI watcher see
    # that child. Other native launchers keep their payload in the same directory.
    case "$key" in
        stonegiant|stonegiant-config) maxdepth=2 ;;
        *) maxdepth=1 ;;
    esac

    local -a names=()
    add_name() {
        local candidate=$1
        [ -n "$candidate" ] || return 0
        existing=''
        for existing in ${names[@]+"${names[@]}"}; do
            [ "$existing" = "$candidate" ] && return 0
        done
        names+=("$candidate")
    }

    while IFS= read -r root; do
        [ -n "$root" ] || continue
        if [ -d "$root/$rel_dir" ]; then
            while IFS= read -r n; do
                add_name "$n"
            done < <(find "$root/$rel_dir" -maxdepth "$maxdepth" -type f -iname '*.exe' -printf '%f\n' 2>/dev/null)
        fi
    done < <(nv_demo_existing_roots "$NV_WINEPREFIX")

    add_name "$(basename "$exec_path")"
    [ "${#names[@]}" -gt 0 ] || return 1

    local pattern=''
    for n in "${names[@]}"; do
        local esc=${n//./\\.}
        [ -n "$pattern" ] && pattern+='|'
        pattern+="$esc"
    done
    printf '%s' "$pattern"
}

run_watched_key() {
    local selected=$1 pattern initial_pids current p new_current runpid grace
    pattern=$(target_pattern_for_key "$selected") || {
        "$DIR/run.sh" "$selected" || true
        return
    }

    initial_pids=$(pgrep -f "$pattern" || true)
    local initial_set=' '
    for p in $initial_pids; do
        initial_set+="$p "
    done

    "$DIR/run.sh" "$selected" &
    runpid=$!
    grace=5

    while true; do
        current=$(pgrep -f "$pattern" || true)
        new_current=''
        for p in $current; do
            case "$initial_set" in
                *" $p "*) ;;
                *) new_current+="$p " ;;
            esac
        done

        if [ -n "$new_current" ]; then
            grace=5
            sleep 0.5
            continue
        fi

        if kill -0 "$runpid" 2>/dev/null; then
            sleep 0.5
            continue
        fi

        if [ "$grace" -gt 0 ]; then
            grace=$((grace - 1))
            sleep 0.5
            continue
        fi

        break
    done

    wait "$runpid" || true
}

# Chronological GPU families: Riva TNT/TNT2, GeForce 256, GeForce 2, GeForce 3,
# GeForce4, GeForce FX, GeForce 6800, GeForce 7800, GeForce 8800, GeForce GTX
# 280, and GeForce GTX 400. The rows are not installed-filtered here; build_rows
# skips missing executables.
ORDER=(
    # Riva TNT/TNT2 Demo Suite.
    zoom ring bee bike
    principles3d principles3d-enhanced monument-hand monument-pond monument-stone

    # GeForce 256 family.
    bubble bubble-enhanced
    grass grass-enhanced
    crystalball crystalball-enhanced
    boxster firetruck scorpion wanda

    lightning lightning-enhanced
    grove grove-enhanced grove9 grove9-enhanced
    cave cave-config
    pond pond-enhanced
    gothic gothic-config
    creature creature-enhanced
    toysoldiers toysoldiers-enhanced
    principles principles-enhanced

    zoltar zoltar-enhanced
    chameleon chameleon-enhanced chameleondx chameleonms chameleonms-enhanced
    hair blobbydino inferno inferno-enhanced bumpyshiny

    bugs bugs-enhanced
    twister twister-enhanced
    chameleon-nv17
    grace grace-enhanced
    squid squid-enhanced
    tidepool tidepool-enhanced
    wolfman wolfman-enhanced

    blobby blobby-enhanced
    ogre ogre-enhanced
    dawn dawn-enhanced
    dawnultra dawnultra-enhanced
    toys toys-enhanced
    truck truck-enhanced
    gas
    vulcan vulcan-enhanced
    dusk
    duskultra duskultra-enhanced

    nalu nalu-enhanced
    cs cs-enhanced
    timbury

    luna luna-enhanced
    mike mike-enhanced
    geoforms geoforms-config

    adrianne adrianne-config
    froggy froggy-config
    froggylite froggylite-config
    cascades cascades-config
    smoke smoke-enhanced

    humanhead humanhead-config

    medusa medusa-config

    endlesscity
    stonegiant stonegiant-enhanced
    alienvstriangles
    anewdawn
    faceworks
    apollo11
    apollo11-enhanced
)

build_rows() {
    rows=()
    count=0

    local key cfg exec_path root installed gpu title notes label variant

    for key in "${ORDER[@]}"; do
        cfg=$CONF_DIR/$key.conf
        [ -e "$cfg" ] || continue

        exec_path=$(extract_single_quoted "$cfg" DEMO_EXEC)
        [ -n "$exec_path" ] || continue

        installed=0
        while IFS= read -r root; do
            [ -n "$root" ] && [ -f "$root/$exec_path" ] && { installed=1; break; }
        done < <(nv_demo_existing_roots "$NV_WINEPREFIX")

        if [ "$installed" -eq 0 ]; then
            root=$(nv_demo_first_root "$NV_WINEPREFIX")
            [ -n "$root" ] && [ -f "$root/$exec_path" ] && installed=1
        fi

        [ "$installed" -eq 1 ] || continue

        gpu=$(extract_single_quoted "$cfg" DEMO_GPU)
        title=$(extract_single_quoted "$cfg" DEMO_TITLE)
        notes=$(extract_single_quoted "$cfg" DEMO_NOTES)
        label=$(extract_single_quoted "$cfg" DEMO_LABEL)

        [ -n "$gpu" ] || gpu=${label%% - *}
        [ "$gpu" = "$label" ] && gpu=NVIDIA
        [ -n "$title" ] || title=${label#"$gpu - "}

        case "$key" in
            *-enhanced) variant=Enhanced ;;
            *-config) variant=Configuration ;;
            *) variant=Vanilla ;;
        esac

        rows+=("$key" "$(zen_escape "$gpu")" "$(zen_escape "$title")" "$(zen_escape "$variant")" "$(zen_escape "$notes")")
        count=$((count + 1))
    done
}

if [ "${1:-}" = '--target-pattern' ]; then
    target_pattern_for_key "${2:-}"
    exit 0
fi

if [ "${1:-}" = '--run-watched' ]; then
    selected=${2:-}
    if [ -z "$selected" ]; then
        printf 'usage: %s --run-watched <demo-key>\n' "$0" >&2
        exit 2
    fi
    run_watched_key "$selected"
    exit $?
fi

while true; do
    build_rows

    if [ "$count" -eq 0 ]; then
        zenity --error --title="$GUI_TITLE" --width=560 \
            --text='No installed NVIDIA legacy demo was found in this Wine prefix.
Run install_demos.sh first.'
        exit 3
    fi

    selected=$(zenity --title="$GUI_TITLE" --width=1150 --height=700 \
        --text="$GUI_TEXT" \
        --list --column='run.sh key' --column='GPU' --column='Demo' --column='Variant' --column='Notes' \
        --hide-column=1 --print-column=1 "${rows[@]}") || true

    selected=${selected//[$'\r\n']/}

    if [ -z "$selected" ]; then
        exit 0
    fi

    if child_watching_keys "$selected"; then
        run_watched_key "$selected"
    else
        "$DIR/run.sh" "$selected" || true
    fi
done
