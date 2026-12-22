# Shared installed-demos prefix lookup.
#
# Windows paths are case-insensitive, but Linux paths are not.  The old NVIDIA
# techdemo payloads are seen with several different spellings, and different
# installers create different capitalization.  Keep every root lookup on this
# same list so run.sh, run_gui.sh and install_demos.sh cannot drift apart.

nv_demo_root_candidates() {
    local prefix=$1

    printf '%s\n' \
        "$prefix/drive_c/Program Files (x86)/Nvidia Corporation/Nvidia Demos" \
        "$prefix/drive_c/Program Files (x86)/Nvidia Corporation/NVIDIA Demos" \
        "$prefix/drive_c/Program Files (x86)/NVIDIA Corporation/Nvidia Demos" \
        "$prefix/drive_c/Program Files (x86)/NVIDIA Corporation/NVIDIA Demos" \
        "$prefix/drive_c/Program Files (x86)/NVIDIA Corporation/NVidia demos" \
        "$prefix/drive_c/Program Files (x86)/nvidia corporation/nvidia demos" \
        "$prefix/drive_c/Program Files (x86)/nvidia corporation/Nvidia Demos" \
        "$prefix/drive_c/Program Files/Nvidia Corporation/Nvidia Demos" \
        "$prefix/drive_c/Program Files/Nvidia Corporation/NVIDIA Demos" \
        "$prefix/drive_c/Program Files/NVIDIA Corporation/Nvidia Demos" \
        "$prefix/drive_c/Program Files/NVIDIA Corporation/NVIDIA Demos" \
        "$prefix/drive_c/Program Files/NVIDIA Corporation/NVidia demos" \
        "$prefix/drive_c/Program Files/nvidia corporation/nvidia demos" \
        "$prefix/drive_c/Program Files/nvidia corporation/Nvidia Demos"
}

nv_demo_existing_roots() {
    local prefix=$1 base r

    nv_demo_root_candidates "$prefix" | while IFS= read -r r; do
        [ -n "$r" ] && [ -d "$r" ] && printf '%s\n' "$r"
    done

    for base in \
        "$prefix/drive_c/Program Files (x86)" \
        "$prefix/drive_c/Program Files"
    do
        [ -d "$base" ] || continue
        find "$base" -maxdepth 1 -type d -iname '*nvidia*' 2>/dev/null
    done
}

nv_demo_first_root() {
    local prefix=$1 root

    root=$(nv_demo_existing_roots "$prefix" | head -1)
    if [ -n "$root" ]; then
        printf '%s\n' "$root"
        return 0
    fi

    find "$prefix/drive_c/Program Files" -maxdepth 4 -type d \
        -ipath '*nvidia*/demos*' 2>/dev/null | head -1
}
