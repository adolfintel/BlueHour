#!/usr/bin/env bash
# install_demos.sh - install the NVIDIA tech demos into this toolchain's Wine prefix.
#
# What it does, in order:
#   1. if run with no arguments, uses ./techdemo_installers when present, otherwise asks
#      the user for the installer folder through zenity
#   2. creates the prefix with OUR wine (if missing) via wineboot --init
#   3. scans the installer folder for the installers this project recognizes by content
#   4. launches each recognized installer in normal interactive mode, one after another
#   5. after installing, looks for the demo executable inside the prefix and prints
#      where it is, because that table is what run.sh uses for its menu
#
# Design decision, taken after testing the different installer families: this script does
# NOT simulate clicks and does NOT use silent mode. InstallShield response files, NSIS /S
# and other silent switches behave differently, and a tool that silently installs a set of
# old Windows payloads is not acceptable for an end-user installer. Every installer is
# launched as an ordinary interactive setup: the user clicks Next/Install/Finish and can
# choose the normal default directory.
#
# The exit code of Wine is still not trusted as proof of success: the script keeps a
# before/after prefix witness and checks the expected demo executable.
#
# Watch out when calling wine from a shell by hand: build/wine.env exports PATH and
# WINE but NOT WINE_PREFIX, so "$WINE_PREFIX/bin/wine" after sourcing it resolves to
# /bin/wine, i.e. the distribution's wine (measured: it reports wine-11.21 while our
# pinned ref is wine-11.18, and it segfaults creating a prefix).
#
# Usage:
#   ./install_demos.sh                 guided interactive install (uses zenity when possible)
#   ./install_demos.sh --no-gui        install everything it finds, without the guided flow
#   ./install_demos.sh --list          list installers and install state, install nothing
#   ./install_demos.sh --only nalu     one demo (table key, or a substring of the filename)
#   ./install_demos.sh --verify        only scan the prefix
#   ./install_demos.sh --runtime-only  with --only: do not run any installer, only
#                                      re-deploy the runtime files of a demo that is
#                                      already installed (DXVK, redist DLLs, dxvk.conf)
#   ./install_demos.sh --dry-run       recognise installers, show what WOULD run
#   ./install_demos.sh --prefix DIR    different prefix (default ./wineprefix)
#   ./install_demos.sh --installers D  installer directory (default ./techdemo_installers)
set -u

DIR=$(cd "$(dirname "$0")" && pwd)
PREFIX=${NV_WINEPREFIX:-$DIR/wineprefix}
if [ -z "${NV_WINE:-}" ]; then
    if [ -x "$DIR/build/wine/bin/wine" ]; then
        WINE=$DIR/build/wine/bin/wine
    elif [ -x "$DIR/build-release/wine/bin/wine" ]; then
        WINE=$DIR/build-release/wine/bin/wine
    else
        WINE=$DIR/build/wine/bin/wine
    fi
else
    WINE=$NV_WINE
    if [ "${WINE#/}" = "$WINE" ]; then
        WINE=$DIR/$WINE
    fi
fi
# Where the installers are looked for, in order. The repo directory is what we tell
# users about; the others are what this development machine actually has, and a
# tool that only works in one hand-made layout is a tool that will be blamed.  Only
# the first existing directory is used, so a machine that keeps its installers in
# more than one folder selects the other one with --installers DIR (or with
# NV_DEMO_INSTALLERS), which is also what the Medusa installer needs:
#   ./install_demos.sh --only medusa --installers "$HOME/techdemo geforce 200"
INSTALLERS_USER_SET=0
if [ -n "${NV_DEMO_INSTALLERS:-}" ]; then
    INSTALLERS="$NV_DEMO_INSTALLERS"
    INSTALLERS_USER_SET=1
else
    INSTALLERS=""
    for cand in "$DIR/techdemo_installers" "$DIR/../techdemo_installers" "$HOME/techdemo_installers" "$HOME/techdemo gf3" "$HOME/techdemo gf4" "$HOME/techdemo gf8" "$HOME/techdemo geforce 200"; do
        if [ -d "$cand" ]; then INSTALLERS=$(cd "$cand" && pwd); break; fi
    done
    [ -n "$INSTALLERS" ] || INSTALLERS="$DIR/techdemo_installers"
