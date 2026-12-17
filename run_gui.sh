#!/usr/bin/env bash
# run_gui.sh - graphical launcher for the installed NVIDIA legacy tech demos.
#
# The launcher reads confs/*.conf, shows only entries whose executable exists in
# the Wine prefix, calls ./run.sh with the selected key, and returns to the menu
# when the demo closes.

set -euo pipefail

DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
CONF_DIR=$DIR/confs
# Match run.sh: the launcher selects a prefix with NV_WINEPREFIX. The inherited
# WINEPREFIX value may point at the sandbox default and is not enough here.
NV_WINEPREFIX=${NV_WINEPREFIX:-$DIR/wineprefix}
GUI_TITLE='NVIDIA legacy techdemos'
GUI_TEXT='Select a demo to launch.'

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

# Chronological GPU families: GeForce3, GeForce4, GeForce FX,
# GeForce 6800, GeForce 7800, GeForce 8800 and later.  The rows are not
# installed-filtered here; build_rows skips missing executables.
ORDER=(
    zoltar zoltar-enhanced
    chameleon chameleon-enhanced chameleon-dx
    hair blobbydino inferno inferno-enhanced bumpyshiny

    bugs bugs-enhanced
    twister twister-enhanced
    chameleonlite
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
        for root in \
            "$NV_WINEPREFIX/drive_c/Program Files (x86)/Nvidia Corporation/Nvidia Demos" \
            "$NV_WINEPREFIX/drive_c/Program Files (x86)/Nvidia Corporation/NVIDIA Demos" \
            "$NV_WINEPREFIX/drive_c/Program Files (x86)/NVIDIA Corporation/Nvidia Demos" \
            "$NV_WINEPREFIX/drive_c/Program Files (x86)/NVIDIA Corporation/NVIDIA Demos" \
            "$NV_WINEPREFIX/drive_c/Program Files (x86)/NVIDIA Corporation/NVidia demos" \
            "$NV_WINEPREFIX/drive_c/Program Files/Nvidia Corporation/Nvidia Demos" \
            "$NV_WINEPREFIX/drive_c/Program Files/Nvidia Corporation/NVIDIA Demos" \
            "$NV_WINEPREFIX/drive_c/Program Files/NVIDIA Corporation/Nvidia Demos" \
            "$NV_WINEPREFIX/drive_c/Program Files/NVIDIA Corporation/NVIDIA Demos" \
            "$NV_WINEPREFIX/drive_c/Program Files/NVIDIA Corporation/NVidia demos"
        do
            if [ -f "$root/$exec_path" ]; then
                installed=1
                break
            fi
        done

        if [ "$installed" -eq 0 ]; then
            root=$(find "$NV_WINEPREFIX/drive_c/Program Files" -maxdepth 4 -type d -iname 'Nvidia Demos' 2>/dev/null | head -n 1)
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

    "$DIR/run.sh" "$selected" || true
done