fi
ACTION=install
ONLY=""
GUI_OFF=0
DEFAULT_ARGS=0
[ $# -eq 0 ] && DEFAULT_ARGS=1

say() { echo "=== $*"; }

# --- prefix witness --------------------------------------------------------
# Why: "installer exited RC=0" proves nothing. Measured on 2026-11-05 with Luna: Wine
# printed "ShellExecuteEx failed: File not found." and STILL returned RC=0, and because
# Luna was not in the DEMOS table the expected-executable check was skipped, so a run that
# wrote no files at all was reported as clean. A cheap before/after fingerprint of
# drive_c catches that class for every installer, including ones whose expected executable
# we do not know.
prefix_witness() {   # prints "<file count> <byte count>" for $PREFIX/drive_c
    local n=0 b=0
    if [ -d "$PREFIX/drive_c" ]; then
        # Apparent bytes, not disk blocks: measured, `du -sx --block-size=1` reports blocks
        # and stays at 8192 when a file is rewritten shorter, which made the byte column
        # decorative and my own selftest correctly refused it. One find pass gives both the
        # count and the real sum of file sizes.
        read -r n b < <(find "$PREFIX/drive_c" -type f -printf '%s\n' 2>/dev/null |
                        awk '{s+=$1; c++} END {printf "%d %d\n", c+0, s+0}')
    fi
    printf '%s %s\n' "${n:-0}" "${b:-0}"
}

witness_changed() {  # $1 = before, $2 = after; echoes the verdict; 0 = something changed
    if [ "${1:-}" = "${2:-}" ]; then echo uguale; return 1
    else echo cambiato; return 0; fi
}

die() { echo "ERROR: $*" >&2; exit 1; }

# Demos whose expected executable is checked after installation.
# The first column is the run.sh key; the third column uses the same GPU and
# title shown by run_gui.sh.
DEMOS=(
  # Bugs is GeForce4 MX techdemo 19. Despite the folder layout being similar to
  # Grace, the executable is binaries/BugsGL.exe and it takes no command-line
  # argument: runme.bat launches it from that directory.
  "bugs|BugsGL.exe|GeForce4 MX - Bugs"
  # Twister is GeForce4 MX techdemo 20. The installer places twister.exe directly
  # under the demo directory; runme.bat only changes into that directory.
  "twister|twister.exe|GeForce4 MX - Twister"
  # Chameleon Lite is GeForce4 MX techdemo 21. The shipped distribution here is
  # an archive, not a Windows installer: the payload root is "Chameleon nV17"
  # and the executable is binaries/ChameleonGL.exe. It is kept as the Lite variant
  # beside the better GeForce3 Chameleon variant handled later.
  "chameleonlite|ChameleonGL.exe|GeForce4 MX - Chameleon (Lite version)"
  # Squid is the GeForce4 Ti techdemo 23. The executable and its display params
  # file live under Squid/binaries.
  "squid|Squid.exe|GeForce4 Ti - Squid"
  # Tidepool is the GeForce4 Ti techdemo 24. Its main executable is lower-case
  # tidepool.exe, installed in the Nvidia Demos folder named Tidepool.
  "tidepool|tidepool.exe|GeForce4 Ti - Tidepool"
  # Wolfman is the GeForce4 Ti techdemo 25. The installer labels it Wolfman, but
  # the installed folder is Werewolf and the executable is FurViewerGL.exe.
  "wolfman|FurViewerGL.exe|GeForce4 Ti - Wolfman"
  # Zoltar is GeForce3 techdemo 13. The installer uses InstallShield and places
  # the payload under bin/, with shipped launchers like zoltar_1024x768.bat.
  "zoltar|Zoltar.exe|GeForce3 - Zoltar the Magnificent"
  # Chameleon is GeForce3 techdemo 14. The installer installs the full version,
  # which contains both ChameleonDX.exe and ChameleonGL.exe. The GL product uses
  # the NV legacy OpenGL/Mesa path; the DX product uses the patched DXVK D3D8 path.
  "chameleon|ChameleonGL.exe|GeForce3 - Chameleon (OpenGL)"
  "chameleon-dx|ChameleonDX.exe|GeForce3 - Chameleon (Direct3D)"
  # Hair is GeForce3 techdemo 16. The distribution here is a RAR archive, not a
  # Windows installer. It contains vtxprog_curve.exe and glut32.dll under Hair/.
  "hair|vtxprog_curve.exe|GeForce3 - Hair"
  # Blobby Dinosaur is another GeForce3 vtxprog demo. The payload folder installed
  # by InstallShield is "Blobby Dinosaur" and the executable is vtxprog_warp.exe.
  "blobbydino|vtxprog_warp.exe|GeForce3 - Blobby Dinosaur"
  # Inferno is GeForce3 techdemo 17. Unlike the installer-based demos, this
  # distribution is a RAR containing one self-contained Inferno/inferno17.exe.
  "inferno|inferno17.exe|GeForce3 - Inferno"
  "bumpyshiny|bumpy_shiny_patch.exe|Bumpy Shiny Patch (OpenGL)"
  # Grace is the oldest GeForce4 Ti demo supported here (2002): OpenGL plus GLUT and
  # .vxp vertex-program files, no Cg runtime. Its executable is GraceGL.exe, not Grace.exe.
  "grace|GraceGL.exe|GeForce4 Ti - Grace"
  "gas|GasStation.exe|GeForce FX 5900 - Last Chance Gas"
  "vulcan|vulcan.exe|GeForce FX 5900 - Vulcan"
  "dusk|Dusk.exe|GeForce FX 5900 - Dusk"
  "duskultra|Dusk.exe|GeForce FX 5900 Ultra - Dusk Ultra"
  "dawn|Fairy.exe|GeForce FX 5800 - Dawn"
  "blobby|BlobbyDancer64.exe|GeForce FX 5200 - Blobby Dancer"
  "truck|Truck.exe|GeForce FX 5800 - Time Machine"
  "toys|DepthOfField.exe|GeForce FX 5800 - Toys"
  "cs|PirateShip.exe|GeForce 6800 - Clear Sailing"
  "timbury|BugLooker.exe|GeForce 6800 - Timbury"
  "nalu|mermaid.exe|GeForce 6800 - Nalu"
  "luna|Luna.exe|GeForce 7800 GTX - Luna"
  "mike|MadModMike.exe|GeForce 7800 GTX - Mad Mod Mike"
  "smoke|SMOKE_SIM.exe|GeForce 8800 GTX - Box of Smoke"
  "adrianne|Adrianne.exe|GeForce 8800 GTX - Adrianne"
  "froggy|Froggy.exe|GeForce 8800 GTX - Froggy"
  "froggylite|FroggyLite.exe|GeForce 8800 GTX - Froggy Lite"
  "cascades|cascades.exe|GeForce 8800 GTX - Cascades"
  "humanhead|HumanHead.exe|GeForce 8800 Ultra - Human Head"
  "ogre|Spellcraft.exe|GeForce FX 5200 - Ogre"
  "geoforms|geoforms.exe|GeForce 7800 GTX - GeoForms"
  "medusa|Medusa.exe|GeForce GTX 280 - Medusa"
)

# Installers are recognized by content (sha256 + size), not by filename.
# Users can rename installers; unrecognized .exe files are skipped and their
# hash is printed.  Add a supported installer only after verifying what it is.
# Dusk and Dusk Ultra are separate installers even though both contain Dusk.exe.
# The larger Froggy package is one installer and provides Froggy and Froggy Lite.
SUPPORTED_INSTALLERS=(
  "c805acabf0cdb667abc539dd3800ae6060be0c71ee197cbd341cfae9dca8e109|74014720|dawn|Dawn (GeForce FX 5800)"
  "cddd1f58b3b639841074987769df854ec1a40504c534b22e4311a9be651d2e93|89491325|gas|Last Chance Gas (GeForce FX 5900)"
  "1842dd6536dd5384e96cc2ed5feff4cc0492d6be3e5570d13bbae3c9d926ee2a|62943009|vulcan|Vulcan (GeForce FX 5900)"
  "037c14c2d15f1b5d7280bec436a6e3d04cd351594fc96bca3f842191344c3e7c|68388937|dusk|Dusk (GeForce FX 5900)"
  "fe18550c12ba3a1fabf546c1431539dc2f901477388db75d603c4dd1ff92bf31|87389789|duskultra|Dusk Ultra (GeForce FX 5900 Ultra)"
  "823f066b327f27224f6ccb48b4fe3614638e311aa27705abca2e06e761b41bae|65755625|toys|Toys (GeForce FX 5800)"
  "c362f08e88c478a683edf69de67911a6616ed58cee7d81003a7919b768c30768|70269992|truck|Time Machine (GeForce FX 5800)"
  "ae764c3907e596e3334ee480d7c788bd097d7a113eda2b565b1aa44708107cad|125215244|cs|Clear Sailing (GeForce 6800)"
  "d135395500f2c9c61eff174bb8c7643df79481824110f1c04e8eb40d76eedf03|125051857|timbury|Timbury (GeForce 6800)"
  "a360412386312462983084e64deb957d71f78cd722b80e8b963e9062526c50fb|138577963|nalu|Nalu (GeForce 6800)"
  "43b4ce68fbe563e71f59e6ee2f806a09860bc4f6fb9d2afffcaca7f6989345fd|19440910|blobby|Blobby Dancer (GeForce FX 5200)"
  "a6bab2887aac275d395cc43608127b3b44be485a96753b4087d32ff59e3904e4|138622843|luna|Luna (GeForce 7800 GTX)"
  "9d99e32451ccd93ac8cf784f95eb50df8dc6b239ff1f3530b82864357905eb2d|160203454|mike|Mad Mod Mike (GeForce 7800 GTX)"
  "550fbc1d7d55a987db7424a849b561fedd7007deea04f602711ef03ed9ff3476|6188097|smoke|Box of Smoke (GeForce 8800 GTX)"
  "99badefe252c2ece99ff24e3b19dadf489d5431d7369801b927a5a403593288f|102121724|adrianne|Adrianne (GeForce 8800 GTX)"
  "21a9775951dc7747b90388615064cb1cb38fa3e1d5f0ba1cc3917d2827782020|181559006|froggy|Froggy (GeForce 8800 GTX)"
  "42c31ba6a757375aa75c35f635ee6ce49c7c0c66fbe12cafb5ed38693ffed93f|201425211|froggy|Froggy and Froggy Lite (GeForce 8800 GTX)"
  "b2bad3b53482cfc1e454c2d1d4a838fe18e617932632735b18b08a50e4cce424|168633465|cascades|Cascades (GeForce 8800 GTX)"
  "e5532c43eb93dcd607c24445568b99b4575a8938ce6f7c4b0d13132531f4c054|250019329|ogre|Ogre (GeForce FX 5200)"
  "c223ba2953f8c3249d0aa0a52ea4d7c36a4ee2ea25afd7be9a12a20bead7f676|18437579|geoforms|GeoForms (GeForce 7800 GTX)"
  "bb28a30e9e79734c3ff0cea2e4fee77e0be3622d4139ac8e90e67b189c2cc3d8|106823847|humanhead|Human Head (GeForce 8800 Ultra)"
  "632d51c7a79c573536b093d1fa5f5693328145c981bdeda6210d3a1fcafb4f39|244975325|medusa|Medusa (GeForce GTX 200)"
  "2f94922bc0de2864edc9369d417b2a18a4dd3c603ea1b2456c5fa26dbda0af58|15181554|bugs|Bugs (GeForce4 MX)"
  "0b20bfc29fe81c0de56a6e5a1d6731548a393ce40ae22fa4886f6e9463ddd426|32594993|twister|Twister (GeForce4 MX)"
  "8efd46a78cee09f27d481a8eddc6860156dd7e3ab52f0bff181d23c089b8721d|1346740|blobbydino|Blobby Dinosaur (GeForce3)"
  "9dc66690ff589815c05fd73d3a839dc88a9ad801428a902d4bfa50f6bbf2c035|31026533|wolfman|Wolfman (GeForce4 Ti)"
  "e8cf98e1b5e084d2e45166557632266399cdf22fcb279a0248865b6562cd04a2|46055719|squid|Squid (GeForce4 Ti)"
  "294ece348ae2a7961e837cd450fbf1adffe2e882d22a5300e769dd3a3df41dad|65687900|tidepool|Tidepool (GeForce4 Ti)"
  "28299164e452a41e2d9e2b5c3e6968bd62955c3750c61628d1de4d333f831983|22458833|grace|Grace (GeForce4 Ti)"
  "9fcc33cf1ccb5136b5372e72bbc0cadb8fd488d08e1d1a27d17ce121e2e258bd|195288435|zoltar|Zoltar the Magnificent (GeForce3)"
  "d350471b337b207a0fb3b67abbff912ca4d5d1d984f8cf6ea6fe9512e4f5819c|47477688|chameleon|Chameleon (GeForce3)")

sha256_of() { sha256sum "$1" 2>/dev/null | cut -d' ' -f1; }

# Distributions that are not Windows installers: the payload is inside an archive.
# Recognition is by members inside the archive, not by the archive hash: the same
# demo can be repacked as RAR, ZIP or 7z, so a hash would be brittle.  The fields
# are: key | label | signature path | archive payload root | prefix target | exe.
# The signature path is matched case-insensitively after normalizing backslashes.
SUPPORTED_ARCHIVES=(
  "chameleonlite|GeForce4 MX - Chameleon (Lite version)|chameleon nv17/binaries/chameleongl.exe|Chameleon nV17|ChameleonLite|ChameleonGL.exe"
  "hair|GeForce3 - Hair|hair/vtxprog_curve.exe|Hair|Hair|vtxprog_curve.exe"
  "inferno|GeForce3 - Inferno|inferno/inferno17.exe|Inferno|Inferno|inferno17.exe"
  "bumpyshiny|Bumpy Shiny Patch (OpenGL, register combiners, texture shaders)|demos/opengl/bin/release/bumpy_shiny_patch.exe|*|BumpyShinyPatch|bin/release/bumpy_shiny_patch.exe"
)

find_archive_tool() {
    local c
    for c in 7z 7za 7zz; do
        if command -v "$c" >/dev/null 2>&1; then
            printf '%s\n' "$c"
            return 0
        fi
    done
    return 1
}

if [ -n "${NV_ARCHIVE_TOOL:-}" ]; then
    ARCHIVE_TOOL=$NV_ARCHIVE_TOOL
else
    ARCHIVE_TOOL=$(find_archive_tool || true)
fi

archive_candidate_find() {
    find "$1" -maxdepth 3 -type f \
        \( -iname '*.zip' -o -iname '*.rar' -o -iname '*.7z' \) -print0 2>/dev/null | sort -z
}

recognize_archive() {  # $1 = archive path; prints the SUPPORTED_ARCHIVES entry
    local f=$1 list norm entry esig
    [ -f "$f" ] || return 1
    [ -n "$ARCHIVE_TOOL" ] || return 1

    list=$("$ARCHIVE_TOOL" l -ba -- "$f" 2>/dev/null) || return 1
    norm=$(printf '%s\n' "$list" | tr '\\' '/' | tr 'A-Z' 'a-z')
    [ -n "$norm" ] || return 1

    for entry in "${SUPPORTED_ARCHIVES[@]}"; do
        IFS='|' read -r _ _ esig _ _ _ <<<"$entry"
        if printf '%s\n' "$norm" | grep -Fq -- "$esig"; then
            printf '%s\n' "$entry"
            return 0
        fi
    done
    return 1
}

recognize() {  # $1 = installer path; prints "key|label" when the content is known
    local f=$1 h sz e
    [ -f "$f" ] || return 1
    h=$(sha256_of "$f"); sz=$(stat -c %s "$f" 2>/dev/null)
    for e in "${SUPPORTED_INSTALLERS[@]}"; do
        IFS='|' read -r eh esz ekey elabel <<<"$e"
        if [ "$h" = "$eh" ] && [ "$sz" = "$esz" ]; then printf '%s|%s\n' "$ekey" "$elabel"; return 0; fi
    done
    return 1
}

# Roots of the installed demos inside the prefix.  The old code searched
# "NVIDIA Corporation" while the prefix actually contains "Nvidia Corporation": on Linux
# that is a different path, so every lookup silently failed and --verify claimed
# "0 of 10" with exit code 0.  Searching is now case-insensitive and the errors are not
# hidden any more: a missing directory must be visible, not swallowed by 2>/dev/null.
prefix_roots() {
    local r
    for r in \
        "$PREFIX/drive_c/Program Files (x86)/Nvidia Corporation/Nvidia Demos" \
        "$PREFIX/drive_c/Program Files (x86)/Nvidia Corporation/NVIDIA Demos" \
        "$PREFIX/drive_c/Program Files (x86)/NVIDIA Corporation/Nvidia Demos" \
        "$PREFIX/drive_c/Program Files (x86)/NVIDIA Corporation/NVIDIA Demos" \
        "$PREFIX/drive_c/Program Files (x86)/NVIDIA Corporation/NVidia demos" \
        "$PREFIX/drive_c/Program Files (x86)/nvidia corporation/nvidia demos" \
        "$PREFIX/drive_c/Program Files (x86)/nvidia corporation/Nvidia Demos" \
        "$PREFIX/drive_c/Program Files/Nvidia Corporation/Nvidia Demos" \
        "$PREFIX/drive_c/Program Files/Nvidia Corporation/NVIDIA Demos" \
        "$PREFIX/drive_c/Program Files/NVIDIA Corporation/Nvidia Demos" \
        "$PREFIX/drive_c/Program Files/NVIDIA Corporation/NVIDIA Demos" \
        "$PREFIX/drive_c/Program Files/NVIDIA Corporation/NVidia demos" \
        "$PREFIX/drive_c/Program Files/nvidia corporation/nvidia demos" \
        "$PREFIX/drive_c/Program Files/nvidia corporation/Nvidia Demos"
    do
        [ -d "$r" ] && printf '%s\n' "$r"
    done

    for r in "$PREFIX/drive_c/Program Files (x86)" "$PREFIX/drive_c/Program Files"; do
        [ -d "$r" ] || continue
        find "$r" -maxdepth 1 -type d -iname '*nvidia*' 2>/dev/null
    done
}

prefix_target_root() {  # $1 = normalised demo folder name under Nvidia Demos
    local name=$1 first="" r
    while IFS= read -r r; do
        [ -n "$r" ] || continue
        if [ -z "$first" ]; then first=$r; fi
        if [ -d "$r/$name" ]; then
            printf '%s\n' "$r/$name"
            return 0
        fi
    done < <(prefix_roots)

    if [ -n "$first" ]; then
        printf '%s\n' "$first/$name"
        return 0
    fi

    r="$PREFIX/drive_c/Program Files (x86)/Nvidia Corporation/Nvidia Demos"
    mkdir -p "$r" 2>/dev/null || return 1
    printf '%s\n' "$r/$name"
}

target_has_payload() {  # $1 = prefix target folder; $2 = expected executable
    local t=$1 e=$2
    [ -d "$t" ] || return 1
    find "$t" -type f -iname "$e" -print 2>/dev/null | grep -q .
}

find_archive_payload_root() {  # $1=tmp, $2=payload root name, $3=signature, $4=exe
    local tmp=$1 root=$2 sig=$3 exe=$4 d f lower dir
    [ -n "$tmp" ] || return 1

    # A `*` payload root means the archive's top-level tree must be preserved as
    # a whole. Bumpy Shiny Patch keeps MEDIA next to DEMOS, and its data-path
    # search walks up from the executable into that sibling tree.
    if [ "$root" = '*' ]; then
        find "$tmp" -type f -ipath "*$sig" -print -quit 2>/dev/null | grep -q . && {
            printf '%s\n' "$tmp"
            return 0
        }
        return 1
    fi

    if [ -n "$root" ]; then
        while IFS= read -r d; do
            [ -d "$d" ] || continue
            while IFS= read -r f; do
                lower=$(printf '%s' "$f" | tr 'A-Z' 'a-z')
                case "$lower" in
                    *"/$sig"*|*"$sig"*) printf '%s\n' "$d"; return 0 ;;
                esac
            done < <(find "$d" -type f -iname "$exe" 2>/dev/null)
        done < <(find "$tmp" -type d -iname "$root" 2>/dev/null | sort)
    fi

    while IFS= read -r f; do
        lower=$(printf '%s' "$f" | tr 'A-Z' 'a-z')
        case "$lower" in
            *"/$sig"*) printf '%s\n' "${f%/*/*}"; return 0 ;;
        esac
        dir=$(dirname "$f")
        if [ "$(basename "$dir")" = binaries ]; then
            printf '%s\n' "$(dirname "$dir")"
            return 0
        fi
    done < <(find "$tmp" -type f -iname "$exe" 2>/dev/null)
    return 1
}

extract_archive_payload() {
    local key=$1 archive=$2 label=$3 sig=$4 root=$5 target=$6 exe=$7
    local base tmp payload target_root fmt ext

    [ -n "$ARCHIVE_TOOL" ] || { say "  archive extraction skipped: no 7z tool available"; return 2; }
    [ -f "$archive" ] || { say "  archive missing: $archive"; return 2; }

    base=${NV_ARCHIVE_TMP:-$DIR/tmp}
    mkdir -p "$base" 2>/dev/null || base=${TMPDIR:-/tmp}
    tmp=$(mktemp -d "$base/nv-install-archive.XXXXXXXX") || {
        say "  archive extraction failed: cannot create a temporary directory"
        return 2
    }

    if ! "$ARCHIVE_TOOL" x -y -o"$tmp" -- "$archive" >/dev/null 2>&1; then
        say "  archive extraction failed: $archive (encrypted, multi-volume, or unsupported?)"
        rm -rf "$tmp"
        return 2
    fi

    payload=$(find_archive_payload_root "$tmp" "$root" "$sig" "$exe")
    if [ -z "$payload" ] || [ ! -d "$payload" ]; then
        say "  archive recognized, but the payload root was not found after extraction"
        rm -rf "$tmp"
        return 2
    fi

    target_root=$(prefix_target_root "$target") || {
        say "  cannot choose the prefix root for $target"
        rm -rf "$tmp"
        return 2
    }
    mkdir -p "$target_root" || {
        say "  cannot create the prefix target: $target_root"
        rm -rf "$tmp"
        return 2
    }

    if ! cp -a "$payload"/. "$target_root"/; then
        say "  cannot copy the archive payload into: $target_root"
        rm -rf "$tmp"
        return 2
    fi

    ext=$(printf '%s' "${archive##*.}" | tr 'A-Z' 'a-z')
    case "$ext" in
        rar)   fmt='rar archive' ;;
        zip)   fmt='zip archive' ;;
        7z)    fmt='7z archive' ;;
        exe)   fmt='self-extracting archive' ;;
        *)     fmt='archive' ;;
    esac
    printf '%s\n' \
        "nv-legacy archive install information" \
        "demo_key=$key" \
        "demo_label=$label" \
        "archive_name=$(basename "$archive")" \
        "archive_format=$fmt" \
        "archive_sha256=$(sha256_of "$archive")" \
        "signature=$sig" \
        "payload_root=$root" \
        "prefix_target=$target" \
        "expected_exe=$exe" \
        "extracted_at=$(date -u '+%Y-%m-%dT%H:%M:%SZ')" \
        > "$target_root/nv-install-archive-info.txt" 2>/dev/null || true

    if [ "${NV_ARCHIVE_KEEP:-0}" = "1" ]; then
        say "  archive temporary kept: $tmp"
    else
        rm -rf "$tmp"
    fi

    say "  extracted archive payload: $target_root"
    return 0
}

find_exe() {  # $1 = executable name; prints every path found, canonical copy FIRST
    local name=$1 r
    while IFS= read -r r; do
        [ -n "$r" ] || continue
        find "$r" -maxdepth 6 -iname "$name" -type f 2>/dev/null
    done < <(prefix_roots) | sort -u | awk '
        # prefer the canonical bin/ over the variant directories (Nalu/bin6600 was being
        # picked by find order, and it is the lighter GeForce 6600 build with two
        # "consume" lines commented out in demoparams.txt)
        { p=$0; pen=0; if (p ~ /\/bin(\/|$)/) pen=0; else pen=1; print pen "\t" p }
    ' | sort -k1,1 -k2 | cut -f2-
}

report() {   # prints the table; leaves REPORT_FOUND set to how many demos are present
    local found n=0 copie=0
    REPORT_FOUND=0
    printf "%-20s %-13s %-21s %-11s %s\n" "DEMO" "run.sh key" "EXECUTABLE" "STATE" "WHERE"
    for entry in "${DEMOS[@]}"; do
        IFS='|' read -r key exe desc <<<"$entry"
        disp=$(demo_short_name "$key" "$key")
        found=$(find_exe "$exe")
        if [ -n "$found" ]; then
            n=$((n+1))
            printf "%-20s %-13s %-21s %-11s %s\n" "$disp" "$key" "$exe" "INSTALLED" \
                "$(printf '%s' "$found" | head -1 | sed "s#^$PREFIX##")"
            if [ "$(printf '%s\n' "$found" | sed '/^$/d' | wc -l)" -gt 1 ]; then
                copie=$((copie+1))
                printf '          %s (%s copie nel prefisso; le altre: %s)\n' "-- attenzione" \
                    "$(printf '%s\n' "$found" | sed '/^$/d' | wc -l)" \
                    "$(printf '%s\n' "$found" | sed -n '2,$p' | sed "s#^$PREFIX##" | tr '\n' ' ')"
            fi
        else
            printf "%-20s %-13s %-21s %-11s\n" "$disp" "$key" "$exe" "not found"
        fi
    done
    REPORT_FOUND=$n
    say "installed demos found in this prefix: $n of ${#DEMOS[@]}   (demo con copie multiple: $copie)"
}

matches() {  # $1 installer filename, $2 --only filter; true when this installer is selected
    [ -z "$2" ] && return 0
    local f=$(printf '%s' "$1" | tr 'A-Z' 'a-z') u=$(printf '%s' "$2" | tr 'A-Z' 'a-z')
    case "$f" in *"$u"*) return 0 ;; esac
    # --also accepts the table key (nalu, cs, ...): the mapping to the installer file
    # is done by name, not by luck
    for entry in "${DEMOS[@]}"; do
        IFS='|' read -r key _ _ <<<"$entry"
        [ "$key" = "$u" ] || continue
        case "$key" in
            gas)     [[ $f == *gas* ]] ;;
            vulcan)  [[ $f == *vulcan* ]] ;;
            dusk)    [[ $f == *dusk* ]] ;;
            duskultra) [[ $f == *dusk*ultra* || $f == *duskultra* ]] ;;
            dawn)    [[ $f == *dawn* ]] ;;
            blobbydino) [[ $f == *blobby*dinosaur* || $f == *dinosaur* ]] ;;
            blobby)  [[ $f == *blobby* ]] ;;
            truck)   [[ $f == *truck* || $f == *time*machine* ]] ;;
            toys)    [[ $f == *toys* ]] ;;
            cs)      [[ $f == *sailing* || $f == *pirateship* ]] ;;
            timbury) [[ $f == *timbury* ]] ;;
            nalu)    [[ $f == *nalu* ]] ;;
            smoke)   [[ $f == *box*smoke* || $f == *smoke* ]] ;;
            adrianne) [[ $f == *adrianne* ]] ;;
            froggy|froggylite) [[ $f == *froggy* ]] ;;
            cascades) [[ $f == *cascades* ]] ;;
            ogre)     [[ $f == *ogre* ]] ;;
            geoforms) [[ $f == *geo*forms* || $f == *geoforms* ]] ;;
            zoltar) [[ $f == *zoltar* ]] ;;
            chameleon|chameleon-dx) [[ $f == *chameleon* && $f != *mark* ]] ;;
            hair) [[ $f == *hair* ]] ;;
            inferno) [[ $f == *inferno* ]] ;;
            bumpyshiny) [[ $f == *bumpy*shiny* ]] ;;
            humanhead) [[ $f == *human*head* || $f == *humanhead* ]] ;;
            *)       return 1 ;;
        esac
        return $?
    done
    return 1
}

matches_key() {   # $1 = chiave riconosciuta dalla tabella, $2 = valore di --only
    [ -z "$2" ] && return 0
    local k u
    k=$(printf '%s' "$1" | tr 'A-Z' 'a-z'); u=$(printf '%s' "$2" | tr 'A-Z' 'a-z')
    [ "$k" = "$u" ] && return 0
    # froggylite is not a separate installer: the larger Froggy installer provides
    # the FroggyLite payload. Allow --only froggylite to select the Froggy installer.
    [ "$k" = froggy ] && [ "$u" = froggylite ] && return 0
    # The full GeForce3 Chameleon installer installs both ChameleonGL.exe and
    # ChameleonDX.exe. Allow either product key to select that installer.
    [ "$k" = chameleon ] && [ "$u" = chameleon-dx ]
}

demo_for_installer() {
    local f=$(printf '%s' "$1" | tr 'A-Z' 'a-z')
    local key
    for key in gas vulcan dusk duskultra dawn blobbydino blobby truck toys cs timbury nalu smoke adrianne froggy froggylite cascades ogre geoforms humanhead zoltar chameleon hair inferno blobbydino bumpyshiny; do
        case "$key" in
            gas)     [[ $f == *gas* ]] && { echo gas; return; } ;;
            vulcan)  [[ $f == *vulcan* ]] && { echo vulcan; return; } ;;
            duskultra) [[ $f == *dusk*ultra* || $f == *duskultra* ]] && { echo duskultra; return; } ;;
            dusk)    [[ $f == *dusk* ]] && { echo dusk; return; } ;;
            dawn)    [[ $f == *dawn* ]] && { echo dawn; return; } ;;
            blobbydino) [[ $f == *blobby*dinosaur* || $f == *dinosaur* ]] && { echo blobbydino; return; } ;;
            blobby)  [[ $f == *blobby* ]] && { echo blobby; return; } ;;
            truck)   [[ $f == *truck* || $f == *time*machine* ]] && { echo truck; return; } ;;
            toys)    [[ $f == *toys* ]] && { echo toys; return; } ;;
            cs)      [[ $f == *sailing* || $f == *pirateship* ]] && { echo cs; return; } ;;
            timbury) [[ $f == *timbury* ]] && { echo timbury; return; } ;;
            nalu)    [[ $f == *nalu* ]] && { echo nalu; return; } ;;
            smoke)   [[ $f == *box*smoke* || $f == *smoke* ]] && { echo smoke; return; } ;;
            adrianne) [[ $f == *adrianne* ]] && { echo adrianne; return; } ;;
            froggy|froggylite) [[ $f == *froggy* ]] && { echo froggy; return; } ;;
            cascades) [[ $f == *cascades* ]] && { echo cascades; return; } ;;
            ogre) [[ $f == *ogre* ]] && { echo ogre; return; } ;;
            geoforms) [[ $f == *geo*forms* || $f == *geoforms* ]] && { echo geoforms; return; } ;;
            zoltar) [[ $f == *zoltar* ]] && { echo zoltar; return; } ;;
            chameleon|chameleon-dx) [[ $f == *chameleon* && $f != *mark* ]] && { echo chameleon; return; } ;;
            hair) [[ $f == *hair* ]] && { echo hair; return; } ;;
            inferno) [[ $f == *inferno* ]] && { echo inferno; return; } ;;
            bumpyshiny) [[ $f == *bumpy*shiny* ]] && { echo bumpyshiny; return; } ;;
            humanhead) [[ $f == *human*head* || $f == *humanhead* ]] && { echo humanhead; return; } ;;
        esac
    done
    echo "?"
}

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
        die "i686-w64-mingw32-gcc is required to build tools/nv_display_args.exe for the selected demo"
    bash "$script" || die "failed to build tools/nv_display_args.exe"
}

INSTALLER_FILES=()
INSTALLER_KEYS=()
INSTALLER_LABELS=()
SELECTED_FILES=()
SELECTED_KEYS=()
SELECTED_LABELS=()
PROGRESS_PID=""
PROGRESS_FIFO=""
PROGRESS_TMP_DIR=""

extract_single_quoted() {
    local file=$1
    local name=$2
    [ -f "$file" ] || return 1
    sed -n "s/^${name}='\(.*\)'$/\1/p" "$file" | head -n 1
}

demo_short_name() {
    local key=$1
    local fallback=$2
    local conf title

    conf=$DIR/confs/$key.conf
    if [ -f "$conf" ]; then
        title=$(extract_single_quoted "$conf" DEMO_TITLE)
        if [ -n "$title" ]; then
            printf '%s\n' "$title"
            return 0
        fi
    fi

    printf '%s\n' "${fallback:-$key}"
}

demo_display_name() {
    local key=$1
    local fallback=$2
    local conf title gpu

    conf=$DIR/confs/$key.conf
    if [ -f "$conf" ]; then
        title=$(extract_single_quoted "$conf" DEMO_TITLE)
        gpu=$(extract_single_quoted "$conf" DEMO_GPU)
        if [ -n "$title" ] && [ -n "$gpu" ]; then
            printf '%s (%s)\n' "$title" "$gpu"
            return 0
        fi
        if [ -n "$title" ]; then
            printf '%s\n' "$title"
            return 0
        fi
        if [ -n "$gpu" ]; then
            printf '%s\n' "$gpu"
            return 0
        fi
    fi

    printf '%s\n' "${fallback:-$key}"
}

collect_installers() {
    INSTALLER_FILES=()
    INSTALLER_KEYS=()
    INSTALLER_LABELS=()
    INSTALLER_KINDS=()
    INSTALLER_TARGETS=()
    INSTALLER_EXES=()
    INSTALLER_SIGS=()
    INSTALLER_ROOTS=()

    local f h rec k lbl seen="" seen_keys="" esig etarget eexe eroot
    [ -d "$INSTALLERS" ] || return 0

    while IFS= read -r -d '' f; do
        rec=$(recognize "$f") || continue
        h=$(sha256_of "$f")
        case "$seen" in *"|$h|"*) continue ;; esac
        seen="$seen|$h|"
        IFS='|' read -r k lbl <<<"$rec"
        INSTALLER_FILES+=("$f")
        INSTALLER_KEYS+=("$k")
        INSTALLER_LABELS+=("$(demo_display_name "$k" "$lbl")")
        INSTALLER_KINDS+=("exe")
        INSTALLER_TARGETS+=("")
        INSTALLER_EXES+=("")
        INSTALLER_SIGS+=("")
        INSTALLER_ROOTS+=("")
    done < <(find "$INSTALLERS" -maxdepth 3 -type f -iname '*.exe' -print0 2>/dev/null | sort -z)

    if [ -z "$ARCHIVE_TOOL" ] && archive_candidate_find "$INSTALLERS" | grep -qz .; then
        say "notice: archive candidates are present, but no 7z tool was found (7z, 7za or 7zz)"
        return 0
    fi

    while IFS= read -r -d '' f; do
        rec=$(recognize_archive "$f") || continue
        h=$(sha256_of "$f")
        case "$seen" in *"|$h|"*) continue ;; esac
        seen="$seen|$h|"
        IFS='|' read -r k lbl esig eroot etarget eexe <<<"$rec"
        case "$seen_keys" in *"|$k|"*) continue ;; esac
        seen_keys="$seen_keys|$k|"
        INSTALLER_FILES+=("$f")
        INSTALLER_KEYS+=("$k")
        INSTALLER_LABELS+=("$(demo_display_name "$k" "$lbl")")
        INSTALLER_KINDS+=("archive")
        INSTALLER_TARGETS+=("$etarget")
        INSTALLER_EXES+=("$eexe")
        INSTALLER_SIGS+=("$esig")
        INSTALLER_ROOTS+=("$eroot")
    done < <(archive_candidate_find "$INSTALLERS")
}

select_installers() {
    SELECTED_FILES=()
    SELECTED_KEYS=()
    SELECTED_LABELS=()
    SELECTED_KINDS=()
    SELECTED_TARGETS=()
    SELECTED_EXES=()
    SELECTED_SIGS=()
    SELECTED_ROOTS=()

    local i f k lbl name
    for i in "${!INSTALLER_FILES[@]}"; do
        f=${INSTALLER_FILES[$i]}
        k=${INSTALLER_KEYS[$i]}
        lbl=${INSTALLER_LABELS[$i]}
        name=$(basename "$f")
        matches "$name" "$ONLY" || continue
        matches_key "$k" "$ONLY" || continue
        SELECTED_FILES+=("$f")
        SELECTED_KEYS+=("$k")
        SELECTED_LABELS+=("$lbl")
        SELECTED_KINDS+=("${INSTALLER_KINDS[$i]:-exe}")
        SELECTED_TARGETS+=("${INSTALLER_TARGETS[$i]:-}")
        SELECTED_EXES+=("${INSTALLER_EXES[$i]:-}")
        SELECTED_SIGS+=("${INSTALLER_SIGS[$i]:-}")
        SELECTED_ROOTS+=("${INSTALLER_ROOTS[$i]:-}")
    done
}

progress_pick_tmp_dir() {
    local cand
    PROGRESS_TMP_DIR=${NV_PROGRESS_TMP:-}
    if [ -n "$PROGRESS_TMP_DIR" ]; then
        mkdir -p "$PROGRESS_TMP_DIR" 2>/dev/null && return 0
        PROGRESS_TMP_DIR=""
    fi

    for cand in "$DIR/tmp" "${XDG_RUNTIME_DIR:-}" /dev/shm "${TMPDIR:-}"; do
        [ -n "$cand" ] || continue
        mkdir -p "$cand" 2>/dev/null || continue
        [ -w "$cand" ] || continue
        PROGRESS_TMP_DIR=$cand
        return 0
    done

    return 1
}

progress_start() {
    [ "${GUI_PROGRESS:-0}" = 1 ] || return 0

    progress_pick_tmp_dir || {
        say "progress zenity disabled: cannot create a temporary progress file"
        GUI_PROGRESS=0
        return 1
    }

    PROGRESS_FIFO="$PROGRESS_TMP_DIR/nv-install-progress-$$.fifo"
    rm -f "$PROGRESS_FIFO"
    mkfifo "$PROGRESS_FIFO" 2>/dev/null || {
        say "progress zenity disabled: cannot create $PROGRESS_FIFO"
        GUI_PROGRESS=0
        return 1
    }

    zenity --title='NVIDIA techdemos installer' --width=760 --height=150 \
        --progress --text='# Preparing installers' --percentage=0 --no-cancel --auto-close \
        < "$PROGRESS_FIFO" &
    PROGRESS_PID=$!

    if ! exec 3<>"$PROGRESS_FIFO" 2>/dev/null; then
        kill "$PROGRESS_PID" 2>/dev/null || true
        wait "$PROGRESS_PID" 2>/dev/null || true
        rm -f "$PROGRESS_FIFO" 2>/dev/null || true
        PROGRESS_PID=""
        GUI_PROGRESS=0
        say "progress zenity disabled: cannot open $PROGRESS_FIFO"
        return 1
    fi

    return 0
}

progress_update() {
    [ "${GUI_PROGRESS:-0}" = 1 ] || return 0
    if ! printf '# %s\n' "$1" >&3 || ! printf '%s\n' "$2" >&3; then
        GUI_PROGRESS=0
        return 1
    fi
    return 0
}

progress_stop() {
    if [ "${GUI_PROGRESS:-0}" = 1 ]; then
        exec 3>&- || true
    fi

    if [ -n "$PROGRESS_PID" ]; then
        kill "$PROGRESS_PID" 2>/dev/null || true
        wait "$PROGRESS_PID" 2>/dev/null || true
        PROGRESS_PID=""
    fi

    if [ -n "$PROGRESS_FIFO" ]; then
        rm -f "$PROGRESS_FIFO" 2>/dev/null || true
        PROGRESS_FIFO=""
    fi
}

RUNTIME_ONLY=${RUNTIME_ONLY:-0}
while [ $# -gt 0 ]; do
    case "$1" in
        --list)       ACTION=list ;;
        --verify)     ACTION=verify ;;
        --dry-run)    ACTION=dry_run ;;
        --install)    ACTION=install ;;
        --selftest)   ACTION=selftest ;;
        --runtime-only) RUNTIME_ONLY=1 ;;
        --only)       [ $# -ge 2 ] || die "--only needs a name"; ONLY=$2; shift ;;
        --prefix)     [ $# -ge 2 ] || die "--prefix needs a directory"; PREFIX=$2; shift ;;
        --installers) [ $# -ge 2 ] || die "--installers needs a directory"; INSTALLERS=$2; INSTALLERS_USER_SET=1; shift ;;
        --no-gui)     GUI_OFF=1 ;;
        -h|--help)    sed -n '2,40p' "$0"; exit 0 ;;
        *)            die "unknown option: $1" ;;
    esac
    shift
done

if [ "$ACTION" = selftest ]; then
    # The witness has to tell "nothing happened" from "something happened", including the
    # subtle case where the FILE COUNT is the same but the BYTES are not (an installer that
    # rewrites or truncates without adding a file). Tested against a scratch tree, with no
    # wine and no real prefix, so it costs a second and can be run anywhere.
    tmp=$(mktemp -d "${TMPDIR:-/tmp}/nv_witness.XXXXXX") || die "mktemp failed"
    ok=0; ko=0
    export PREFIX=$tmp
    mkdir -p "$PREFIX/drive_c/Program Files/x"
    printf 'aaa\n' > "$PREFIX/drive_c/Program Files/x/one.txt"
    printf 'bbbb\n' > "$PREFIX/drive_c/Program Files/x/two.txt"
    w1=$(prefix_witness); w2=$(prefix_witness)
    if [ "$(witness_changed "$w1" "$w2")" = uguale ]; then
        echo "  ok   stesso stato -> uguale ($w1)"; ok=$((ok+1))
    else echo "  FAIL stesso stato dovrebbe dare uguale"; ko=$((ko+1)); fi
    printf 'ccc\n' > "$PREFIX/drive_c/Program Files/x/three.txt"
    w3=$(prefix_witness)
    if [ "$(witness_changed "$w2" "$w3")" = cambiato ]; then
        echo "  ok   file aggiunto -> cambiato ($w2 -> $w3)"; ok=$((ok+1))
    else echo "  FAIL file aggiunto non rilevato"; ko=$((ko+1)); fi
    printf 'x\n' > "$PREFIX/drive_c/Program Files/x/three.txt"
    w4=$(prefix_witness)
    if [ "$(witness_changed "$w3" "$w4")" = cambiato ]; then
        echo "  ok   stesso numero di file, byte diversi -> cambiato ($w3 -> $w4)"; ok=$((ok+1))
    else echo "  FAIL sola variazione di byte non rilevata"; ko=$((ko+1)); fi
    # The witness does NOT claim to detect every modification: rewriting a file with the
    # same number of bytes is invisible to it by design (count and byte sum unchanged).
    # That is why the expected-executable check stays in place as well. Asserting the
    # limitation here keeps it written down instead of hidden.
    # "bbbb\n" is 5 bytes; "cccc\n" is 5 bytes too, so file count AND byte sum are both
    # unchanged while the content differs. That is the blind spot, asserted as such.
    printf 'cccc\n' > "$PREFIX/drive_c/Program Files/x/two.txt"
    w6=$(prefix_witness)
    if [ "$(witness_changed "$w4" "$w6")" = uguale ]; then
        echo "  ok   LIMITE NOTO: stesso conteggio e stessi byte, contenuto diverso -> il testimone non lo vede"; ok=$((ok+1))
    else echo "  FAIL il limite documentato non corrisponde al comportamento"; ko=$((ko+1)); fi
    rm -f "$PREFIX/drive_c/Program Files/x/one.txt"
    w5=$(prefix_witness)
    if [ "$(witness_changed "$w4" "$w5")" = cambiato ]; then
        echo "  ok   file rimosso -> cambiato"; ok=$((ok+1))
    else echo "  FAIL rimozione non rilevata"; ko=$((ko+1)); fi
    rm -rf "$tmp"
    echo "SELFTEST_TESTIMONE=$([ $ko -eq 0 ] && echo PASSO || echo FALLITO) ($ok ok, $ko falliti)"
    [ $ko -eq 0 ] || exit 1
    exit 0
fi

# A scan/verify should not require an installer directory that the user may have
# deliberately cleaned away, and should not require Wine just to read the prefix.
# Those dependencies apply only when ACTION=install actually runs setup payloads.
GUI_ENABLED=0
GUI_PROGRESS=0
if [ "$ACTION" = install ] && [ "$DEFAULT_ARGS" = 1 ] && [ "$GUI_OFF" != 1 ]; then
    if command -v zenity >/dev/null 2>&1 && [ -n "${DISPLAY:-}" ]; then
        GUI_ENABLED=1
        GUI_PROGRESS=1
    else
        say "guided zenity flow unavailable: using the terminal install path"
    fi
fi

if [ "$GUI_ENABLED" = 1 ] && [ "$INSTALLERS_USER_SET" = 0 ]; then
    if [ -d "$DIR/techdemo_installers" ]; then
        INSTALLERS=$DIR/techdemo_installers
    else
        selected=$(zenity --title='NVIDIA techdemos' --file-selection \
            --directory --text='Select the folder containing the NVIDIA techdemo installers') ||
            die "installer folder selection canceled"
        [ -d "$selected" ] || die "selected installer folder is not a directory: $selected"
        INSTALLERS=$(cd "$selected" && pwd)
    fi
fi

if [ "$ACTION" = install ]; then
    [ -x "$WINE" ] || die "wine not found: $WINE (run ./build.sh --release or ./build.sh first, or set NV_WINE=/path/to/wine)"
    [ -d "$INSTALLERS" ] || die "installer directory not found: $INSTALLERS
  put the installer .exe files there (also searched: $DIR/../techdemo_installers and
  \$HOME/techdemo_installers), or pass --installers DIR"
fi

if [ "$ACTION" = list ] || [ "$ACTION" = verify ] || [ "$ACTION" = dry_run ]; then
    if [ "$ACTION" != verify ] && [ -d "$INSTALLERS" ]; then
        say "installers in $INSTALLERS (riconoscimento per contenuto, non per nome file)"
        shopt -s nullglob
        for f in "$INSTALLERS"/*.exe; do
            rec=$(recognize "$f")
            if [ -n "$rec" ]; then
                IFS='|' read -r k lbl <<<"$rec"
                disp=$(demo_display_name "$k" "$lbl")
                mod='(installazione interattiva)'
                printf '  SCELTO   %-58s -> %-11s %-20s %s\n' "$(basename "$f")" "$k" "$disp" "$mod"
            else
                printf '  SCARTATO %-58s   contenuto non nella tabella dei supportati; sha256=%s\n' \
                    "$(basename "$f")" "$(sha256_of "$f")"
            fi
        done

        if [ -n "$ARCHIVE_TOOL" ]; then
            while IFS= read -r -d '' f; do
                rec=$(recognize_archive "$f")
                if [ -n "$rec" ]; then
                    IFS='|' read -r k lbl _ _ _ _ <<<"$rec"
                    disp=$(demo_display_name "$k" "$lbl")
                    printf '  SCELTO   %-58s -> %-11s %-20s %s\n' "$(basename "$f")" "$k" "$disp" "(estrazione archivio con 7z)"
                else
                    printf '  SCARTATO %-58s   archivio non riconosciuto per contenuto; sha256=%s\n' \
                        "$(basename "$f")" "$(sha256_of "$f")"
                fi
            done < <(archive_candidate_find "$INSTALLERS")
        elif archive_candidate_find "$INSTALLERS" | grep -qz .; then
            printf '  NOTICE   no archive tool found (7z, 7za or 7zz); archive candidates will not be installed\n'
        fi
        echo
    fi
    if [ "$ACTION" = dry_run ]; then
        say "dry run: nessun eseguibile verra' lanciato; questi lo sarebbero"
        collect_installers
        select_installers
        for i in "${!SELECTED_FILES[@]}"; do
            kind=${SELECTED_KINDS[$i]:-exe}
            if [ "$kind" = archive ]; then
                printf '  %-20s %-8s %s [archivio/7z]\n' "${SELECTED_LABELS[$i]}" "${SELECTED_KEYS[$i]}" "${SELECTED_FILES[$i]}"
            else
                printf '  %-20s %-8s %s [interattivo]\n' "${SELECTED_LABELS[$i]}" "${SELECTED_KEYS[$i]}" "${SELECTED_FILES[$i]}"
            fi
        done
        echo
    fi
    report
    # Una verifica che non trova nulla non deve uscire 0: cosi' la ricerca con le
    # maiuscole sbagliate e' rimasta nascosta (stampava "0 of 10" e ritorno' successo).
    if [ "${REPORT_FOUND:-0}" = "0" ]; then
        echo "VERIFICA: nessuna demo trovata nel prefisso: $PREFIX" >&2
        exit 1
    fi
    exit 0
fi

# --- prefix ----------------------------------------------------------------
if [ ! -f "$PREFIX/system.reg" ]; then
    say "creating the prefix: $PREFIX"
    export WINEPREFIX="$PREFIX" WINEDEBUG=-all WINE_USE_EGL=0
    "$WINE" wineboot --init || die "wineboot --init failed (RC=$?)"
    say "prefix ready"
else
    say "prefix already present: $PREFIX"
fi
export WINEPREFIX="$PREFIX" WINE_USE_EGL=0
# Without this Wine asks to install Mono with a GUI dialog, which blocks the run
# (same note as in run.sh).
export WINEDLLOVERRIDES="${WINEDLLOVERRIDES:-mscoree=,mshtml=}"

# --- install ---------------------------------------------------------------
shopt -s nullglob
scelti=0
falliti=0

# We scan recursively, recognize by content, then let --only select what runs. The
# installer directory may contain duplicates or renamed files; the recognized entries
# are the ones launched, always interactively.
collect_installers
select_installers
scelti=${#SELECTED_FILES[@]}
total_found=$(find "$INSTALLERS" -maxdepth 3 -type f \
    \( -iname '*.exe' -o -iname '*.zip' -o -iname '*.rar' -o -iname '*.7z' \) \
    2>/dev/null | wc -l)
scartati=$((total_found - ${#INSTALLER_FILES[@]}))
[ "$scartati" -ge 0 ] || scartati=0

if [ "$scelti" -eq 0 ] && [ "$RUNTIME_ONLY" != 1 ]; then
    if [ "$GUI_PROGRESS" = 1 ]; then
        zenity --error --title='NVIDIA techdemos installer' --text="No supported installer was found in: $INSTALLERS" || true
    fi
    die "no supported installer found in $INSTALLERS"
fi

trap progress_stop EXIT INT TERM
progress_start

if [ "$RUNTIME_ONLY" != 1 ]; then
for i in "${!SELECTED_FILES[@]}"; do
    file=${SELECTED_FILES[$i]}
    dkey=${SELECTED_KEYS[$i]}
    dlabel=${SELECTED_LABELS[$i]}
    name=$(basename "$file")
    total=${#SELECTED_FILES[@]}
    index=$((i + 1))
    start_pct=$(( (index - 1) * 100 / total ))
    done_pct=$(( index * 100 / total ))

    kind=${SELECTED_KINDS[$i]:-exe}
    atarget=${SELECTED_TARGETS[$i]:-}
    aexe=${SELECTED_EXES[$i]:-}
    asign=${SELECTED_SIGS[$i]:-}
    aroot=${SELECTED_ROOTS[$i]:-}

    if [ "$kind" = archive ]; then
        say "archive: $name"
    else
        say "installer: $name"
    fi
    progress_update "Installer $index/$total: $dlabel" "$start_pct"
    prima=$(prefix_witness)     # fingerprint of drive_c before this installer runs

    if [ "$kind" = archive ]; then
        target_root=$(prefix_target_root "$atarget") || target_root=""
        if [ -n "$target_root" ] && target_has_payload "$target_root" "$aexe"; then
            say "  archive already installed in the prefix: $target_root"
            progress_update "Completed: $dlabel" "$done_pct"
            continue
        fi

        extract_archive_payload "$dkey" "$file" "$dlabel" "$asign" "$aroot" "$atarget" "$aexe"
        rc=$?
        if [ "$rc" -ne 0 ]; then
            falliti=$((falliti+1))
            progress_update "Completed: $dlabel" "$done_pct"
            continue
        fi
        say "  archive exited RC=$rc - which proves nothing, so the files are checked below"
    else
        say "  interactive mode: click Next / Install / Finish in the installer window."
        say "  the default directory used by these techdemos is normally:"
        say "  C:\\Program Files (x86)\\NVIDIA Corporation\\NVidia demos\\<name>"
        "$WINE" "$file"
        rc=$?
        # Force the whole Wine session down between installers.  Some old setup payloads
        # leave helper processes behind, for example IKernel.exe, and the next installer
        # can fail because the previous setup is still sitting in the background.
        "$WINE" wineserver -k -w 2>/dev/null
        say "  installer exited RC=$rc - which proves nothing, so the files are checked below"
    fi

    dopo=$(prefix_witness)
    if [ "$(witness_changed "$prima" "$dopo")" = uguale ]; then
        # Nothing at all was written: whatever the exit code said, this installer did not
        # install. Counted as a failure so the summary cannot claim a clean run.
        say "  FALLITO: il prefisso non e' cambiato per niente (witness $dopo identica a prima): l'installer non ha scritto file"
        falliti=$((falliti+1))
    else
        say "  witness prefisso: $prima -> $dopo (file scritti dall'installer)"
    fi

    # The exit code of Wine proves nothing: an installer can exit RC=0 without installing
    # the expected payload. Keep the expected-executable check.
    exp=""
    for entry in "${DEMOS[@]}"; do
        IFS='|' read -r k e _ <<<"$entry"; [ "$k" = "$dkey" ] && exp=$e
    done
    if [ -n "$exp" ]; then
        if [ -n "$(find_exe "$exp")" ]; then
            say "  verificato: $exp presente nel prefisso"

        else
            say "  FALLITO: $name e' uscito con RC=$rc ma $exp NON risulta nel prefisso"
            falliti=$((falliti+1))
        fi
    fi

    progress_update "Completed: $dlabel" "$done_pct"
done
fi

progress_stop
trap - EXIT INT TERM

say "scelti: $scelti   non riconosciuti o saltati: $scartati   installazioni fallite: $falliti"

# Some demo configs call tools/nv_display_args.exe to read or rewrite their args files.
# Like the Timbury companion, build the helper only when one of the selected installers
# provides a demo whose config needs it.
uses_display_args_helper() {
    local cfg=$DIR/confs/$1.conf
    [ -f "$cfg" ] && grep -q 'tools/nv_display_args\.exe' "$cfg"
}

need_display_args_helper=0
if [ "$scelti" -gt 0 ]; then
    for dkey in "${SELECTED_KEYS[@]}"; do
        [ -n "$dkey" ] || continue
        if uses_display_args_helper "$dkey"; then
            need_display_args_helper=1
            break
        fi
    done
fi

if [ "$need_display_args_helper" = 1 ]; then
    ensure_display_args_helper
fi

NV_DXVK_DIR=${NV_DXVK_PREFIX:-}
if [ -z "$NV_DXVK_DIR" ]; then
    if [ -d "$DIR/build-release/dxvk/x32" ]; then
        NV_DXVK_DIR="$DIR/build-release/dxvk/x32"
    else
        NV_DXVK_DIR="$DIR/build/dxvk/x32"
    fi
fi

# Timbury needs companion files, not a modified installer payload.  The tools
# refuse to touch anything except the known BugLooker.exe hash and write their
# files next to it.  The product companion is the race winmm.dll: it leaves
# BugLooker.exe original and patches the startup steering loop in memory.
# It is built from the repo sources (NASM cave, generated C, MinGW), not copied
# from a stale binary.
if [ -x "$DIR/tools/nv_timbury_race_winmm_patch.py" ] && command -v python3 >/dev/null 2>&1; then
    first_timbury=$(find_exe BugLooker.exe | head -1)
    if [ -n "$first_timbury" ]; then
        if python3 "$DIR/tools/nv_timbury_race_winmm_patch.py" "$first_timbury"; then
            say "  Timbury race companion built and installed"
        else
            say "  FAILED: Timbury race winmm.dll was not created; run.sh timbury may start badly"
            falliti=$((falliti+1))
        fi
    fi
fi

# Cascades needs runtime files beside cascades.exe, not a modified installer
# payload: patched 32-bit DXVK DLLs, the custom D3DX10 shim, and a local dxvk.conf.
# The args.txt file stays untouched: the demo owns its display-mode choice.
setup_cascades_runtime() {
    local exe=$1 bin dll need_dxvk=0 old
    local dlls=(d3d10core.dll d3d11.dll dxgi.dll d3d8.dll d3d9.dll)
    local shim_src="$DIR/tools/nv_d3dx10_shim.c"
    local shim_def="$DIR/tools/nv_d3dx10_shim.def"

    bin=$(cd "$(dirname "$exe")" && pwd)

    for dll in "${dlls[@]}"; do
        [ -f "$NV_DXVK_DIR/$dll" ] || need_dxvk=1
    done
    if [ "$need_dxvk" = 1 ] && [ -x "$DIR/build.sh" ]; then
        say "  Cascades: patched DXVK x32 DLLs missing, building DXVK"
        "$DIR/build.sh" --dxvk-only || return 1
    fi

    for dll in "${dlls[@]}"; do
        [ -f "$NV_DXVK_DIR/$dll" ] || {
            echo "  ERROR: missing DXVK DLL: $NV_DXVK_DIR/$dll" >&2
            return 1
        }
        cp -f "$NV_DXVK_DIR/$dll" "$bin/$dll"
    done

    # A file named d3d10.dll can hide Wine's builtin d3d10. run.sh binds Wine's
    # d3d10 plus DXVK d3d10core, so move an old wrong wrapper out of the way.
    if [ -e "$bin/d3d10.dll" ]; then
        mv -f "$bin/d3d10.dll" "$bin/d3d10.dll.before_cascades_setup_$(date +%Y%m%d_%H%M%S)"
    fi

    [ -f "$shim_src" ] && [ -f "$shim_def" ] || {
        echo "  ERROR: Cascades D3DX10 shim sources are missing" >&2
        return 1
    }
    command -v i686-w64-mingw32-gcc >/dev/null 2>&1 || {
        echo "  ERROR: i686-w64-mingw32-gcc is required to build Cascades/bin/d3dx10.dll" >&2
        return 1
    }
    i686-w64-mingw32-gcc -shared -O2 -std=gnu17 -w \
        -o "$bin/d3dx10.dll" "$shim_src" "$shim_def" \
        -Wl,--kill-at -Wl,--enable-stdcall-fixup -lkernel32 || return 1

    # Remove old verbose shim outputs. They are diagnostic-only and used to grow.
    for old in "$bin/nv_d3dx10_expanded.log" "$bin/nv_d3dx10_preprocess.log" "$bin/nv_d3dx10_final.log" \
              "$bin/nv_d3dx10_shader_"*.cso "$bin/nv_d3dx10_mem_shader_"*.cso; do
        [ -e "$old" ] && rm -f "$old"
    done

    if [ ! -f "$bin/dxvk.conf" ]; then
        cat > "$bin/dxvk.conf" <<'NV_CASCADES_DXVKCONF'
dxgi.customVendorId = 10de
dxgi.customDeviceId = 0191
dxgi.customDeviceDesc = "NVIDIA GeForce 8800 GTX"
dxvk.maxFrameRate = 60
NV_CASCADES_DXVKCONF
    fi
}
first_cascades=$(find_exe cascades.exe | head -1)
if [ -n "$first_cascades" ]; then
    if setup_cascades_runtime "$first_cascades"; then
        say "  Cascades DXVK and D3DX10 shim installed next to cascades.exe"
    else
        say "  FAILED: Cascades runtime files were not completed; run.sh cascades will be missing DXVK or d3dx10.dll"
        falliti=$((falliti+1))
    fi
fi

# GeoForms needs patched 32-bit DXVK d3d9.dll and dxgi.dll next to geoforms.exe.
# The installed args.txt is left untouched: the demo discovers its display mode.
setup_geoforms_runtime() {
    local exe=$1 bin dll src
    bin=$(cd "$(dirname "$exe")" && pwd)
    [ -d "$NV_DXVK_DIR" ] || {
        echo "  ERROR: DXVK 32-bit directory not found: $NV_DXVK_DIR" >&2
        return 1
    }

    for dll in d3d9.dll dxgi.dll; do
        src="$NV_DXVK_DIR/$dll"
        [ -f "$src" ] || {
            echo "  ERROR: missing DXVK DLL: $src" >&2
            return 1
        }
        if [ -f "$bin/$dll" ] && [ ! -f "$bin/$dll.before_geoforms_setup" ]; then
            cp -f "$bin/$dll" "$bin/$dll.before_geoforms_setup"
        fi
        cp -f "$src" "$bin/$dll"
    done

    if [ ! -f "$bin/dxvk.conf" ]; then
        cat > "$bin/dxvk.conf" <<'NV_GEOFORMS_DXVKCONF'
dxgi.customVendorId = 10de
dxgi.customDeviceId = 0090
dxgi.customDeviceDesc = "NVIDIA GeForce 7800 GTX"
dxvk.maxFrameRate = 60
NV_GEOFORMS_DXVKCONF
    fi
}
first_geoforms=$(find_exe geoforms.exe | head -1)
if [ -n "$first_geoforms" ]; then
    if setup_geoforms_runtime "$first_geoforms"; then
        say "  GeoForms DXVK installed next to geoforms.exe"
    else
        say "  FAILED: GeoForms runtime files were not completed; run.sh geoforms may not start"
        falliti=$((falliti+1))
    fi
fi

# The full GeForce3 Chameleon installer provides both ChameleonGL.exe and
# ChameleonDX.exe. ChameleonDX.exe imports d3d8.dll, so the DX variant uses the
# patched DXVK D3D8 module. The OpenGL product needs no runtime copy step.
setup_chameleon_runtime() {
    local exe=$1 bin dll src
    bin=$(cd "$(dirname "$exe")" && pwd)
    [ -d "$NV_DXVK_DIR" ] || {
        echo "  ERROR: DXVK 32-bit directory not found: $NV_DXVK_DIR" >&2
        return 1
    }

    for dll in d3d8.dll d3d9.dll dxgi.dll; do
        src="$NV_DXVK_DIR/$dll"
        [ -f "$src" ] || {
            echo "  ERROR: missing DXVK DLL: $src" >&2
            return 1
        }
        if [ -f "$bin/$dll" ] && [ ! -f "$bin/$dll.before_chameleon_setup" ]; then
            cp -f "$bin/$dll" "$bin/$dll.before_chameleon_setup"
        fi
        cp -f "$src" "$bin/$dll"
    done

    if [ ! -f "$bin/dxvk.conf" ]; then
        cat > "$bin/dxvk.conf" <<'NV_CHAMELEON_DXVKCONF'
dxgi.customVendorId = 10de
dxgi.customDeviceId = 0320
dxgi.customDeviceDesc = "NVIDIA GeForce3"
dxvk.maxFrameRate = 60
NV_CHAMELEON_DXVKCONF
    fi
}
first_chameleon_dx=$(find_exe ChameleonDX.exe | head -1)
if [ -n "$first_chameleon_dx" ]; then
    if setup_chameleon_runtime "$first_chameleon_dx"; then
        say "  Chameleon DX runtime: patched DXVK D3D8 modules installed next to ChameleonDX.exe"
    else
        say "  FAILED: Chameleon DX runtime files were not completed; run.sh chameleon-dx may not start"
        falliti=$((falliti+1))
    fi
fi

# Medusa needs three Microsoft redistributable DLLs that its installer does not
# deliver under Wine, plus the patched 32-bit DXVK DLLs and a local dxvk.conf.
# Who imports what was read out of the payloads with objdump -p:
#   Medusa.exe, MedusaLoading.exe -> d3dx10_37.dll, which in turn loads d3dcompiler_37.dll
#   NVDemoSetup.exe               -> MFC80.DLL and the Visual C++ 2005 CRT
# Provenance and the pinned hashes live in tools/medusa_redist_dlls/doc.md.  The
# demo owns bin/args.txt and bin/displayArgs.txt, and neither is touched here.
MEDUSA_REDIST_HASHES=(
  "mfc80.dll|ceef5aa7f9e6504bce15b72b29dbee6430370baa6a52f82cf4f2857568d11709"
  "d3dx10_37.dll|61aaf973712f848b24c3e769e3252248ece96db63f206de0ca7ff43d9ed87a51"
  "d3dcompiler_37.dll|715876d15b590936e4d32602a764d810650eec134922b32eea742e2fa71791c1"
  "d3dcompiler_39.dll|b99b655abc4ec45851cc2acdb7a348e739687200a4fe3be9c35d6738dd61112f"
  "d3dcompiler_43.dll|2f23182ec6f4889397ac4bf03d62536136c5bdba825c7d2c4ef08c827f3a8a1c"
  "d3dx10_43.dll|56fcd13650fd1f075743154e8c48465dd68a236ab8960667d75373139d2631bf"
)

setup_medusa_runtime() {
    local exe=$1 bin dll src entry h missing=0 crt_dir
    bin=$(cd "$(dirname "$exe")" && pwd)
    local redist="$DIR/tools/medusa_redist_dlls"
    [ -d "$NV_DXVK_DIR" ] || {
        echo "  ERROR: DXVK 32-bit directory not found: $NV_DXVK_DIR" >&2
        return 1
    }
    [ -d "$redist" ] || {
        echo "  ERROR: $redist is missing; see tools/medusa_redist_dlls/doc.md" >&2
        return 1
    }

    # Copy a redist DLL only when the hash in bin is not the pinned one, so a
    # second run changes nothing and a foreign build already sitting in bin is
    # reported instead of being silently kept.  What was there before is kept.
    for entry in "${MEDUSA_REDIST_HASHES[@]}"; do
        IFS='|' read -r dll h <<<"$entry"
        if [ ! -f "$redist/$dll" ]; then
            echo "  ERROR: $redist/$dll is missing" >&2
            missing=$((missing+1))
            continue
        fi
        if [ "$(sha256_of "$redist/$dll")" != "$h" ]; then
            # The shipped file changed: the table here and tools/medusa_redist_dlls/doc.md
            # must be updated in the same change, never quietly.
            echo "  ERROR: $redist/$dll does not match its pinned hash" >&2
            missing=$((missing+1))
            continue
        fi
        if [ -f "$bin/$dll" ] && [ "$(sha256_of "$bin/$dll")" = "$h" ]; then
            say "  $dll already in place (hash matches)"
            continue
        fi
        if [ -f "$bin/$dll" ] && [ ! -f "$bin/$dll.before_medusa_setup" ]; then
            cp -f "$bin/$dll" "$bin/$dll.before_medusa_setup"
        fi
        cp -f "$redist/$dll" "$bin/$dll"
        say "  installed $dll next to Medusa.exe"
    done

    # Medusa compiles its shaders at run time through D3DX10 plus D3DCompiler, and Wine
    # registers d3dx10_* and d3dcompiler_* as BUILTIN module names.  Without the native
    # override in confs/medusa.conf the compilation goes through Wine's proxy and
    # vkd3d's HLSL compiler, which miscompiles this demo: the characters come out with
    # deformed geometry and both executables fault.  Measured on a from-scratch prefix
    # with the demo's shader caches purged between runs (vkd3d compile lines / page
    # faults): Wine's proxies with no override 508/2, the same proxies with the override
    # 508/2, the five DLLs below next to the exe with the override 0/0, and only two of
    # them (d3dx10_37 + d3dcompiler_39) 0/2.  So the five belong together, and they are
    # what makes a system-wide DirectX install unnecessary.
    #
    # The check is a post-condition on the hashes just installed rather than a search
    # for a vendor string: Wine ships proxies under the same file names whose version
    # resource also reads "Microsoft Corporation", so a string test passes on the broken
    # files.  The version numbers of the real ones (9.19 / 9.22 / 9.24 / 9.29.952.x) are
    # recorded in tools/medusa_redist_dlls/doc.md, and the hash is what this compares.
    local bad=0 f2
    for entry in "${MEDUSA_REDIST_HASHES[@]}"; do
        IFS='|' read -r dll h <<<"$entry"
        [ "$dll" = mfc80.dll ] && continue
        f2="$bin/$dll"
        if [ ! -f "$f2" ] || [ "$(sha256_of "$f2")" != "$h" ]; then
            say "  WARNING: $dll in the demo folder is not the pinned Microsoft build"
            bad=$((bad+1))
        fi
    done
    if [ "$bad" = 0 ]; then
        say "  shader compiler chain in place (five Microsoft D3DX10/D3DCompiler DLLs next to the exe)"
    else
        say "  WARNING: the shader compiler chain is incomplete; Medusa will run with deformed geometry."
        say "           Re-run this installer step, or see tools/medusa_redist_dlls/doc.md."
    fi

    # NVDemoSetup.exe needs the VC80 CRT.  The official redistributor installs it
    # side by side under winsxs; when the prefix already has it, a copy next to the
    # demo keeps the configuration panel independent of the manifest lookup.  When
    # it is not there, say so: a missing CRT only breaks medusa-config, not the demo.
    crt_dir=$(find "$PREFIX/drive_c/windows/winsxs" -maxdepth 1 -type d \
        -iname 'x86_microsoft.vc80.crt_*' 2>/dev/null | sort | tail -1)
    for dll in msvcr80.dll msvcp80.dll msvcm80.dll; do
        [ -f "$bin/$dll" ] && continue
        if [ -n "$crt_dir" ] && [ -f "$crt_dir/$dll" ]; then
            cp -f "$crt_dir/$dll" "$bin/$dll"
            say "  copied $dll from $crt_dir (needed by NVDemoSetup.exe)"
        else
            say "  WARNING: $dll not found in the prefix; ./run.sh medusa-config may not start"
        fi
    done

    for dll in d3d10core.dll d3d11.dll dxgi.dll; do
        src="$NV_DXVK_DIR/$dll"
        [ -f "$src" ] || {
            echo "  ERROR: missing DXVK DLL: $src" >&2
            missing=$((missing+1))
            continue
        }
        if [ -f "$bin/$dll" ] && [ ! -f "$bin/$dll.before_medusa_setup" ]; then
            cp -f "$bin/$dll" "$bin/$dll.before_medusa_setup"
        fi
        cp -f "$src" "$bin/$dll"
    done

    # The demo was made for a GeForce GTX 2xx, so it is told it runs on a GTX 280.
    # No frame rate limit here: Medusa is fine above 60 and its own
    # bin/displayArgs.txt decides about vsync.  Validated on this machine on two
    # different displays, measured with xrandr: HDMI at 1920x1080 60 Hz and
    # DisplayPort at 3840x2160 239.99 Hz.  The demo presents correctly on both, and
    # on the 60 Hz panel it reaches 60.0 frames per second with no limiter in
    # dxvk.conf, which is its own vsync and not the panel.
    # Caveat kept on purpose: the film timeline follows the frame counter, so scene
    # durations in wall clock terms change with the frame rate.  That is the demo
    # owning its pacing, not something this launcher should override.
    if [ ! -f "$bin/dxvk.conf" ]; then
        cat > "$bin/dxvk.conf" <<'NV_MEDUSA_DXVKCONF'
dxgi.customVendorId = 10de
dxgi.customDeviceId = 05e1
dxgi.customDeviceDesc = "NVIDIA GeForce GTX 280"
NV_MEDUSA_DXVKCONF
        say "  wrote dxvk.conf (GTX 280 identification)"
    fi

    [ "$missing" -eq 0 ]
}

first_medusa=$(find_exe Medusa.exe | head -1)
if [ -n "$first_medusa" ]; then
    if setup_medusa_runtime "$first_medusa"; then
        say "  Medusa redist DLLs, DXVK and dxvk.conf are in place next to Medusa.exe"
    else
        say "  FAILED: Medusa runtime files were not completed; run.sh medusa may miss DXVK or a redist DLL"
        falliti=$((falliti+1))
    fi
fi

echo
say "where each demo lives now"
report
say "to run one: ./run.sh          (menu)     or     ./run.sh nalu"
