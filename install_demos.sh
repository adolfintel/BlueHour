#!/usr/bin/env bash
# install_demos.sh - install the NVIDIA tech demos into this toolchain's Wine prefix.
#
# What it does, in order:
#   1. if run with no arguments, uses ./techdemo_installers when present, otherwise asks
#      the user for the installer folder through zenity
#   2. creates the prefix with OUR wine (if missing) via wineboot --init
#   3. scans the installer folder for installers, archives and ISOs that this
#      project recognizes by content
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
#   ./install_demos.sh                 scans installers, shows a zenity summary, then
#                                      installs all found demos after confirmation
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
# shellcheck source=tools/nv_demo_paths.sh
. "$DIR/tools/nv_demo_paths.sh"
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
# By product policy, the default installer search is restricted to the dedicated
# repository directory: techdemo_installers. Installers kept in other folders are
# not discovered automatically; pass --installers DIR or set NV_DEMO_INSTALLERS
# when you need to install from a non-default location:
#   ./install_demos.sh --only medusa --installers "$HOME/techdemo geforce 200"
INSTALLERS_USER_SET=0
if [ -n "${NV_DEMO_INSTALLERS:-}" ]; then
    INSTALLERS="$NV_DEMO_INSTALLERS"
    INSTALLERS_USER_SET=1
else
    INSTALLERS="$DIR/techdemo_installers"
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
    if [ "${1:-}" = "${2:-}" ]; then echo same; return 1
    else echo changed; return 0; fi
}

die() { echo "ERROR: $*" >&2; exit 1; }

# Demos whose expected executable is checked after installation.
# The first column is the run.sh key; the third column uses the same GPU and
# title shown by run_gui.sh.
DEMOS=(
  # GeForce 256. Bubble is GeForce 256 techdemo 1. The distribution is a plain
  # ZIP payload containing bubble.exe and a README. The executable reflects a
  # 256x256 cube map around a CPU-deformed sphere.
  "bubble|bubble.exe|GeForce 256 - Bubble"

  # GeForce 256 techdemo 3 is Grass. The official distribution is an
  # InstallShield self-extractor whose payload installs grass.exe, glut32.dll,
  # TGA textures and audio under Nvidia Demos/Grass. The 1998/2000 Setup.exe is
  # not run by install_demos.sh; the payload is unpacked from data1.cab.
  "grass|grass.exe|GeForce 256 - Grass"

  # GeForce 256 techdemo 2 is Crystal Ball. The official distribution is another
  # InstallShield self-extractor whose payload installs CastleViewerDX7.exe and
  # its Direct3D7 model/texture tree under Nvidia Demos/Crystal Ball.
  "crystalball|CastleViewerDX7.exe|GeForce 256 - Crystal Ball"

  # GeForce 256 techdemo 0 is the shared Launch Demos archive. It contains four
  # Direct3D7 model viewers using NvDemo.dll. The installed archive lacks six
  # Wanda/Charisma payload files and uses different audio names. The installer
  # creates compatibility links, then registers all four demos: Boxster,
  # Firetruck, Scorpion and Wanda.
  "launchdemos|TestWindow.exe|GeForce 256 - Launch Demos"
  "boxster|TestWindow.exe|GeForce 256 - Boxster"
  "firetruck|TestWindow.exe|GeForce 256 - Firetruck"
  "scorpion|TestWindow.exe|GeForce 256 - Scorpion"
  "wanda|GlassesViewer.exe|GeForce 256 - Wanda"

  # Riva TNT/TNT2 Demo Suite is an older payload distributed as an InstallShield
  # CAB inside an ISO or another outer container. The runnable programs include
  # the four viewer demos, three Monument demos and Principles of 3D. Principles
  # of 3D are accepted through explicit DirectDraw profiles. The Monument
  # programs use SurRender's Direct3D or OpenGL path with FSHack; missing Glide
  # support disables only their srRD_Glide renderer.
  "demosuite|NVDemo2.exe|Riva TNT/TNT2 Demo Suite - Zoom"
  "zoom|NVDemo2.exe|Riva TNT/TNT2 Demo Suite - Zoom"
  "ring|RingViewer.exe|Riva TNT/TNT2 Demo Suite - Comdex Ring"
  "bee|TestWindow.exe|Riva TNT/TNT2 Demo Suite - Comdex Bee"
  "bike|TestWindow.exe|Riva TNT/TNT2 Demo Suite - Comdex Bike"
  "principles3d|PrinciplesOf3D.exe|Riva TNT/TNT2 Demo Suite - Principles of 3D"
  "monument-hand|nvidiacity.exe|Riva TNT/TNT2 Demo Suite - Monument Hand Sculpture"
  "monument-pond|nvidiawater.exe|Riva TNT/TNT2 Demo Suite - Monument Duck Pond"
  "monument-stone|nvidiaparticle.exe|Riva TNT/TNT2 Demo Suite - Monument Stone Storm"

  # GeForce 2.  Grove techdemo 6.  The installer is a 1998 InstallShield
  # self-extractor; the InstallShield headers name the executable as
  # grove000419.exe.
  "grove|grove000419.exe|GeForce 2 - Grove"
  # Lightning is GeForce 2 techdemo 5. Like Grove, the installer is an old
  # InstallShield self-extractor; the payload installs under Nvidia Demos as
  # Lightning/lightning000419.exe.
  "lightning|lightning000419.exe|GeForce 2 - Lightning"

  # GeForce 2 techdemo 7 is Creature. The installer payload installs
  # CreatureViewerDX7.exe and setup text files under Nvidia Demos/Creature.
  "creature|CreatureViewerDX7.exe|GeForce 2 - Creature"

  # GeForce 2 techdemo 8 is Cave (nVidia - Alien Technology). The archive
  # contains FUN labs - Lights.exe, Lights.scr and Setup.exe; the demo needs
  # setup.cfg, written by Setup.exe.
  "cave|FUN labs - Lights.exe|GeForce 2 - Cave"

  # GeForce 2 techdemo 10 is Gothic Chapel. Like Cave, it is an Alien
  # Technology FUN labs payload: HLights.exe requires setup.cfg written by
  # Setup.exe. The archive is not hash-pinned; its members are recognized by
  # SUPPORTED_ARCHIVES.
  "gothic|HLights.exe|GeForce 2 - Gothic Chapel"

  # GeForce 2 techdemo 9 is Small Pond. The official distribution is an
  # InstallShield self-extractor. Its Setup program can fail OS checks, so the
  # supported install path unpacks the outer installer and its data1.cab payload
  # with unshield instead of running Setup.exe. Fields are key|exe|label.
  "pond|NvWavesGL.exe|GeForce 2 - Small Pond"

  # GeForce 2 techdemo 9 is Tree9: a newer, standalone Grove-family OpenGL
  # executable. The archive contains only TREE9.EXE with PNG textures embedded
  # in its resources. It is registered as `grove9` because it uses the same
  # procedural tree presentation path as Grove.
  "grove9|TREE9.EXE|GeForce 2 - Grove (Version 9 / Tree9)"

  # GeForce 2 techdemo 11 is Toy Soldiers. The installer payload installs a
  # DirectX executable under the Nvidia Demos tree.
  "toysoldiers|ToySoldiersDX7.exe|GeForce 2 - Toy Soldiers"

  # GeForce 2 techdemo 12 is Principles of Shading. The InstallShield payload
  # installs LogoViewerGL.exe: an NRenderGL viewer for the bumpy/metal/techy
  # shading techniques. Setup.exe is supported through the normal interactive
  # installation flow.
  "principles|LogoViewerGL.exe|GeForce 2 - Principles of Shading"

  # GeForce 3.  Zoltar is techdemo 13, Chameleon is techdemo 14, Hair is techdemo
  # 16, Blobby Dinosaur/Inferno complete the GeForce 3 set accepted on 2026-12-16/17.
  "zoltar|Zoltar.exe|GeForce 3 - Zoltar the Magnificent"
  "chameleon|ChameleonGL.exe|GeForce 3 - Chameleon (OpenGL)"
  "chameleondx|ChameleonDX.exe|GeForce 3 - Chameleon (Direct3D 8)"
  "chameleonms|ChameleonGL.exe|GeForce 3 - Chameleon Multiskin (OpenGL)"
  "hair|vtxprog_curve.exe|GeForce 3 - Hair"
  "blobbydino|vtxprog_warp.exe|GeForce 3 - Blobby Dinosaur"
  "inferno|inferno17.exe|GeForce 3 - Inferno"
  "bumpyshiny|bumpy_shiny_patch.exe|GeForce 3 - Bumpy Shiny Patch"

  # GeForce4 MX.  Bugs, Twister and Chameleon NV17.
  "bugs|BugsGL.exe|GeForce4 MX - Bugs"
  "twister|twister.exe|GeForce4 MX - Twister"
  "chameleon-nv17|ChameleonGL.exe|GeForce4 MX - Chameleon (NV17)"

  # GeForce4 Ti.  Grace, Squid, Tidepool and Wolfman.
  "grace|GraceGL.exe|GeForce4 Ti - Grace"
  "squid|Squid.exe|GeForce4 Ti - Squid"
  "tidepool|tidepool.exe|GeForce4 Ti - Tidepool"
  "wolfman|FurViewerGL.exe|GeForce4 Ti - Wolfman"

  # GeForce FX 5200.
  "blobby|BlobbyDancer64.exe|GeForce FX 5200 - Blobby Dancer"
  "ogre|Spellcraft.exe|GeForce FX 5200 - Ogre"

  # GeForce FX 5800.
  "dawn|Fairy.exe|GeForce FX 5800 - Dawn"
  "toys|DepthOfField.exe|GeForce FX 5800 - Toys"
  "truck|Truck.exe|GeForce FX 5800 - Time Machine"

  # GeForce FX 5900 and 5900 Ultra.
  "gas|GasStation.exe|GeForce FX 5900 - Last Chance Gas"
  "vulcan|vulcan.exe|GeForce FX 5900 - Vulcan"
  "dusk|Dusk.exe|GeForce FX 5900 - Dusk"
  "duskultra|Dusk.exe|GeForce FX 5900 Ultra - Dusk Ultra"

  # GeForce 6800.
  "nalu|mermaid.exe|GeForce 6800 - Nalu"
  "cs|PirateShip.exe|GeForce 6800 - Clear Sailing"
  "timbury|BugLooker.exe|GeForce 6800 - Timbury"

  # GeForce 7800 GTX.
  "luna|Luna.exe|GeForce 7800 GTX - Luna"
  "mike|MadModMike.exe|GeForce 7800 GTX - Mad Mod Mike"
  "geoforms|geoforms.exe|GeForce 7800 GTX - GeoForms"

  # GeForce 8800 GTX.
  "adrianne|Adrianne.exe|GeForce 8800 GTX - Adrianne"
  "froggy|Froggy.exe|GeForce 8800 GTX - Froggy"
  "froggylite|FroggyLite.exe|GeForce 8800 GTX - Froggy Lite"
  "cascades|cascades.exe|GeForce 8800 GTX - Cascades"
  "smoke|SMOKE_SIM.exe|GeForce 8800 GTX - Box of Smoke"

  # GeForce 8800 Ultra.
  "humanhead|HumanHead.exe|GeForce 8800 Ultra - Human Head"

  # GeForce GTX 280.
  "medusa|Medusa.exe|GeForce GTX 280 - Medusa"

  # GeForce GTX 400 (Fermi era). Endless City is an NSIS-installed D3D11 demo
  # using hardware tessellation, displacement maps and a procedurally generated
  # L-system city. The official payload ships both 32-bit and 64-bit demo
  # executables, but the normal NVIDIA shortcut starts the 64-bit child through
  # EndlessCityLauncher.exe with the `rundemo` argument.
  "endlesscity|EndlessCity64.exe|GeForce GTX 400 - Endless City"
  # Stone Giant is another Fermi-era techdemo from BitSquid/Fatshark. Its payload
  # is Inno Setup, uses Direct3D11, imports PhysXLoader/NxCharacter and has a
  # bundled NVIDIA CUDA runtime for texture compression.
  "stonegiant|stone_giant.exe|GeForce GTX 400 - Stone Giant"
  # Alien vs. Triangles (TessMan) is another Fermi NSIS techdemo. It starts a
  # native launcher/configuration program, then launches a 32-bit or 64-bit
  # D3D11 TessMan executable from bin/. Its payload uses PhysXLoader and
  # PhysXCooking; the accepted runtime already has the CPU PhysX software.
  "alienvstriangles|TessMan64.exe|GeForce GTX 400 - Alien vs. Triangles (TessMan)"
  # A New Dawn is a GeForce GTX 690-era Direct3D11 techdemo. It uses the native
  # NRender DemoLauncher, whose `rundemo` argument starts the 64-bit Dawn payload
  # from bin/. The product runtime uses patched 64-bit DXVK and an honest
  # no-device nvcuda stub.
  "anewdawn|DemoLauncher.exe|GeForce GTX 690 - A New Dawn"
  # FaceWorks is a GeForce GTX Titan-era Direct3D11 character/FaceWorks techdemo.
  # Its payload contains 32-bit and 64-bit HumanHead executables plus a native
  # NRender DemoLauncher. This entry only registers the installer; runtime
  # acceptance is still under investigation. Use HumanHead64.exe as the payload
  # marker because the package contains DemoLauncher.exe just like A New Dawn.
  "faceworks|HumanHead64.exe|GeForce GTX Titan - FaceWorks"
  # Apollo 11 is a GeForce GTX 980-era GameWorks/Unreal Engine 4 techdemo. The
  # payload is 32-bit and uses the UE4 D3D11 RHI plus NVIDIA GIWorks VXGI, which
  # is a D3D11 voxel global illumination library, not a CUDA kernel path. This
  # entry only registers the interactive installer; runtime acceptance is under
  # investigation.
  "apollo11|Lunar-Win32-Shipping.exe|GeForce GTX 980 - Apollo 11 (UE4 VXGI)"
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
  "8efd46a78cee09f27d481a8eddc6860156dd7e3ab52f0bff181d23c089b8721d|1346740|blobbydino|Blobby Dinosaur (GeForce 3)"
  "9dc66690ff589815c05fd73d3a839dc88a9ad801428a902d4bfa50f6bbf2c035|31026533|wolfman|Wolfman (GeForce4 Ti)"
  "e8cf98e1b5e084d2e45166557632266399cdf22fcb279a0248865b6562cd04a2|46055719|squid|Squid (GeForce4 Ti)"
  "294ece348ae2a7961e837cd450fbf1adffe2e882d22a5300e769dd3a3df41dad|65687900|tidepool|Tidepool (GeForce4 Ti)"
  "28299164e452a41e2d9e2b5c3e6968bd62955c3750c61628d1de4d333f831983|22458833|grace|Grace (GeForce4 Ti)"
  "9fcc33cf1ccb5136b5372e72bbc0cadb8fd488d08e1d1a27d17ce121e2e258bd|195288435|zoltar|Zoltar the Magnificent (GeForce 3)"
  "d350471b337b207a0fb3b67abbff912ca4d5d1d984f8cf6ea6fe9512e4f5819c|47477688|chameleon|Chameleon (GeForce 3)"
  "961cde7c148dab1f1f29f0b1137a2292c44850453638182705b5c9aaaea0094e|2401196|grove|Grove (GeForce 2)"
  "f26dac8ad64812bb34e6abb71dbf350e36890786f9079808fe47e8b8e083b800|3111403|lightning|Lightning (GeForce 2)"
  "e05346259a062c9b4401a3050f1d2862fb59e736b5b902b774c2fe21537d6e66|18125990|creature|Creature (GeForce 2)"
  # Cave is an archive, not a hash-pinned installer. Its archive members are
  # recognized separately by SUPPORTED_ARCHIVES.
  "740779b6992291ec7c0031c894cfceb0fc56fb9deed9855e083a22ba82777e10|16263283|toysoldiers|Toy Soldiers (GeForce 2)"
  "c388b984331771901ce24595d3b03133c3bac516f7139213e4f023c6e791df99|35247083|principles|Principles of Shading (GeForce 2)"
  "f304e9eb566fdabd9981f326d87f124061ea69fe47c790adaa300aa68398d707|268184288|endlesscity|Endless City (GeForce GTX 400)"
  "527f372a5df173e6f7675c97ba4e9fc37e246da9ef37ba4d4a24c8c4cfa08172|383998296|stonegiant|Stone Giant (GeForce GTX 400)"
  "c6f90835e5dff96c3da3c9b4c75677c3cdb7ba16cf5e9c6b89238dbc5c84a8ca|276613637|alienvstriangles|Alien vs. Triangles (GeForce GTX 400)"
  "c561706a1985ea9e60b19a287734da3ccd9026c0ad28d74b27f365918d6692bb|809008142|anewdawn|A New Dawn (GeForce GTX 690)"
  "886cf9a129bbefd8424cfd3ee7b73f341933994426cab094d313db3bbf2fdb03|323906542|faceworks|FaceWorks (GeForce GTX Titan)"
  "cbc26e46f0a32af064d57cdffb111b6f9212fabc3ae4a662f474faea148fb990|495989237|apollo11|Apollo 11 (GeForce GTX 980)"
)

# InstallShield self-extractors whose Setup.exe cannot be relied upon. The
# outer installer is hash-pinned, but the install path is deterministic: open
# the self-extractor as an archive and unpack its InstallShield CAB with
# unshield. Fields are hash|size|key|label|inner cab|payload root|prefix target|exe.
SUPPORTED_INSTALLSHIELDS=(
  "7a73e5d70baf424040611b0c388a634c56e3cf97d751b9477f59f18d96e7bf11|31499914|pond|GeForce 2 - Small Pond|data1.cab|Pond_Small|Pond Small|NvWavesGL.exe"
  "0d3ad4f873259a879418b1bef9b8bf55d8f92d4eb072910e31a2017eb7336d2e|11275843|grass|GeForce 256 - Grass|data1.cab|Grass|Grass|grass.exe"
  "9356dcaea5b2006374bc8001788984dd6f406602644ce1d675e4cef0ee7f1169|27607923|crystalball|GeForce 256 - Crystal Ball|data1.cab|Crystal_Ball|Crystal Ball|CastleViewerDX7.exe"
  "0e918c23354d466c9a0d259fec21dd26c423199f21443e7fce7d6ca2ba8a8ac7|50003932|chameleonms|GeForce 3 - Chameleon Multiskin|data1.cab|Program Executable Files|Chameleon Multiskin|ChameleonGL.exe"
)

# Some copies of the older NVIDIA Demo Suite are distributed as a directory
# containing the InstallShield CAB payload without the SETUP.EXE launcher. The
# payload layout differs from a single-demo InstallShield cab: its group names
# are copied into a fixed DemoSuite layout.
SUPPORTED_INSTALLSHIELD_CABS=(
  "1c0357408804fc5142357a70dba0ab66aac5534c5bd5bff58940dd32aeb90925|59899630|demosuite|Riva TNT/TNT2 Demo Suite|NVDemo2.exe|DemoSuite"
)

# Windows MSI installers. Fields: hash|size|key|label|prefix target|expected exe.
# MSI installers are launched through Wine's built-in msiexec in interactive
# mode, exactly like a normal setup window.  Once the GTX 400-era payload is
# downloaded, add its hash entry here and register the demo key in DEMOS/confs.
SUPPORTED_MSIS=()

sha256_of() { sha256sum "$1" 2>/dev/null | cut -d' ' -f1; }

# Distributions that are not Windows installers: the payload is inside an archive.
# Recognition is by members inside the archive, not by the archive hash: the same
# demo can be repacked as RAR, ZIP or 7z, so a hash would be brittle.  The fields
# are: key | label | signature path | archive payload root | prefix target | exe.
# The signature path is matched case-insensitively after normalizing backslashes.
SUPPORTED_ARCHIVES=(
  "chameleon-nv17|GeForce4 MX - Chameleon (NV17)|chameleon nv17/binaries/chameleongl.exe|Chameleon nV17|ChameleonLite|ChameleonGL.exe"
  "hair|GeForce 3 - Hair|hair/vtxprog_curve.exe|Hair|Hair|vtxprog_curve.exe"
  "inferno|GeForce 3 - Inferno|inferno/inferno17.exe|Inferno|Inferno|inferno17.exe"
  "bumpyshiny|Bumpy Shiny Patch (OpenGL, register combiners, texture shaders)|demos/opengl/bin/release/bumpy_shiny_patch.exe|*|BumpyShinyPatch|bin/release/bumpy_shiny_patch.exe"
  # GeForce 256 techdemo 1 Bubble is a ZIP archive, not an installer. It contains
  # the README and a single OpenGL executable with its PNG textures embedded as
  # PE resources.
  "bubble|GeForce 256 - Bubble (NV10 OpenGL cube-map reflection, embedded PNG textures)|bubble.exe|*|Bubble|bubble.exe"
  # GeForce 256 techdemo 0 Launch Demos is one shared RAR payload. It contains
  # four NRender/Direct3D7 model demos and the shared NvDemo/NvBasic DLLs. The
  # single install key copies the whole tree; the four product keys launch the
  # corresponding model with the shipped command line.
  "launchdemos|GeForce 256 - Launch Demos (four DirectDraw/D3D7 NRender model viewers, D7VK)|testwindow.exe|*|Launch Demos|shared/TestWindow.exe"

  # GeForce 2 techdemo 8 Cave is distributed as a ZIP payload, not as a Windows
  # installer. The actual demo is the FUN labs screensaver executable; Setup.exe
  # only writes setup.cfg and Lights.scr is the same payload screensaver form.
  "cave|GeForce 2 - Cave (nVidia - Alien Technology, DirectDraw/D3D, D7VK)|fun labs - lights.exe|*|Cave|FUN labs - Lights.exe"
  "gothic|GeForce 2 - Gothic Chapel (nVidia - Alien Technology, DirectDraw/D3D, D7VK)|hlights.exe|*|Gothic Chapel|HLights.exe"
  # Tree9Demo is a single PE executable. The signature is intentionally case
  # normalized: the archive member is TREE9.EXE.
  "grove9|GeForce 2 - Grove (Version 9 / Tree9 OpenGL, embedded PNG textures)|tree9.exe|*|Tree9Demo|TREE9.EXE"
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
    find -L "$1" -maxdepth 3 -type f \
        \( -iname '*.zip' -o -iname '*.rar' -o -iname '*.7z' \
           -o -iname '*.iso' -o -iname '*.ISO' \) -print0 2>/dev/null | sort -z
}

# ISO recognition is deliberately narrower than ZIP/RAR/7z recognition. The
# Creative GeForce 256 distribution contains hundreds of driver, BIOS and game
# files; only the DemoSuite InstallShield component is installed. We do not pin
# the whole ISO: different ISOs can contain the same payload with different
# timestamps and surrounding files. Instead we extract only the inner DemoSuite
# CAB and require its distinctive DemoEngine/Zoom payload members.
installshield_container_find_inner() {  # $1=tmpdir; prints inner DemoSuite CAB
    find "$1" -type f -ipath '*demosuite*/data1.cab' -print -quit 2>/dev/null
}

recognize_installshield_container() {  # $1 = outer archive; prints key|label|target|exe
    local f=$1 base tmp inner members
    [ -f "$f" ] || return 1
    [ -n "$ARCHIVE_TOOL" ] || return 1
    command -v unshield >/dev/null 2>&1 || return 1

    base=${NV_ARCHIVE_TMP:-$DIR/tmp}
    mkdir -p "$base" 2>/dev/null || base=${TMPDIR:-/tmp}
    tmp=$(mktemp -d "$base/nv-iso-recognize.XXXXXXXX") || return 1

    if ! "$ARCHIVE_TOOL" x -y "-o$tmp" -- "$f" \
        'DemoSuite/data1.cab' 'demosuite/data1.cab' \
        '*/DemoSuite/data1.cab' '*/demosuite/data1.cab' >/dev/null 2>&1; then
        rm -rf "$tmp"
        return 1
    fi

    inner=$(installshield_container_find_inner "$tmp")
    if [ ! -f "$inner" ]; then
        rm -rf "$tmp"
        return 1
    fi

    members=$(unshield l "$inner" 2>/dev/null | tr '\\' '/' | tr 'A-Z' 'a-z') || {
        rm -rf "$tmp"
        return 1
    }
    rm -rf "$tmp"

    # The three signatures identify the NVIDIA Demo Suite rather than another
    # InstallShield payload: the Zoom executable, the Comdex Ring viewer and the
    # VRML Bee model used by the DemoEngine viewer.
    printf '%s\n' "$members" | grep -q 'zoom program files/zoomguts/nvdemo2\.exe' || return 1
    printf '%s\n' "$members" | grep -q 'demo engine files/binaries/ringviewer\.exe' || return 1
    printf '%s\n' "$members" | grep -q 'demo engine files/comdexbee/bee\.wrl' || return 1

    printf '%s|%s|%s|%s\n' demosuite 'Riva TNT/TNT2 Demo Suite' DemoSuite NVDemo2.exe
    return 0
}

extract_installshield_container_payload() {
    local key=$1 archive=$2 label=$3 target=$4 exe=$5
    local base tmp inner rc
    [ -n "$ARCHIVE_TOOL" ] || { say "  ISO archive extraction skipped: no 7z tool available"; return 2; }
    command -v unshield >/dev/null 2>&1 || {
        say "  ISO InstallShield extraction failed: unshield is required for $archive"
        return 2;
    }
    [ -f "$archive" ] || { say "  ISO archive missing: $archive"; return 2; }

    base=${NV_ARCHIVE_TMP:-$DIR/tmp}
    mkdir -p "$base" 2>/dev/null || base=${TMPDIR:-/tmp}
    tmp=$(mktemp -d "$base/nv-install-shield-iso.XXXXXXXX") || {
        say "  ISO InstallShield extraction failed: cannot create a temporary directory"
        return 2;
    }

    # Extract only the DemoSuite InstallShield CAB, not the complete ISO image.
    if ! "$ARCHIVE_TOOL" x -y "-o$tmp" -- "$archive" \
        'DemoSuite/data1.cab' 'demosuite/data1.cab' \
        '*/DemoSuite/data1.cab' '*/demosuite/data1.cab' >/dev/null 2>&1; then
        say "  ISO InstallShield outer container could not be unpacked: $archive"
        rm -rf "$tmp"
        return 2
    fi

    inner=$(installshield_container_find_inner "$tmp")
    if [ ! -f "$inner" ]; then
        say "  ISO container unpacked, but the DemoSuite inner CAB was not found"
        rm -rf "$tmp"
        return 2
    fi

    extract_installshield_cab_payload "$key" "$inner" "$label" "$target" "$exe" \
        "$archive" "ISO container with InstallShield payload"
    rc=$?
    rm -rf "$tmp"
    return "$rc"
}

recognize_archive() {  # $1 = archive path; prints the SUPPORTED_ARCHIVES entry
    local f=$1 list norm entry esig
    [ -f "$f" ] || return 1
    [ -n "$ARCHIVE_TOOL" ] || return 1

    # ISO candidates are handled by recognize_installshield_container(); generic
    # archive probing would repeat a large ISO listing for every supported demo.
    case "$f" in
        *.iso|*.ISO) return 1 ;;
    esac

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
    h=$(sha256_of "$f"); sz=$(stat -L -c %s "$f" 2>/dev/null)
    for e in "${SUPPORTED_INSTALLERS[@]}"; do
        IFS='|' read -r eh esz ekey elabel <<<"$e"
        if [ "$h" = "$eh" ] && [ "$sz" = "$esz" ]; then printf '%s|%s\n' "$ekey" "$elabel"; return 0; fi
    done
    return 1
}

recognize_msi() {  # $1 = MSI path; prints "key|label|target|exe" when the content is known
    local f=$1 h sz e eh esz ekey elabel etarget eexe
    [ -f "$f" ] || return 1
    h=$(sha256_of "$f"); sz=$(stat -L -c %s "$f" 2>/dev/null)
    for e in "${SUPPORTED_MSIS[@]}"; do
        IFS='|' read -r eh esz ekey elabel etarget eexe <<<"$e"
        if [ "$h" = "$eh" ] && [ "$sz" = "$esz" ]; then
            printf '%s|%s|%s|%s\n' "$ekey" "$elabel" "$etarget" "$eexe"
            return 0
        fi
    done
    return 1
}

# Roots of the installed demos inside the prefix.  The old code searched
# "NVIDIA Corporation" while the prefix actually contains "Nvidia Corporation": on Linux
# that is a different path, so every lookup silently failed and --verify claimed
# "0 of 10" with exit code 0.  Searching is now case-insensitive and the errors are not
# hidden any more: a missing directory must be visible, not swallowed by 2>/dev/null.
prefix_roots() {
    nv_demo_existing_roots "$PREFIX"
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

recognize_installshield() {  # $1 = file path; prints "key|label|cab|root|target|exe"
    local f=$1 h sz e
    [ -f "$f" ] || return 1
    h=$(sha256_of "$f"); sz=$(stat -L -c %s "$f" 2>/dev/null)
    for e in "${SUPPORTED_INSTALLSHIELDS[@]}"; do
        IFS='|' read -r eh esz ekey elabel ecab eroot etarget eexe <<<"$e"
        if [ "$h" = "$eh" ] && [ "$sz" = "$esz" ]; then
            printf '%s|%s|%s|%s|%s|%s\n' "$ekey" "$elabel" "$ecab" "$eroot" "$etarget" "$eexe"
            return 0
        fi
    done
    return 1
}

recognize_installshield_cab() {  # $1 = file path; prints "key|label|target|exe"
    local f=$1 h sz e
    [ -f "$f" ] || return 1
    h=$(sha256_of "$f"); sz=$(stat -L -c %s "$f" 2>/dev/null)
    for e in "${SUPPORTED_INSTALLSHIELD_CABS[@]}"; do
        IFS='|' read -r eh esz ekey elabel eexe etarget <<<"$e"
        if [ "$h" = "$eh" ] && [ "$sz" = "$esz" ]; then
            printf '%s|%s|%s|%s\n' "$ekey" "$elabel" "$etarget" "$eexe"
            return 0
        fi
    done
    return 1
}

extract_installshield_cab_payload() {
    local key=$1 cab=$2 label=$3 target=$4 exe=$5 container=${6:-$cab} container_format=${7:-InstallShield CAB without SETUP.EXE}
    local base tmp target_root group name dest copied=0

    command -v unshield >/dev/null 2>&1 || {
        say "  InstallShield CAB extraction failed: unshield is required for $cab"
        return 2
    }
    [ -f "$cab" ] || { say "  InstallShield CAB payload missing: $cab"; return 2; }

    base=${NV_ARCHIVE_TMP:-$DIR/tmp}
    mkdir -p "$base" 2>/dev/null || base=${TMPDIR:-/tmp}
    tmp=$(mktemp -d "$base/nv-installshield-cab.XXXXXXXX") || {
        say "  InstallShield CAB extraction failed: cannot create a temporary directory"
        return 2
    }

    if ! unshield -d "$tmp" x "$cab" >/dev/null 2>&1; then
        say "  unshield failed on $cab"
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

    # unshield turns spaces in group names into underscores. These names come
    # from the component table, not from a guessed file layout.
    for group in "$tmp"/*/; do
        [ -d "$group" ] || continue
        name=$(basename "$group")
        case "$name" in
            Zoom_Program_Files|Zoom) dest=$target_root/Zoom ;;
            Monument_Program_Files|Monument) dest=$target_root/Monument ;;
            Logo_Program_Files|Logo) dest=$target_root/Logo ;;
            Demo_Engine_Files|Demo*Engine*) dest=$target_root/DemoEngine ;;
            Help_Files|Help) dest=$target_root/Help ;;
            *) continue ;;
        esac
        mkdir -p "$dest" || {
            say "  cannot create the DemoSuite component target: $dest"
            rm -rf "$tmp"
            return 2
        }
        if ! cp -a "$group"/. "$dest"/; then
            say "  cannot copy the DemoSuite component: $name"
            rm -rf "$tmp"
            return 2
        fi
        copied=$((copied + 1))
    done

    if [ "$copied" -eq 0 ]; then
        say "  InstallShield CAB unpacked, but no known DemoSuite component group was found"
        rm -rf "$tmp"
        return 2
    fi

    printf '%s\n' \
        "nv-legacy InstallShield CAB payload install information" \
        "demo_key=$key" \
        "demo_label=$label" \
        "payload_name=$(basename "$cab")" \
        "payload_format=InstallShield CAB" \
        "payload_sha256=$(sha256_of "$cab")" \
        "payload_size=$(stat -L -c %s "$cab")" \
        "source_container=$(basename "$container")" \
        "source_container_format=$container_format" \
        "prefix_target=$target" \
        "expected_exe=$exe" \
        "extracted_at=$(date -u '+%Y-%m-%dT%H:%M:%SZ')" \
        > "$target_root/nv-install-archive-info.txt" 2>/dev/null || true

    if [ "${NV_ARCHIVE_KEEP:-0}" = "1" ]; then
        say "  InstallShield CAB temporary kept: $tmp"
    else
        rm -rf "$tmp"
    fi

    say "  extracted InstallShield CAB payload: $target_root"
    return 0
}

# InstallShield Setup.exe programs can fail OS checks on Wine and on modern
# hardware. For Small Pond the accepted installation path is not to run the
# Setup program: it is to open the self-extracting installer as a container,
# then unshield its data1.cab payload. This produces the same installed files
# without relying on the 1998 setup executable.
extract_installshield_payload() {
    local key=$1 installer=$2 label=$3 cabname=$4 root=$5 target=$6 exe=$7
    local base tmp payload target_root sig
    sig=$(printf '%s' "$(basename "$root")" | tr 'A-Z' 'a-z')

    [ -n "$ARCHIVE_TOOL" ] || { say "  InstallShield extraction skipped: no 7z tool available"; return 2; }
    command -v unshield >/dev/null 2>&1 || {
        say "  InstallShield extraction failed: unshield is required for $installer"
        return 2
    }
    [ -f "$installer" ] || { say "  InstallShield installer missing: $installer"; return 2; }

    base=${NV_ARCHIVE_TMP:-$DIR/tmp}
    mkdir -p "$base" 2>/dev/null || base=${TMPDIR:-/tmp}
    tmp=$(mktemp -d "$base/nv-install-shield.XXXXXXXX") || {
        say "  InstallShield extraction failed: cannot create a temporary directory"
        return 2
    }

    if ! "$ARCHIVE_TOOL" x -y -o"$tmp" -- "$installer" >/dev/null 2>&1; then
        say "  InstallShield self-extractor could not be unpacked: $installer"
        rm -rf "$tmp"
        return 2
    fi

    if [ ! -f "$tmp/$cabname" ]; then
        cabname=$(find "$tmp" -maxdepth 2 -type f -iname "${cabname##*/}" -print -quit 2>/dev/null)
    else
        cabname="$tmp/$cabname"
    fi
    if [ ! -f "$cabname" ]; then
        say "  InstallShield outer container unpacked, but the inner CAB was not found"
        rm -rf "$tmp"
        return 2
    fi

    if ! unshield -d "$tmp" x "$cabname" >/dev/null 2>&1; then
        say "  unshield failed on $cabname"
        rm -rf "$tmp"
        return 2
    fi

    payload=$(find_archive_payload_root "$tmp" "$root" "$sig" "$exe")
    if [ -z "$payload" ] || [ ! -d "$payload" ]; then
        say "  InstallShield payload recognized, but the root $root was not found after unshield"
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
        say "  cannot copy the InstallShield payload into: $target_root"
        rm -rf "$tmp"
        return 2
    fi

    printf '%s\n' \
        "nv-legacy InstallShield payload install information" \
        "demo_key=$key" \
        "install_path=unshield payload extraction" \
        "demo_label=$label" \
        "installer_name=$(basename "$installer")" \
        "installer_format=InstallShield self-extracting setup" \
        "installer_sha256=$(sha256_of "$installer")" \
        "inner_container=$(basename "$cabname")" \
        "payload_root=$root" \
        "prefix_target=$target" \
        "expected_exe=$exe" \
        "extracted_at=$(date -u '+%Y-%m-%dT%H:%M:%SZ')" \
        > "$target_root/nv-install-archive-info.txt" 2>/dev/null || true

    if [ "${NV_ARCHIVE_KEEP:-0}" = "1" ]; then
        say "  InstallShield temporary kept: $tmp"
    else
        rm -rf "$tmp"
    fi

    say "  extracted InstallShield payload: $target_root"
    return 0
}

run_installshield_setup() {
    local installer=$1 rc

    [ -f "$installer" ] || {
        say "  InstallShield installer missing: $installer"
        return 2
    }

    say "  interactive InstallShield self-extractor: $(basename "$installer")"
    say "  click Next / Install / Finish in the installer window."
    (cd "$(dirname "$installer")" && "$WINE" "$installer")
    rc=$?
    "$WINE" wineserver -k -w 2>/dev/null
    return "$rc"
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
                printf '          %s (%s copies in the prefix; others: %s)\n' "-- warning" \
                    "$(printf '%s\n' "$found" | sed '/^$/d' | wc -l)" \
                    "$(printf '%s\n' "$found" | sed -n '2,$p' | sed "s#^$PREFIX##" | tr '\n' ' ')"
            fi
        else
            printf "%-20s %-13s %-21s %-11s\n" "$disp" "$key" "$exe" "not found"
        fi
    done
    REPORT_FOUND=$n
    say "installed demos found in this prefix: $n of ${#DEMOS[@]}   (demos with multiple copies: $copie)"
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
            chameleonms) [[ $f == *chameleon*multiskin* ]] ;;
            chameleon|chameleondx) [[ $f == *chameleon* && $f != *mark* && $f != *multiskin* ]] ;;
            hair) [[ $f == *hair* ]] ;;
            inferno) [[ $f == *inferno* ]] ;;
            bumpyshiny) [[ $f == *bumpy*shiny* ]] ;;
            grove) [[ $f == *grove* ]] ;;
            lightning) [[ $f == *lightning* ]] ;;
            cave) [[ $f == *cave* ]] ;;
            gothic) [[ $f == *gothic* || $f == *chapel* ]] ;;
            grove9) [[ $f == *tree9* ]] ;;
            creature) [[ $f == *creature* ]] ;;
            toysoldiers) [[ $f == *toy*soldier* || $f == *toysoldiers* ]] ;;
            humanhead) [[ $f == *human*head* || $f == *humanhead* ]] ;;
            crystalball) [[ $f == *crystal*ball* || $f == *crystalball* ]] ;;
            launchdemos) [[ $f == *launch*demos* || $f == *launchdemos* ]] ;;
            endlesscity) [[ $f == *endless*city* || $f == *endlesscity* ]] ;;
            stonegiant) [[ $f == *stone*giant* || $f == *stonegiant* ]] ;;
            alienvstriangles) [[ $f == *alien*triangle* || $f == *alienvstriangles* ]] ;;
            anewdawn) [[ $f == *new*dawn* || $f == *anewdawn* ]] ;;
            faceworks) [[ $f == *face*works* || $f == *faceworks* ]] ;;
            apollo11) [[ $f == *apollo*11* || $f == *apollo11* ]] ;;
            demosuite|zoom|ring|bee|bike|principles3d|monument-hand|monument-pond|monument-stone)
                [[ $f == *demosuite* || $f == *data1.cab* || $f == *.iso || $f == *.ISO ]] ;;
            *)       return 1 ;;
        esac
        return $?
    done
    return 1
}

matches_key() {   # $1 = key recognized by the table, $2 = value given to --only
    [ -z "$2" ] && return 0
    local k u
    k=$(printf '%s' "$1" | tr 'A-Z' 'a-z'); u=$(printf '%s' "$2" | tr 'A-Z' 'a-z')
    [ "$k" = "$u" ] && return 0
    # froggylite is not a separate installer: the larger Froggy installer provides
    # the FroggyLite payload. Allow --only froggylite to select the Froggy installer.
    [ "$k" = froggy ] && [ "$u" = froggylite ] && return 0
    # The full GeForce 3 Chameleon installer installs both ChameleonGL.exe and
    # ChameleonDX.exe. Allow either product key to select that installer.
    [ "$k" = chameleon ] && [ "$u" = chameleondx ]
    # The DemoSuite outer container provides all its registered product keys.
    if [ "$k" = demosuite ]; then
        case "$u" in
            demosuite|zoom|ring|bee|bike|principles3d|monument-hand|monument-pond|monument-stone)
                return 0 ;;
        esac
    fi
    if [ "$k" = launchdemos ]; then
        case "$u" in
            launchdemos|boxster|firetruck|scorpion|wanda) return 0 ;;
        esac
    fi
}

demo_for_installer() {
    local f=$(printf '%s' "$1" | tr 'A-Z' 'a-z')
    local key
    for key in gas vulcan dusk duskultra dawn blobbydino blobby truck toys cs timbury nalu smoke adrianne froggy froggylite cascades ogre geoforms humanhead zoltar chameleon chameleonms hair inferno blobbydino bumpyshiny grove lightning cave gothic grove9 creature toysoldiers; do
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
            chameleonms) [[ $f == *chameleon*multiskin* ]] && { echo chameleonms; return; } ;;
            chameleon|chameleondx) [[ $f == *chameleon* && $f != *mark* && $f != *multiskin* ]] && { echo chameleon; return; } ;;
            hair) [[ $f == *hair* ]] && { echo hair; return; } ;;
            inferno) [[ $f == *inferno* ]] && { echo inferno; return; } ;;
            bumpyshiny) [[ $f == *bumpy*shiny* ]] && { echo bumpyshiny; return; } ;;
            grove) [[ $f == *grove* ]] && { echo grove; return; } ;;
            lightning) [[ $f == *lightning* ]] && { echo lightning; return; } ;;
            cave) [[ $f == *cave* ]] && { echo cave; return; } ;;
            gothic) [[ $f == *gothic* || $f == *chapel* ]] && { echo gothic; return; } ;;
            grove9) [[ $f == *tree9* ]] && { echo grove9; return; } ;;
            creature) [[ $f == *creature* ]] && { echo creature; return; } ;;
            toysoldiers) [[ $f == *toy*soldier* || $f == *toysoldiers* ]] && { echo toysoldiers; return; } ;;
            humanhead) [[ $f == *human*head* || $f == *humanhead* ]] && { echo humanhead; return; } ;;
            endlesscity) [[ $f == *endless*city* || $f == *endlesscity* ]] && { echo endlesscity; return; } ;;
            stonegiant) [[ $f == *stone*giant* || $f == *stonegiant* ]] && { echo stonegiant; return; } ;;
            alienvstriangles) [[ $f == *alien*triangle* || $f == *alienvstriangles* ]] && { echo alienvstriangles; return; } ;;
            anewdawn) [[ $f == *new*dawn* || $f == *anewdawn* ]] && { echo anewdawn; return; } ;;
            faceworks) [[ $f == *face*works* || $f == *faceworks* ]] && { echo faceworks; return; } ;;
            apollo11) [[ $f == *apollo*11* || $f == *apollo11* ]] && { echo apollo11; return; } ;;
        esac
    done
    echo "?"
}

ensure_display_args_helper() {
    local exe=$DIR/tools/nv_display_args.exe

    [ -x "$exe" ] || die "tools/nv_display_args.exe is missing: run ./build.sh first"
}

INSTALLER_FILES=()
INSTALLER_KEYS=()
INSTALLER_LABELS=()
INSTALLER_ORIG_LABELS=()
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

demo_preview_label() {
    local key=$1
    local fallback=$2
    local conf label

    conf=$DIR/confs/$key.conf
    if [ -f "$conf" ]; then
        label=$(extract_single_quoted "$conf" DEMO_LABEL)
        if [ -n "$label" ]; then
            printf '%s\n' "$label"
            return 0
        fi
    fi

    printf '%s\n' "${fallback:-$key}"
}

collect_installers() {
    INSTALLER_FILES=()
    INSTALLER_KEYS=()
    INSTALLER_LABELS=()
    INSTALLER_ORIG_LABELS=()
    INSTALLER_KINDS=()
    INSTALLER_TARGETS=()
    INSTALLER_EXES=()
    INSTALLER_SIGS=()
    INSTALLER_ROOTS=()

    local f h rec k lbl seen="" seen_keys="" esig etarget eexe eroot eshield ecab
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
        INSTALLER_ORIG_LABELS+=("$lbl")
        INSTALLER_KINDS+=("exe")
        INSTALLER_TARGETS+=("")
        INSTALLER_EXES+=("")
        INSTALLER_SIGS+=("")
        INSTALLER_ROOTS+=("")
    done < <(find -L "$INSTALLERS" -maxdepth 3 -type f -iname '*.exe' -print0 2>/dev/null | sort -z)

    # InstallShield self-extractors are ordinary .exe installers, but their Setup
    # program is not trusted as a product path: collect them before the generic
    # archive scan so the payload is unpacked deterministically with unshield.
    while IFS= read -r -d '' f; do
        eshield=$(recognize_installshield "$f") || continue
        h=$(sha256_of "$f")
        case "$seen" in *"|$h|"*) continue ;; esac
        seen="$seen|$h|"
        IFS='|' read -r k lbl esig eroot etarget eexe <<<"$eshield"
        case "$seen_keys" in *"|$k|"*) continue ;; esac
        seen_keys="$seen_keys|$k|"
        INSTALLER_FILES+=("$f")
        INSTALLER_KEYS+=("$k")
        INSTALLER_LABELS+=("$(demo_display_name "$k" "$lbl")")
        INSTALLER_ORIG_LABELS+=("$lbl")
        INSTALLER_KINDS+=("installshield")
        INSTALLER_TARGETS+=("$etarget")
        INSTALLER_EXES+=("$eexe")
        INSTALLER_SIGS+=("$esig")
        INSTALLER_ROOTS+=("$eroot")
    done < <(find -L "$INSTALLERS" -maxdepth 3 -type f -iname '*.exe' -print0 2>/dev/null | sort -z)

    # The older NVIDIA Demo Suite is sometimes distributed only as the payload
    # CAB, without its SETUP.EXE. Recognize the exact CAB and map its component
    # groups to a stable DemoSuite layout.
    say "  scanning InstallShield CAB payloads"
    while IFS= read -r -d '' f; do
        ecab=$(recognize_installshield_cab "$f") || continue
        h=$(sha256_of "$f")
        case "$seen" in *"|$h|"*) continue ;; esac
        seen="$seen|$h|"
        IFS='|' read -r k lbl etarget eexe <<<"$ecab"
        case "$seen_keys" in *"|$k|"*) continue ;; esac
        seen_keys="$seen_keys|$k|"
        INSTALLER_FILES+=("$f")
        INSTALLER_KEYS+=("$k")
        INSTALLER_LABELS+=("$(demo_display_name "$k" "$lbl")")
        INSTALLER_ORIG_LABELS+=("$lbl")
        INSTALLER_KINDS+=("installshield_cab")
        INSTALLER_TARGETS+=("$etarget")
        INSTALLER_EXES+=("$eexe")
        INSTALLER_SIGS+=("")
        INSTALLER_ROOTS+=("")
    done < <(find -L "$INSTALLERS" -maxdepth 3 -type f -iname '*.cab' -print0 2>/dev/null | sort -z)

    # Windows MSI installers are interactive payloads. Recognition is by
    # hash/size, because the MSI's OLE container signature is the same for all
    # MSIs and would match every installer disc ever made.
    say "  scanning MSI installers"
    while IFS= read -r -d '' f; do
        rec=$(recognize_msi "$f") || continue
        h=$(sha256_of "$f")
        case "$seen" in *"|$h|"*) continue ;; esac
        seen="$seen|$h|"
        IFS='|' read -r k lbl etarget eexe <<<"$rec"
        case "$seen_keys" in *"|$k|"*) continue ;; esac
        seen_keys="$seen_keys|$k|"
        INSTALLER_FILES+=("$f")
        INSTALLER_KEYS+=("$k")
        INSTALLER_LABELS+=("$(demo_display_name "$k" "$lbl")")
        INSTALLER_ORIG_LABELS+=("$lbl")
        INSTALLER_KINDS+=("msi")
        INSTALLER_TARGETS+=("$etarget")
        INSTALLER_EXES+=("$eexe")
        INSTALLER_SIGS+=("")
        INSTALLER_ROOTS+=("")
    done < <(find -L "$INSTALLERS" -maxdepth 3 -type f -iname '*.msi' -print0 2>/dev/null | sort -z)

    if [ -z "$ARCHIVE_TOOL" ] && archive_candidate_find "$INSTALLERS" | grep -qz .; then
        say "notice: archive candidates are present, but no 7z tool was found (7z, 7za or 7zz)"
        return 0
    fi

    while IFS= read -r -d '' f; do
        case "$f" in
            *.iso|*.ISO)
                eiso=$(recognize_installshield_container "$f") || continue
                h=$(sha256_of "$f")
                case "$seen" in *"|$h|"*) continue ;; esac
                seen="$seen|$h|"
                IFS='|' read -r k lbl etarget eexe <<<"$eiso"
                case "$seen_keys" in *"|$k|"*) continue ;; esac
                seen_keys="$seen_keys|$k|"
                INSTALLER_FILES+=("$f")
                INSTALLER_KEYS+=("$k")
                INSTALLER_LABELS+=("$(demo_display_name "$k" "$lbl")")
        INSTALLER_ORIG_LABELS+=("$lbl")
                INSTALLER_KINDS+=("installshield_container")
                INSTALLER_TARGETS+=("$etarget")
                INSTALLER_EXES+=("$eexe")
                INSTALLER_SIGS+=("")
                INSTALLER_ROOTS+=("")
                continue
                ;;
        esac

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
        INSTALLER_ORIG_LABELS+=("$lbl")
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
        local kind=${INSTALLER_KINDS[$i]:-exe}
        if [ "$kind" = installshield ] && [ "$GUI_ENABLED" = 1 ] && [ "$k" != chameleonms ]; then
            kind=installshield_setup
        fi

        SELECTED_FILES+=("$f")
        SELECTED_KEYS+=("$k")
        SELECTED_LABELS+=("$lbl")
        SELECTED_KINDS+=("$kind")
        SELECTED_TARGETS+=("${INSTALLER_TARGETS[$i]:-}")
        SELECTED_EXES+=("${INSTALLER_EXES[$i]:-}")
        SELECTED_SIGS+=("${INSTALLER_SIGS[$i]:-}")
        SELECTED_ROOTS+=("${INSTALLER_ROOTS[$i]:-}")
    done
}

INSTALL_SCAN_DONE=0

installer_path_for_demo() {
    local key=$1 i ik lbl
    ik=$key

    case "$key" in
        chameleondx) ik=chameleon ;;
        boxster|firetruck|scorpion|wanda) ik=launchdemos ;;
        zoom|ring|bee|bike|principles3d|monument-hand|monument-pond|monument-stone) ik=demosuite ;;
    esac

    if [ "$key" = froggylite ]; then
        for i in "${!INSTALLER_KEYS[@]}"; do
            [ "${INSTALLER_KEYS[$i]}" = froggy ] || continue
            lbl=${INSTALLER_ORIG_LABELS[$i]:-}
            case "$lbl" in
                *[Ff]roggy*[Ll]ite*|*"Froggy and Froggy Lite"*)
                    printf '%s\n' "${INSTALLER_FILES[$i]}"
                    return 0
                    ;;
            esac
        done
        return 1
    fi

    for i in "${!INSTALLER_KEYS[@]}"; do
        if [ "${INSTALLER_KEYS[$i]}" = "$ik" ]; then
            printf '%s\n' "${INSTALLER_FILES[$i]}"
            return 0
        fi
    done

    return 1
}

installer_descriptor_for_demo() {
    local key=$1 path file label i ik
    ik=$key
    case "$key" in
        chameleondx) ik=chameleon ;;
        boxster|firetruck|scorpion|wanda) ik=launchdemos ;;
        zoom|ring|bee|bike|principles3d|monument-hand|monument-pond|monument-stone) ik=demosuite ;;
    esac

    path=$(installer_path_for_demo "$key" || true)
    [ -n "$path" ] || return 1

    file=$(basename "$path")
    for i in "${!INSTALLER_FILES[@]}"; do
        [ "${INSTALLER_FILES[$i]}" = "$path" ] || continue
        label=${INSTALLER_ORIG_LABELS[$i]:-}
        case "$label" in
            *[Ff]roggy*[Ll]ite*|*"Froggy and Froggy Lite"*)
                printf '%s (Froggy + Froggy Lite)\n' "$file"
                return 0
                ;;
        esac
    done

    printf '%s\n' "$file"
}

install_preview_dialog() {
    local i key exe desc display file rows=() found=0 zen_text

    if [ "${INSTALL_SCAN_DONE:-0}" = 0 ]; then
        collect_installers
        INSTALL_SCAN_DONE=1
    fi

    for entry in "${DEMOS[@]}"; do
        IFS='|' read -r key exe desc <<<"$entry"
        display=$(demo_preview_label "$key" "$desc")
        file=$(installer_descriptor_for_demo "$key" || true)
        if [ -z "$file" ]; then
            file='Not found'
        else
            found=$((found+1))
        fi
        rows+=("$display" "$file")
    done

    if [ ${#rows[@]} -eq 0 ]; then
        zenity --error --title='NVIDIA techdemos installer' \
            --text="Internal error: the demo table is empty." || true
        return 1
    fi

    local zen_text="Found $found of ${#DEMOS[@]} installers"
    zen_text+=$'\n'
    zen_text+="$INSTALLERS"
    zen_text+=$'\n\nPress Install all to continue, Cancel to stop.'

    zenity --title='NVIDIA techdemos installer' \
        --list --width=900 --height=540 \
        --text="$zen_text" \
        --column='Demo' --column='Installer file' \
        --ok-label='Install all' --cancel-label='Cancel' \
        "${rows[@]}" >/dev/null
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
    if [ "$(witness_changed "$w1" "$w2")" = same ]; then
        echo "  ok   same state -> same ($w1)"; ok=$((ok+1))
    else echo "  FAIL same state should report same"; ko=$((ko+1)); fi
    printf 'ccc\n' > "$PREFIX/drive_c/Program Files/x/three.txt"
    w3=$(prefix_witness)
    if [ "$(witness_changed "$w2" "$w3")" = changed ]; then
        echo "  ok   file added -> changed ($w2 -> $w3)"; ok=$((ok+1))
    else echo "  FAIL added file not detected"; ko=$((ko+1)); fi
    printf 'x\n' > "$PREFIX/drive_c/Program Files/x/three.txt"
    w4=$(prefix_witness)
    if [ "$(witness_changed "$w3" "$w4")" = changed ]; then
        echo "  ok   same file count, different bytes -> changed ($w3 -> $w4)"; ok=$((ok+1))
    else echo "  FAIL byte-only change not detected"; ko=$((ko+1)); fi
    # The witness does NOT claim to detect every modification: rewriting a file with the
    # same number of bytes is invisible to it by design (count and byte sum unchanged).
    # That is why the expected-executable check stays in place as well. Asserting the
    # limitation here keeps it written down instead of hidden.
    # "bbbb\n" is 5 bytes; "cccc\n" is 5 bytes too, so file count AND byte sum are both
    # unchanged while the content differs. That is the blind spot, asserted as such.
    printf 'cccc\n' > "$PREFIX/drive_c/Program Files/x/two.txt"
    w6=$(prefix_witness)
    if [ "$(witness_changed "$w4" "$w6")" = same ]; then
        echo "  ok   KNOWN LIMIT: same count and same bytes, different content -> the witness does not see it"; ok=$((ok+1))
    else echo "  FAIL documented limit does not match the behavior"; ko=$((ko+1)); fi
    rm -f "$PREFIX/drive_c/Program Files/x/one.txt"
    w5=$(prefix_witness)
    if [ "$(witness_changed "$w4" "$w5")" = changed ]; then
        echo "  ok   file removed -> changed"; ok=$((ok+1))
    else echo "  FAIL file removal not detected"; ko=$((ko+1)); fi
    rm -rf "$tmp"
    echo "SELFTEST_WITNESS=$([ $ko -eq 0 ] && echo PASS || echo FAIL) ($ok ok, $ko failed)"
    [ $ko -eq 0 ] || exit 1
    exit 0
fi

# A scan/verify should not require an installer directory that the user may have
# deliberately cleaned away, and should not require Wine just to read the prefix.
# Those dependencies apply only when ACTION=install actually runs setup payloads.
GUI_ENABLED=0
GUI_PROGRESS=0
if [ "$ACTION" = install ] && [ "$GUI_OFF" != 1 ]; then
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

if [ "$ACTION" = install ] && [ "$GUI_ENABLED" = 1 ] && [ -z "$ONLY" ] && [ "$RUNTIME_ONLY" != 1 ]; then
    if [ ! -d "$INSTALLERS" ]; then
        zenity --error --title='NVIDIA techdemos installer' \
            --text="Installer directory not found:
$INSTALLERS" || true
        die "installer directory not found: $INSTALLERS"
    fi

    if ! install_preview_dialog; then
        say "installation cancelled"
        exit 0
    fi
fi

if [ "$ACTION" = install ]; then
    [ -x "$WINE" ] || die "wine not found: $WINE (run ./build.sh --release or ./build.sh first, or set NV_WINE=/path/to/wine)"
    [ -d "$INSTALLERS" ] || die "installer directory not found: $INSTALLERS
  put the installer files in this repository directory, or pass --installers DIR"
fi

if [ "$ACTION" = list ] || [ "$ACTION" = verify ] || [ "$ACTION" = dry_run ]; then
    if [ "$ACTION" != verify ] && [ -d "$INSTALLERS" ]; then
        say "installers in $INSTALLERS (recognized by content, not by filename)"
        shopt -s nullglob
        for f in "$INSTALLERS"/*.exe; do
            rec=$(recognize "$f")
            if [ -n "$rec" ]; then
                IFS='|' read -r k lbl <<<"$rec"
                disp=$lbl
                mod='(interactive installer)'
                printf '  FOUND    %-58s -> %-11s %-20s %s\n' "$(basename "$f")" "$k" "$disp" "$mod"
            else
                rec=$(recognize_installshield "$f")
                if [ -n "$rec" ]; then
                    IFS='|' read -r k lbl _ _ _ _ <<<"$rec"
                    disp=$lbl
                    if [ "$GUI_ENABLED" = 1 ] && [ "$k" != chameleonms ]; then
                        printf '  FOUND    %-58s -> %-11s %-20s %s\n' "$(basename "$f")" "$k" "$disp" '(InstallShield self-extractor)'
                    else
                        printf '  FOUND    %-58s -> %-11s %-20s %s\n' "$(basename "$f")" "$k" "$disp" '(InstallShield/unshield payload)'
                    fi
                else
                    printf '  SKIPPED  %-58s   content is not in the supported table; sha256=%s\n' \
                        "$(basename "$f")" "$(sha256_of "$f")"
                fi
            fi
        done

        while IFS= read -r -d '' f; do
            rec=$(recognize_msi "$f")
            if [ -n "$rec" ]; then
                IFS='|' read -r k lbl _ _ <<<"$rec"
                disp=$lbl
                printf '  FOUND    %-58s -> %-11s %-20s %s\n' "$(basename "$f")" "$k" "$disp" '(MSI installer)'
            else
                printf '  SKIPPED  %-58s   MSI content is not in the supported table; sha256=%s\n' \
                    "$(basename "$f")" "$(sha256_of "$f")"
            fi
        done < <(find -L "$INSTALLERS" -maxdepth 3 -type f -iname '*.msi' -print0 2>/dev/null | sort -z)

        if [ -n "$ARCHIVE_TOOL" ]; then
            while IFS= read -r -d '' f; do
                case "$f" in
                    *.iso|*.ISO)
                        rec=$(recognize_installshield_container "$f")
                        if [ -n "$rec" ]; then
                            IFS='|' read -r k lbl _ _ <<<"$rec"
                            disp=$lbl
                            printf '  FOUND    %-58s -> %-11s %-20s %s\n' "$(basename "$f")" "$k" "$disp" "(ISO InstallShield payload via 7z)"
                        else
                            printf '  SKIPPED  %-58s   archive is not recognized by content; sha256=%s\n' \
                                "$(basename "$f")" "$(sha256_of "$f")"
                        fi
                        continue
                        ;;
                esac

                rec=$(recognize_archive "$f")
                if [ -n "$rec" ]; then
                    IFS='|' read -r k lbl _ _ _ _ <<<"$rec"
                    disp=$lbl
                    printf '  FOUND    %-58s -> %-11s %-20s %s\n' "$(basename "$f")" "$k" "$disp" "(archive extraction via 7z)"
                else
                    printf '  SKIPPED  %-58s   archive is not recognized by content; sha256=%s\n' \
                        "$(basename "$f")" "$(sha256_of "$f")"
                fi
            done < <(archive_candidate_find "$INSTALLERS")
        elif archive_candidate_find "$INSTALLERS" | grep -qz .; then
            printf '  NOTICE   no archive tool found (7z, 7za or 7zz); archive candidates will not be installed\n'
        fi
        echo
    fi
    if [ "$ACTION" = dry_run ]; then
        say "dry run: no executable will be launched; these would be"
        collect_installers
        select_installers
        for i in "${!SELECTED_FILES[@]}"; do
            kind=${SELECTED_KINDS[$i]:-exe}
            if [ "$kind" = archive ]; then
                printf '  %-20s %-8s %s [archive via 7z]\n' "${SELECTED_LABELS[$i]}" "${SELECTED_KEYS[$i]}" "${SELECTED_FILES[$i]}"
            elif [ "$kind" = installshield ]; then
                printf '  %-20s %-8s %s [InstallShield/unshield payload]\n' "${SELECTED_LABELS[$i]}" "${SELECTED_KEYS[$i]}" "${SELECTED_FILES[$i]}"
            elif [ "$kind" = installshield_setup ]; then
                printf '  %-20s %-8s %s [InstallShield self-extractor]\n' "${SELECTED_LABELS[$i]}" "${SELECTED_KEYS[$i]}" "${SELECTED_FILES[$i]}"
            elif [ "$kind" = installshield_cab ]; then
                printf '  %-20s %-8s %s [InstallShield CAB payload]\n' "${SELECTED_LABELS[$i]}" "${SELECTED_KEYS[$i]}" "${SELECTED_FILES[$i]}"
            elif [ "$kind" = installshield_container ]; then
                printf '  %-20s %-8s %s [ISO InstallShield payload]\n' "${SELECTED_LABELS[$i]}" "${SELECTED_KEYS[$i]}" "${SELECTED_FILES[$i]}"
            elif [ "$kind" = msi ]; then
                printf '  %-20s %-8s %s [MSI installer]\n' "${SELECTED_LABELS[$i]}" "${SELECTED_KEYS[$i]}" "${SELECTED_FILES[$i]}"
            else
                printf '  %-20s %-8s %s [interactive installer]\n' "${SELECTED_LABELS[$i]}" "${SELECTED_KEYS[$i]}" "${SELECTED_FILES[$i]}"
            fi
        done
        echo
    fi
    report
    # A check that finds nothing must not exit 0: that is how the search using
    # the wrong capitalization stayed hidden (it printed "0 of 10" and returned success).
    if [ "${REPORT_FOUND:-0}" = "0" ]; then
        echo "VERIFY: no demo was found in the prefix: $PREFIX" >&2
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
if [ "${INSTALL_SCAN_DONE:-0}" = 0 ]; then
    collect_installers
    INSTALL_SCAN_DONE=1
fi
select_installers
scelti=${#SELECTED_FILES[@]}
total_found=$(find -L "$INSTALLERS" -maxdepth 3 -type f \
    \( -iname '*.exe' -o -iname '*.msi' -o -iname '*.zip' -o -iname '*.rar' \
       -o -iname '*.7z' \) \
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
    elif [ "$kind" = installshield ]; then
        say "InstallShield payload: $name"
    elif [ "$kind" = installshield_setup ]; then
        say "InstallShield setup: $name"
    elif [ "$kind" = installshield_cab ]; then
        say "InstallShield CAB payload: $name"
    elif [ "$kind" = installshield_container ]; then
        say "ISO InstallShield payload: $name"
    elif [ "$kind" = msi ]; then
        say "MSI installer: $name"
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
    elif [ "$kind" = installshield ]; then
        target_root=$(prefix_target_root "$atarget") || target_root=""
        if [ -n "$target_root" ] && target_has_payload "$target_root" "$aexe"; then
            say "  InstallShield payload already installed in the prefix: $target_root"
            progress_update "Completed: $dlabel" "$done_pct"
            continue
        fi

        extract_installshield_payload "$dkey" "$file" "$dlabel" "$asign" "$aroot" "$atarget" "$aexe"
        rc=$?
        if [ "$rc" -ne 0 ]; then
            falliti=$((falliti+1))
            progress_update "Completed: $dlabel" "$done_pct"
            continue
        fi
        say "  InstallShield payload exited RC=$rc - which proves nothing, so the files are checked below"
    elif [ "$kind" = installshield_setup ]; then
        run_installshield_setup "$file"
        rc=$?
        if [ "$rc" -ne 0 ]; then
            falliti=$((falliti+1))
            progress_update "Completed: $dlabel" "$done_pct"
            continue
        fi
        say "  InstallShield setup exited RC=$rc - which proves nothing, so the files are checked below"
    elif [ "$kind" = installshield_cab ]; then
        target_root=$(prefix_target_root "$atarget") || target_root=""
        if [ -n "$target_root" ] && target_has_payload "$target_root" "$aexe"; then
            say "  InstallShield CAB payload already installed in the prefix: $target_root"
            progress_update "Completed: $dlabel" "$done_pct"
            continue
        fi

        extract_installshield_cab_payload "$dkey" "$file" "$dlabel" "$atarget" "$aexe"
        rc=$?
        if [ "$rc" -ne 0 ]; then
            falliti=$((falliti+1))
            progress_update "Completed: $dlabel" "$done_pct"
            continue
        fi
        say "  InstallShield CAB payload exited RC=$rc - which proves nothing, so the files are checked below"
    elif [ "$kind" = installshield_container ]; then
        target_root=$(prefix_target_root "$atarget") || target_root=""
        if [ -n "$target_root" ] && target_has_payload "$target_root" "$aexe"; then
            say "  ISO InstallShield payload already installed in the prefix: $target_root"
            progress_update "Completed: $dlabel" "$done_pct"
            continue
        fi

        extract_installshield_container_payload "$dkey" "$file" "$dlabel" "$atarget" "$aexe"
        rc=$?
        if [ "$rc" -ne 0 ]; then
            falliti=$((falliti+1))
            progress_update "Completed: $dlabel" "$done_pct"
            continue
        fi
        say "  ISO InstallShield payload exited RC=$rc - which proves nothing, so the files are checked below"
    elif [ "$kind" = msi ]; then
        say "  interactive MSI: click through msiexec (Next / Install / Finish)."
        say "  Wine uses its built-in msiexec; no silent switch is added."
        "$WINE" msiexec.exe /i "$file"
        rc=$?
        "$WINE" wineserver -k -w 2>/dev/null
        say "  MSI installer exited RC=$rc - which proves nothing, so the files are checked below"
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
    if [ "$(witness_changed "$prima" "$dopo")" = same ]; then
        # Nothing at all was written: whatever the exit code said, this installer did not
        # install. Counted as a failure so the summary cannot claim a clean run.
        say "  FAILED: the prefix did not change at all (witness $dopo identical to before): the installer wrote no files"
        falliti=$((falliti+1))
    else
        say "  prefix witness: $prima -> $dopo (files written by the installer)"
    fi

    # The exit code of Wine proves nothing: an installer can exit RC=0 without installing
    # the expected payload. Keep the expected-executable check.
    exp=""
    for entry in "${DEMOS[@]}"; do
        IFS='|' read -r k e _ <<<"$entry"; [ "$k" = "$dkey" ] && exp=$e
    done
    if [ -n "$exp" ]; then
        if [ -n "$(find_exe "$exp")" ]; then
            say "  verified: $exp is present in the prefix"

        else
            say "  FAILED: $name exited with RC=$rc but $exp is not found in the prefix"
            falliti=$((falliti+1))
        fi
    fi

    progress_update "Completed: $dlabel" "$done_pct"
done
fi

progress_stop
trap - EXIT INT TERM

say "selected: $scelti   unrecognized or skipped: $scartati   failed installations: $falliti"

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

NV_D7VK_DIR=${NV_D7VK_PREFIX:-}
if [ -z "$NV_D7VK_DIR" ]; then
    if [ -d "$DIR/build-release/d7vk/x32" ]; then
        NV_D7VK_DIR="$DIR/build-release/d7vk/x32"
    else
        NV_D7VK_DIR="$DIR/build/d7vk/x32"
    fi
fi

# Timbury needs companion files, not a modified installer payload.  The tools
# refuse to touch anything except the known BugLooker.exe hash and write their
# files next to it.  The product companion is the race winmm.dll: it leaves
# BugLooker.exe original and patches the startup steering loop in memory.
# build.sh compiles the prebuilt artifact from the repo sources; the installer
# only installs that prebuilt artifact into the payload.
if [ -x "$DIR/tools/nv_timbury_race_winmm_patch.py" ] && command -v python3 >/dev/null 2>&1; then
    first_timbury=$(find_exe BugLooker.exe | head -1)
    if [ -n "$first_timbury" ]; then
        if [ -f "$DIR/tools/nv_timbury_race_winmm.dll" ]; then
            if python3 "$DIR/tools/nv_timbury_race_winmm_patch.py" --prebuilt "$DIR/tools/nv_timbury_race_winmm.dll" "$first_timbury"; then
                say "  Timbury race companion installed from the prebuilt tool"
            else
                say "  FAILED: Timbury race winmm.dll was not installed; run.sh timbury may start badly"
                falliti=$((falliti+1))
            fi
        else
            say "  FAILED: tools/nv_timbury_race_winmm.dll is missing; run ./build.sh first"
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
    local shim_prebuilt="$DIR/tools/nv_d3dx10_shim.dll"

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

    [ -f "$shim_prebuilt" ] || {
        echo "  ERROR: tools/nv_d3dx10_shim.dll is missing; run ./build.sh first" >&2
        return 1
    }
    cp -f "$shim_prebuilt" "$bin/d3dx10.dll" || return 1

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

# The full GeForce 3 Chameleon installer provides both ChameleonGL.exe and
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
dxgi.customDeviceDesc = "NVIDIA GeForce 3"
dxvk.maxFrameRate = 60
dxgi.syncInterval = 1
d3d9.presentInterval = 1
NV_CHAMELEON_DXVKCONF
    fi
}
first_chameleon_dx=$(find_exe ChameleonDX.exe | head -1)
if [ -n "$first_chameleon_dx" ]; then
    if setup_chameleon_runtime "$first_chameleon_dx"; then
        say "  Chameleon DX runtime: patched DXVK D3D8 modules installed next to ChameleonDX.exe"
    else
        say "  FAILED: Chameleon DX runtime files were not completed; run.sh chameleondx may not start"
        falliti=$((falliti+1))
    fi
fi

# Chameleon Multiskin ships glut32.dll under models/, but its PE imports it and
# Wine resolves application-directory DLLs from binaries/. Put a copy beside the
# executable without changing the payload file already present in models/.
setup_chameleonms_runtime() {
    local exe=$1 bin src
    bin=$(cd "$(dirname "$exe")" && pwd)
    src="$bin/../models/glut32.dll"
    [ -f "$src" ] || return 0
    [ -f "$bin/glut32.dll" ] && return 0
    cp -f "$src" "$bin/glut32.dll"
}

first_chameleonms=$(find_exe ChameleonGL.exe | grep -F -i '/Nvidia Demos/Chameleon Multiskin/binaries/ChameleonGL.exe' | head -1)
if [ -n "$first_chameleonms" ]; then
    if setup_chameleonms_runtime "$first_chameleonms"; then
        say "  Chameleon Multiskin runtime: glut32.dll made available next to ChameleonGL.exe"
    else
        say "  FAILED: Chameleon Multiskin runtime files were not completed; run.sh chameleonms may not start"
        falliti=$((falliti+1))
    fi
fi

# Toy Soldiers is a DirectDraw/Direct3D7 demo. Its Windows shortcut passes
# setup_fullscreen.txt on the command line, while the toolchain product uses
# setup_window.txt by default. Wine's native Direct3D7 path starts but freezes
# after a few frames, so the runtime is D7VK: a DXVK 3.2.1 derivative that
# exposes D3D7 and proxies Wine's DirectDraw surfaces.
setup_toysoldiers_runtime() {
    local exe=$1 bin dll src need_d7vk=0
    bin=$(cd "$(dirname "$exe")" && pwd)

    for dll in ddraw.dll d3d8.dll dxgi.dll; do
        if [ ! -f "$NV_D7VK_DIR/$dll" ]; then need_d7vk=1; fi
    done

    if [ "$need_d7vk" = 1 ] && [ -x "$DIR/build.sh" ]; then
        say "D7VK x32 DLLs missing in $NV_D7VK_DIR: building D7VK through build.sh"
        "$DIR/build.sh" --d7vk-only || return 1
    elif [ "$need_d7vk" = 1 ]; then
        echo "  ERROR: D7VK x32 DLLs missing in $NV_D7VK_DIR; run: $DIR/build.sh --d7vk-only" >&2
        return 1
    fi

    for dll in ddraw.dll d3d8.dll dxgi.dll; do
        src="$NV_D7VK_DIR/$dll"
        [ -f "$src" ] || {
            echo "  ERROR: missing D7VK DLL: $src" >&2
            return 1
        }
        if [ -f "$bin/$dll" ] && [ ! -f "$bin/$dll.before_toysoldiers_setup" ]; then
            cp -f "$bin/$dll" "$bin/$dll.before_toysoldiers_setup"
        fi
        cp -f "$src" "$bin/$dll"
    done

    # D7VK still reads the file name dxvk.conf. The local file intentionally
    # carries no product option right now: the accepted Toy Soldiers fix is in
    # patches/d7vk, while the signed-ADD experiment was rejected because it
    # removed the cubemap contribution and made the hats too dark.
    cat > "$bin/dxvk.conf" <<'NV_TOYSOLDIERS_D7VKCONF'
[ToySoldiersDX7.exe]
# Accepted product path: D7VK uses upstream Direct3D9 texture-stage semantics
# for this title. The DirectDraw7 cube-map guards live in patches/d7vk.
NV_TOYSOLDIERS_D7VKCONF
}
# Creature is the other GeForce 2 NRender DX7 demo found in this payload. It
# uses the same D7VK runtime path: Wine DirectDraw proxy plus D7VK D3D7.
setup_creature_runtime() {
    local exe=$1 bin dll src need_d7vk=0
    bin=$(cd "$(dirname "$exe")" && pwd)

    for dll in ddraw.dll d3d8.dll dxgi.dll; do
        if [ ! -f "$NV_D7VK_DIR/$dll" ]; then need_d7vk=1; fi
    done

    if [ "$need_d7vk" = 1 ] && [ -x "$DIR/build.sh" ]; then
        say "D7VK x32 DLLs missing in $NV_D7VK_DIR: building D7VK through build.sh"
        "$DIR/build.sh" --d7vk-only || return 1
    elif [ "$need_d7vk" = 1 ]; then
        echo "  ERROR: D7VK x32 DLLs missing in $NV_D7VK_DIR; run: $DIR/build.sh --d7vk-only" >&2
        return 1
    fi

    for dll in ddraw.dll d3d8.dll dxgi.dll; do
        src="$NV_D7VK_DIR/$dll"
        [ -f "$src" ] || {
            echo "  ERROR: missing D7VK DLL: $src" >&2
            return 1
        }
        if [ -f "$bin/$dll" ] && [ ! -f "$bin/$dll.before_creature_setup" ]; then
            cp -f "$bin/$dll" "$bin/$dll.before_creature_setup"
        fi
        cp -f "$src" "$bin/$dll"
    done

    # D7VK reads dxvk.conf. Creature starts with the shipped windowed setup
    # file; no title-specific D7VK option is enabled yet.
    cat > "$bin/dxvk.conf" <<'NV_CREATURE_D7VKCONF'
[CreatureViewerDX7.exe]
# Accepted D7VK runtime. Creature uses the shipped setup_window.txt command
# line unless a future profile needs a generated setup file.
NV_CREATURE_D7VKCONF
}
first_creature=$(find_exe CreatureViewerDX7.exe | head -1)
if [ -n "$first_creature" ]; then
    if setup_creature_runtime "$first_creature"; then
        say "  Creature D7VK runtime installed next to CreatureViewerDX7.exe"
    else
        say "  FAILED: Creature D7VK runtime files were not completed; run.sh creature may not start"
        falliti=$((falliti+1))
    fi
fi

# Cave (nVidia - Alien Technology) is a DirectDraw/Direct3D FUN labs screensaver
# payload. Its native setup.cfg is written by Setup.exe; the product runtime is
# D7VK, the same Direct3D7 path used by Toy Soldiers and Creature.
setup_cave_runtime() {
    local exe=$1 bin dll src need_d7vk=0
    bin=$(cd "$(dirname "$exe")" && pwd)

    for dll in ddraw.dll d3d8.dll dxgi.dll; do
        if [ ! -f "$NV_D7VK_DIR/$dll" ]; then need_d7vk=1; fi
    done

    if [ "$need_d7vk" = 1 ] && [ -x "$DIR/build.sh" ]; then
        say "D7VK x32 DLLs missing in $NV_D7VK_DIR: building D7VK through build.sh"
        "$DIR/build.sh" --d7vk-only || return 1
    elif [ "$need_d7vk" = 1 ]; then
        echo "  ERROR: D7VK x32 DLLs missing in $NV_D7VK_DIR; run: $DIR/build.sh --d7vk-only" >&2
        return 1
    fi

    for dll in ddraw.dll d3d8.dll dxgi.dll; do
        src="$NV_D7VK_DIR/$dll"
        [ -f "$src" ] || {
            echo "  ERROR: missing D7VK DLL: $src" >&2
            return 1
        }
        if [ -f "$bin/$dll" ] && [ ! -f "$bin/$dll.before_cave_setup" ]; then
            cp -f "$bin/$dll" "$bin/$dll.before_cave_setup"
        fi
        cp -f "$src" "$bin/$dll"
    done

    # D7VK reads dxvk.conf. Cave uses D3D9 swapchain semantics under the hood,
    # so its 60FPS pacing guard belongs in dxvk.conf rather than MESA_MAXFPS.
    cat > "$bin/dxvk.conf" <<'NV_CAVE_D7VKCONF'
[FUN labs - Lights.exe]
# Cave's FUN labs pacing needs a modern 60FPS guard. The Direct3D7 device is
# implemented through D7VK's D3D9/DXGI path.
d3d9.maxFrameRate = 60
dxgi.maxFrameRate = 60

[Lights.scr]
# Same renderer as FUN labs - Lights.exe, kept in case the screensaver form is
# ever launched directly.
d3d9.maxFrameRate = 60
dxgi.maxFrameRate = 60
NV_CAVE_D7VKCONF
}
first_cave=$(find_exe 'FUN labs - Lights.exe' | head -1)
if [ -n "$first_cave" ]; then
    if setup_cave_runtime "$first_cave"; then
        say "  Cave D7VK runtime installed next to FUN labs - Lights.exe"
    else
        say "  FAILED: Cave D7VK runtime files were not completed; run.sh cave may not start"
        falliti=$((falliti+1))
    fi
fi

# Gothic Chapel is techdemo 10, an Alien Technology FUN labs payload sharing
# the same DirectDraw/Direct3D engine and setup.cfg format as Cave. It uses
# D7VK through the same D3D9/DXGI swapchain path.
setup_gothic_runtime() {
    local exe=$1 bin dll src need_d7vk=0
    bin=$(cd "$(dirname "$exe")" && pwd)

    for dll in ddraw.dll d3d8.dll dxgi.dll; do
        if [ ! -f "$NV_D7VK_DIR/$dll" ]; then need_d7vk=1; fi
    done

    if [ "$need_d7vk" = 1 ] && [ -x "$DIR/build.sh" ]; then
        say "D7VK x32 DLLs missing in $NV_D7VK_DIR: building D7VK through build.sh"
        "$DIR/build.sh" --d7vk-only || return 1
    elif [ "$need_d7vk" = 1 ]; then
        echo "  ERROR: D7VK x32 DLLs missing in $NV_D7VK_DIR; run: $DIR/build.sh --d7vk-only" >&2
        return 1
    fi

    for dll in ddraw.dll d3d8.dll dxgi.dll; do
        src="$NV_D7VK_DIR/$dll"
        [ -f "$src" ] || {
            echo "  ERROR: missing D7VK DLL: $src" >&2
            return 1
        }
        if [ -f "$bin/$dll" ] && [ ! -f "$bin/$dll.before_gothic_setup" ]; then
            cp -f "$bin/$dll" "$bin/$dll.before_gothic_setup"
        fi
        cp -f "$src" "$bin/$dll"
    done

    cat > "$bin/dxvk.conf" <<'NV_GOTHIC_D7VKCONF'
[HLights.exe]
# Gothic Chapel uses the same Alien Technology Direct3D engine as Cave. Its
# pacing guard is D7VK/D3D9, so it belongs in dxvk.conf, not MESA_MAXFPS.
d3d9.maxFrameRate = 60
dxgi.maxFrameRate = 60
NV_GOTHIC_D7VKCONF
}
first_gothic=$(find_exe HLights.exe | head -1)
if [ -n "$first_gothic" ]; then
    if setup_gothic_runtime "$first_gothic"; then
        say "  Gothic Chapel D7VK runtime installed next to HLights.exe"
    else
        say "  FAILED: Gothic Chapel D7VK runtime files were not completed; run.sh gothic may not start"
        falliti=$((falliti+1))
    fi
fi

# Crystal Ball is GeForce 256 techdemo 2, an NRender Direct3D7 castle/crystal
# ball viewer. It uses the same runtime family as Creature and Toy Soldiers:
# Wine DirectDraw7 objects plus D7VK's Direct3D7-to-D3D9/Vulkan path.
setup_crystalball_runtime() {
    local exe=$1 bin dll src need_d7vk=0
    bin=$(cd "$(dirname "$exe")" && pwd)

    for dll in ddraw.dll d3d8.dll dxgi.dll; do
        if [ ! -f "$NV_D7VK_DIR/$dll" ]; then need_d7vk=1; fi
    done

    if [ "$need_d7vk" = 1 ] && [ -x "$DIR/build.sh" ]; then
        say "D7VK x32 DLLs missing in $NV_D7VK_DIR: building D7VK through build.sh"
        "$DIR/build.sh" --d7vk-only || return 1
    elif [ "$need_d7vk" = 1 ]; then
        echo "  ERROR: D7VK x32 DLLs missing in $NV_D7VK_DIR; run: $DIR/build.sh --d7vk-only" >&2
        return 1
    fi

    for dll in ddraw.dll d3d8.dll dxgi.dll; do
        src="$NV_D7VK_DIR/$dll"
        [ -f "$src" ] || {
            echo "  ERROR: missing D7VK DLL: $src" >&2
            return 1
        }
        if [ -f "$bin/$dll" ] && [ ! -f "$bin/$dll.before_crystalball_setup" ]; then
            cp -f "$bin/$dll" "$bin/$dll.before_crystalball_setup"
        fi
        cp -f "$src" "$bin/$dll"
    done

    # The Direct3D7 device is implemented through D7VK's D3D9/DXGI swapchain
    # path, so Crystal Ball's 60FPS pacing guard belongs in dxvk.conf.
    cat > "$bin/dxvk.conf" <<'NV_CRYSTALBALL_D7VKCONF'
[CastleViewerDX7.exe]
d3d9.maxFrameRate = 60
dxgi.maxFrameRate = 60
NV_CRYSTALBALL_D7VKCONF
}
first_crystalball=$(find_exe CastleViewerDX7.exe | head -1)
if [ -n "$first_crystalball" ]; then
    if setup_crystalball_runtime "$first_crystalball"; then
        say "  Crystal Ball D7VK runtime installed next to CastleViewerDX7.exe"
    else
        say "  FAILED: Crystal Ball D7VK runtime files were not completed; run.sh crystalball may not start"
        falliti=$((falliti+1))
    fi
fi

# The GeForce 256 Launch Demos bundle has four model demos sharing the same
# Direct3D7 NvDemo engine. Its actual executables are in shared/, so D7VK's
# ddraw/d3d8/dxgi modules belong next to those executables.
setup_launchdemos_runtime() {
    local exe=$1 bin dll src need_d7vk=0
    bin=$(cd "$(dirname "$exe")" && pwd)

    # The D7VK runtime is for the GeForce 256 Launch Demos engine only. Some
    # DemoSuite viewer programs also contain a file named TestWindow.exe, but
    # their accepted runtime is Wine native DirectDraw. Refuse to place D7VK
    # modules or `ddraw_.dll` in any other payload directory. The prefix can
    # contain lower-case path spellings, so match the payload directory without
    # depending on the capitalization chosen by the original installer.
    shopt -s nocasematch
    case "$bin" in
        */'Launch Demos/shared') ;;
        *)
            shopt -u nocasematch
            echo "  ERROR: refusing to install Launch Demos D7VK runtime in $bin" >&2
            return 1
            ;;
    esac
    shopt -u nocasematch

    for dll in ddraw.dll d3d8.dll dxgi.dll; do
        if [ ! -f "$NV_D7VK_DIR/$dll" ]; then need_d7vk=1; fi
    done

    if [ "$need_d7vk" = 1 ] && [ -x "$DIR/build.sh" ]; then
        say "D7VK x32 DLLs missing in $NV_D7VK_DIR: building D7VK through build.sh"
        "$DIR/build.sh" --d7vk-only || return 1
    elif [ "$need_d7vk" = 1 ]; then
        echo "  ERROR: D7VK x32 DLLs missing in $NV_D7VK_DIR; run: $DIR/build.sh --d7vk-only" >&2
        return 1
    fi

    for dll in ddraw.dll d3d8.dll dxgi.dll; do
        src="$NV_D7VK_DIR/$dll"
        [ -f "$src" ] || {
            echo "  ERROR: missing D7VK DLL: $src" >&2
            return 1
        }
        if [ -f "$bin/$dll" ] && [ ! -f "$bin/$dll.before_launchdemos_setup" ]; then
            cp -f "$bin/$dll" "$bin/$dll.before_launchdemos_setup"
        fi
        cp -f "$src" "$bin/$dll"
    done

    # The Launch Demos engine probes `ddraw_.dll` first. Copying the patched
    # D7VK ddraw module under that name makes the engine load D7VK directly
    # instead of falling back to Wine's builtin DirectDraw/wined3d path.
    if [ -f "$bin/ddraw.dll" ]; then
        cp -f "$bin/ddraw.dll" "$bin/ddraw_.dll"
    fi

    cat > "$bin/dxvk.conf" <<'NV_LAUNCHDEMOS_D7VKCONF'
[TestWindow.exe]
# Boxster, Firetruck and Scorpion share this executable and NvDemo engine.
d3d9.maxFrameRate = 60
dxgi.maxFrameRate = 60

[GlassesViewer.exe]
# Wanda/Charisma uses GlassesViewer.exe and the same Direct3D7 NvDemo engine.
d3d9.maxFrameRate = 60
dxgi.maxFrameRate = 60
NV_LAUNCHDEMOS_D7VKCONF

    # The shared NvDemo engine uses Windows 8.3 short names for its UI files.
    # On a Linux filesystem those aliases do not exist unless we make them.
    local root ui char alias target src found
    root=$(cd "$bin/.." && pwd)
    ui=$root/UserInterface
    char=$root/Charisma

    if [ -d "$ui" ]; then
        ln -sfn UserInterface "$root/UserIn~1"

        create_ci_alias() {
            local dir=$1 link=$2 target=$3 found
            found=$(find "$dir" -maxdepth 1 -type f -iname "$target" -printf '%f\n' 2>/dev/null | head -1)
            [ -n "$found" ] || return 0
            ln -sfn "$found" "$dir/$link"
        }

        create_ci_alias "$ui" 'Hemisp~1.png' 'Hemisphere.PNG'
        create_ci_alias "$ui" 'Nvidia~1.png' 'NVidiaLogo.png'
        create_ci_alias "$ui" 'Render~1.png' 'RenderStyle.PNG'

        for alias in Detailed Examine Fly Light NoViewer Point Solid Walk Wireframe \
                     decimal digit0 digit1 digit2 digit3 digit4 digit5 digit6 digit7 digit8 digit9; do
            create_ci_alias "$ui" "$alias.png" "$alias.*"
        done
    fi

    # The publicly distributed Launch Demos archive is incomplete for Wanda:
    # GlassesViewer.exe references animation/model/audio filenames that are not
    # present in the archive. These compatibility links use the nearest payload
    # file validated on screen and are created only when the reference is absent.
    create_missing_link() {
        local dir=$1 link=$2 target=$3
        [ -d "$dir" ] || return 0
        [ -e "$dir/$link" ] && return 0
        [ -e "$dir/$target" ] || return 0
        ln -sfn "$target" "$dir/$link"
    }

    create_missing_link "$char" 'geek_girl.nab'             'lagirl_leg.nab'
    create_missing_link "$char" 'geek_girl_glasses.nmb'     'la_glasses.nmb'
    create_missing_link "$char" 'hippy_girl.nab'            'sport.nab'
    create_missing_link "$char" 'hippy_girl_glasses.nmb'    'sport_glasses.nmb'
    create_missing_link "$char" 'seenGlasses.nab'           'sport.nab'
    create_missing_link "$char" 'humm.nab'                  'sport.nab'

    create_missing_link "$char" 'geek_girl.wav'             'geek.wav'
    create_missing_link "$char" 'hippy_girl.wav'            'hippie.wav'
    create_missing_link "$char" 'seenGlasses.wav'           'seen-glasses.wav'
    create_missing_link "$char" 'humming.wav'               'idle_hum.wav'
}
first_launchdemos=$(find_exe TestWindow.exe | grep -F -i 'Nvidia Demos/Launch Demos/shared/TestWindow.exe' | head -1)
if [ -n "$first_launchdemos" ]; then
    if setup_launchdemos_runtime "$first_launchdemos"; then
        say "  Launch Demos D7VK runtime installed next to TestWindow.exe"
    else
        say "  FAILED: Launch Demos D7VK runtime files were not completed; run.sh boxster may not start"
        falliti=$((falliti+1))
    fi
fi

first_toysoldiers=$(find_exe ToySoldiersDX7.exe | head -1)
if [ -n "$first_toysoldiers" ]; then
    if setup_toysoldiers_runtime "$first_toysoldiers"; then
        say "  Toy Soldiers D7VK runtime installed next to ToySoldiersDX7.exe"
    else
        say "  FAILED: Toy Soldiers D7VK runtime files were not completed; run.sh toysoldiers may not start"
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

# Endless City is a Fermi-era D3D11 demo. The 64-bit payload uses the same
# patched DXVK modules as the D3D10-era demos, but it needs the 64-bit DXVK
# build. The vendor payload also imports nvcuda.dll; this project installs an
# honest no-CUDA-device stub rather than pretending to emulate CUDA compute.
NV_ENDLESS_CITY_DXVKCONF='dxgi.customVendorId = 10de
dxgi.customDeviceId = 06c0
dxgi.customDeviceDesc = "NVIDIA GeForce GTX 480"
dxvk.maxFrameRate = 0
dxgi.syncInterval = 0
d3d9.presentInterval = 0'

install_endlesscity_runtime() {
    local exe=$1 bin x64_dir
    [ -n "$exe" ] || return 1
    bin=$(dirname "$exe")
    shopt -s nocasematch
    case "$bin" in
        */'Endless City/bin') ;;
        *)
            shopt -u nocasematch
            echo "  ERROR: refusing to install Endless City runtime in $bin" >&2
            return 1
            ;;
    esac
    shopt -u nocasematch

    x64_dir=''
    if [ -d "$DIR/build-release/dxvk/x64" ]; then
        x64_dir="$DIR/build-release/dxvk/x64"
    elif [ -d "$DIR/build/dxvk/x64" ]; then
        x64_dir="$DIR/build/dxvk/x64"
    fi
    [ -n "$x64_dir" ] || {
        say "  ERROR: 64-bit DXVK is missing; run ./build.sh first"
        return 1
    }

    local dll
    for dll in dxgi.dll d3d11.dll d3d9.dll; do
        [ -f "$x64_dir/$dll" ] || {
            say "  ERROR: $x64_dir/$dll is missing; run ./build.sh first"
            return 1
        }
        cp -f "$x64_dir/$dll" "$bin/$dll" || return 1
    done

    local cuda_stub="$DIR/tools/nv_gf400_nvcuda_stub_x64.dll"
    [ -f "$cuda_stub" ] || {
        say "  ERROR: tools/nv_gf400_nvcuda_stub_x64.dll is missing; run ./build.sh first"
        return 1
    }
    cp -f "$cuda_stub" "$bin/nvcuda.dll" || return 1

    printf '%s\n' "$NV_ENDLESS_CITY_DXVKCONF" > "$bin/dxvk.conf" || return 1
    return 0
}

# Alien vs. Triangles is also a Fermi-era D3D11 demo, but its accepted product
# path starts through the native TessManLauncher. DXVK reads dxvk.conf from the
# child's working directory, which is `bin/`, not the product root.
NV_ALIEN_VS_TRIANGLES_DXVKCONF='dxgi.customVendorId = 10de
dxgi.customDeviceId = 06c0
dxgi.customDeviceDesc = "NVIDIA GeForce GTX 480"
dxvk.maxFrameRate = 0
dxgi.syncInterval = 0
d3d9.presentInterval = 0'

install_alienvstriangles_runtime() {
    local exe=$1 bin x64_dir
    [ -n "$exe" ] || return 1
    bin=$(dirname "$exe")
    shopt -s nocasematch
    case "$bin" in
        */'Alien vs. Triangles/bin') ;;
        *)
            shopt -u nocasematch
            echo "  ERROR: refusing to install Alien vs. Triangles runtime in $bin" >&2
            return 1
            ;;
    esac
    shopt -u nocasematch

    x64_dir=''
    if [ -d "$DIR/build-release/dxvk/x64" ]; then
        x64_dir="$DIR/build-release/dxvk/x64"
    elif [ -d "$DIR/build/dxvk/x64" ]; then
        x64_dir="$DIR/build/dxvk/x64"
    fi
    [ -n "$x64_dir" ] || {
        say "  ERROR: 64-bit DXVK is missing; run ./build.sh first"
        return 1
    }

    local dll
    for dll in dxgi.dll d3d11.dll; do
        [ -f "$x64_dir/$dll" ] || {
            say "  ERROR: $x64_dir/$dll is missing; run ./build.sh first"
            return 1
        }
        cp -f "$x64_dir/$dll" "$bin/$dll" || return 1
    done

    local cuda_stub="$DIR/tools/nv_gf400_nvcuda_stub_x64.dll"
    [ -f "$cuda_stub" ] || {
        say "  ERROR: tools/nv_gf400_nvcuda_stub_x64.dll is missing; run ./build.sh first"
        return 1
    }
    cp -f "$cuda_stub" "$bin/nvcuda.dll" || return 1

    printf '%s\n' "$NV_ALIEN_VS_TRIANGLES_DXVKCONF" > "$bin/dxvk.conf" || return 1

    # Accepted product display mode.
    #
    # TessMan stores display and rendered resolutions separately. The installer
    # supplies the validated 1280x720 pair when the user has not configured the
    # demo. Existing native settings are left untouched.
    local display_args="$bin/displayArgs.txt"
    if [ ! -f "$display_args" ]; then
        printf '1280 720\t// display resolution (width height)\n1280 720\t// rendered resolution (width height)\ntrue\t\t// is fullscreen (true|false)\nfalse\t\t// is vsynced (true|false)\n' >"$display_args" || return 1
    fi
    return 0
}

first_alienvstriangles=$(find_exe TessMan64.exe | grep -F -i 'Alien vs. Triangles/bin/TessMan64.exe' | head -1)
if [ -n "$first_alienvstriangles" ]; then
    if install_alienvstriangles_runtime "$first_alienvstriangles"; then
        say "  Alien vs. Triangles DXVK x64, GTX 480 dxvk.conf and nvcuda no-device stub installed"
    else
        say "  FAILED: Alien vs. Triangles runtime files were not completed; run.sh alienvstriangles will not start"
        falliti=$((falliti+1))
    fi
fi

NV_A_NEW_DAWN_DXVKCONF='dxgi.customVendorId = 10de
dxgi.customDeviceId = 1b80
dxgi.customDeviceDesc = "NVIDIA GeForce GTX 1080"
dxvk.maxFrameRate = 0
dxgi.syncInterval = 0
d3d9.presentInterval = 0'

install_anewdawn_runtime() {
    local launcher=$1 bin root x64_dir sibling
    [ -n "$launcher" ] || return 1
    bin=$(dirname "$launcher")
    root=$(dirname "$bin")
    shopt -s nocasematch
    case "$bin" in
        */'A New Dawn/bin') ;;
        *)
            shopt -u nocasematch
            echo "  ERROR: refusing to install A New Dawn runtime in $bin" >&2
            return 1
            ;;
    esac
    shopt -u nocasematch

    x64_dir=''
    if [ -d "$DIR/build-release/dxvk/x64" ]; then
        x64_dir="$DIR/build-release/dxvk/x64"
    elif [ -d "$DIR/build/dxvk/x64" ]; then
        x64_dir="$DIR/build/dxvk/x64"
    fi
    [ -n "$x64_dir" ] || {
        say "  ERROR: 64-bit DXVK is missing; run ./build.sh first"
        return 1
    }

    local cuda_stub="$DIR/tools/nv_gf400_nvcuda_stub_x64.dll"
    [ -f "$cuda_stub" ] || {
        say "  ERROR: tools/nv_gf400_nvcuda_stub_x64.dll is missing; run ./build.sh first"
        return 1
    }

    local nvapi_x32='' nvapi_x64=''
    if [ -f "$DIR/build-release/dxvk-nvapi/x32/nvapi.dll" ] &&
       [ -f "$DIR/build-release/dxvk-nvapi/x64/nvapi64.dll" ]; then
        nvapi_x32="$DIR/build-release/dxvk-nvapi/x32/nvapi.dll"
        nvapi_x64="$DIR/build-release/dxvk-nvapi/x64/nvapi64.dll"
    elif [ -f "$DIR/build/dxvk-nvapi/x32/nvapi.dll" ] &&
         [ -f "$DIR/build/dxvk-nvapi/x64/nvapi64.dll" ]; then
        nvapi_x32="$DIR/build/dxvk-nvapi/x32/nvapi.dll"
        nvapi_x64="$DIR/build/dxvk-nvapi/x64/nvapi64.dll"
    fi
    [ -n "$nvapi_x32" ] && [ -n "$nvapi_x64" ] || {
        say "  ERROR: DXVK-NVAPI runtime files are missing; run ./build.sh first"
        return 1
    }

    sibling=''
    [ -d "$root/bin64" ] && sibling="$root/bin64"

    local -a runtime_dirs=("$bin")
    [ -n "$sibling" ] && runtime_dirs+=("$sibling")
    local dir
    for dir in "${runtime_dirs[@]}"; do
        local dll
        for dll in dxgi.dll d3d11.dll; do
            [ -f "$x64_dir/$dll" ] || {
                say "  ERROR: $x64_dir/$dll is missing; run ./build.sh first"
                return 1
            }
            cp -f "$x64_dir/$dll" "$dir/$dll" || return 1
        done
        cp -f "$cuda_stub" "$dir/nvcuda.dll" || return 1
        cp -f "$nvapi_x32" "$dir/nvapi.dll" || return 1
        cp -f "$nvapi_x64" "$dir/nvapi64.dll" || return 1
        printf '%s\n' "$NV_A_NEW_DAWN_DXVKCONF" > "$dir/dxvk.conf" || return 1
    done

    # A New Dawn's native launcher enumerates the modes exposed by DXVK and
    # writes its own compatible `settings/displayArgs.txt` on first run. Do not
    # synthesize a displayArgs file here: a fixed mode/refresh pair can disagree
    # with the detected desktop mode and produces an avoidable native warning.
    return 0
}

first_anewdawn=$(find_exe DemoLauncher.exe | grep -F -i 'A New Dawn/bin/DemoLauncher.exe' | head -1)
if [ -n "$first_anewdawn" ]; then
    if install_anewdawn_runtime "$first_anewdawn"; then
        say "  A New Dawn DXVK x64, DXVK-NVAPI x32/x64, GTX 1080 dxvk.conf and nvcuda no-device stub installed"
    else
        say "  FAILED: A New Dawn runtime files were not completed; run.sh anewdawn will not start"
        falliti=$((falliti+1))
    fi
fi

# FaceWorks keeps both native launchers and direct x64 payload in the same
# directory. The demo itself is accepted as HumanHead64.exe. The native config
# program is x86 and can still run in the same directory because Wine falls back
# to its builtin D3D modules for that x86 launcher. The installed runtime here
# is therefore x64 DXVK/NVAPI x64 plus an x86 NVAPI helper.
NV_FACEWORKS_DXVKCONF='dxgi.customVendorId = 10de
dxgi.customDeviceId = 1005
dxgi.customDeviceDesc = "NVIDIA GeForce GTX Titan"
dxvk.maxFrameRate = 0
dxgi.syncInterval = 0
d3d9.presentInterval = 0'

install_faceworks_runtime() {
    local exe=$1 bin x64_dir x32_dir
    [ -n "$exe" ] || return 1
    bin=$(dirname "$exe")
    shopt -s nocasematch
    case "$bin" in
        */'FaceWorks/bin') ;;
        *)
            shopt -u nocasematch
            echo "  ERROR: refusing to install FaceWorks runtime in $bin" >&2
            return 1
            ;;
    esac
    shopt -u nocasematch

    x64_dir=''
    if [ -d "$DIR/build-release/dxvk/x64" ]; then
        x64_dir="$DIR/build-release/dxvk/x64"
    elif [ -d "$DIR/build/dxvk/x64" ]; then
        x64_dir="$DIR/build/dxvk/x64"
    fi
    [ -n "$x64_dir" ] || {
        say "  ERROR: 64-bit DXVK is missing; run ./build.sh first"
        return 1
    }

    x32_dir=''
    if [ -d "$DIR/build-release/dxvk-nvapi/x32" ] && [ -d "$DIR/build-release/dxvk-nvapi/x64" ]; then
        x32_dir="$DIR/build-release/dxvk-nvapi/x32"
    elif [ -d "$DIR/build/dxvk-nvapi/x32" ] && [ -d "$DIR/build/dxvk-nvapi/x64" ]; then
        x32_dir="$DIR/build/dxvk-nvapi/x32"
    fi
    [ -n "$x32_dir" ] || {
        say "  ERROR: patched DXVK-NVAPI runtime is missing; run ./build.sh first"
        return 1
    }

    local cuda_stub="$DIR/tools/nv_gf400_nvcuda_stub_x64.dll"
    [ -f "$cuda_stub" ] || {
        say "  ERROR: tools/nv_gf400_nvcuda_stub_x64.dll is missing; run ./build.sh first"
        return 1
    }

    local dll
    for dll in d3d11.dll dxgi.dll; do
        [ -f "$x64_dir/$dll" ] || {
            say "  ERROR: $x64_dir/$dll is missing; run ./build.sh first"
            return 1
        }
        cp -f "$x64_dir/$dll" "$bin/$dll" || return 1
    done

    cp -f "$x32_dir/nvapi.dll" "$bin/nvapi.dll" || return 1
    cp -f "$x32_dir/../x64/nvapi64.dll" "$bin/nvapi64.dll" || return 1
    cp -f "$cuda_stub" "$bin/nvcuda.dll" || return 1
    printf '%s\n' "$NV_FACEWORKS_DXVKCONF" > "$bin/dxvk.conf" || return 1
    return 0
}

first_faceworks=$(find_exe HumanHead64.exe | grep -F -i 'FaceWorks/bin/HumanHead64.exe' | head -1)
if [ -n "$first_faceworks" ]; then
    if install_faceworks_runtime "$first_faceworks"; then
        say "  FaceWorks DXVK x64, DXVK-NVAPI x32/x64, GTX Titan dxvk.conf and nvcuda no-device stub installed"
    else
        say "  FAILED: FaceWorks runtime files were not completed; run.sh faceworks will not start"
        falliti=$((falliti+1))
    fi
fi

# Apollo 11 is the Maxwell/UE4 VXGI GameWorks demo. The payload itself is 32-bit,
# so the runtime goes only beside Lunar-Win32-Shipping.exe. The Wine loader
# feature WINE_NV_APPDIR_SYSTEM_SEARCH lets the demo's absolute request for
# C:\windows\system32\nvapi.dll resolve to this same directory without putting
# NVAPI into the Wine system directories.
NV_APOLLO_11_DXVKCONF='dxgi.customVendorId = 10de
dxgi.customDeviceId = 11c2
dxgi.customDeviceDesc = "NVIDIA GeForce GTX 980"
dxvk.maxFrameRate = 0
dxgi.syncInterval = 0
d3d9.presentInterval = 0'

install_apollo11_runtime() {
    local exe=$1 bin x32_dir
    [ -n "$exe" ] || return 1
    bin=$(dirname "$exe")
    shopt -s nocasematch
    case "$bin" in
        */'Apollo 11/Lunar/Binaries/Win32') ;;
        *)
            shopt -u nocasematch
            echo "  ERROR: refusing to install Apollo 11 runtime in $bin" >&2
            return 1
            ;;
    esac
    shopt -u nocasematch

    x32_dir=''
    if [ -d "$DIR/build-release/dxvk/x32" ]; then
        x32_dir="$DIR/build-release/dxvk/x32"
    elif [ -d "$DIR/build/dxvk/x32" ]; then
        x32_dir="$DIR/build/dxvk/x32"
    fi
    [ -n "$x32_dir" ] || {
        say "  ERROR: 32-bit DXVK is missing; run ./build.sh first"
        return 1
    }

    local nvapi=''
    if [ -f "$DIR/build-release/dxvk-nvapi/x32/nvapi.dll" ]; then
        nvapi="$DIR/build-release/dxvk-nvapi/x32/nvapi.dll"
    elif [ -f "$DIR/build/dxvk-nvapi/x32/nvapi.dll" ]; then
        nvapi="$DIR/build/dxvk-nvapi/x32/nvapi.dll"
    fi
    [ -n "$nvapi" ] || {
        say "  ERROR: patched DXVK-NVAPI x32 runtime is missing; run ./build.sh first"
        return 1
    }

    local cuda_stub="$DIR/tools/nv_gf400_nvcuda_stub_x86.dll"
    [ -f "$cuda_stub" ] || {
        say "  ERROR: tools/nv_gf400_nvcuda_stub_x86.dll is missing; run ./build.sh first"
        return 1
    }

    local dll
    for dll in d3d9.dll d3d11.dll dxgi.dll; do
        [ -f "$x32_dir/$dll" ] || {
            say "  ERROR: $x32_dir/$dll is missing; run ./build.sh first"
            return 1
        }
        cp -f "$x32_dir/$dll" "$bin/$dll" || return 1
    done
    cp -f "$nvapi" "$bin/nvapi.dll" || return 1
    cp -f "$cuda_stub" "$bin/nvcuda.dll" || return 1
    printf '%s\n' "$NV_APOLLO_11_DXVKCONF" > "$bin/dxvk.conf" || return 1
    return 0
}

first_apollo11=$(find_exe Lunar-Win32-Shipping.exe | grep -F -i 'Apollo 11/Lunar/Binaries/Win32/Lunar-Win32-Shipping.exe' | head -1)
if [ -n "$first_apollo11" ]; then
    if install_apollo11_runtime "$first_apollo11"; then
        say "  Apollo 11 DXVK x86, patched DXVK-NVAPI x86, GTX 980 dxvk.conf and nvcuda no-device stub installed"
    else
        say "  FAILED: Apollo 11 runtime files were not completed; run.sh apollo11 will not start"
        falliti=$((falliti+1))
    fi
fi

# Stone Giant installs itself at the top-level Program Files (x86) path. The
# accepted product layout keeps it beside the other techdemos. The move is only
# performed when the installer wrote the native path and no moved copy exists.
NV_STONE_GIANT_DXVKCONF='dxgi.customVendorId = 10de
dxgi.customDeviceId = 06c0
dxgi.customDeviceDesc = "NVIDIA GeForce GTX 480"
dxvk.maxFrameRate = 0
dxgi.syncInterval = 0
d3d9.presentInterval = 0'

NV_STONE_GIANT_PHYSX_NAME='PhysX_9.10.0129_SystemSoftware.exe'
NV_STONE_GIANT_PHYSX_SHA256='057c7bdb7a15dc7e8fb9ef5c8029dec15dd3719d234988e6e4528c3f04fbc33a'
NV_STONE_GIANT_PHYSX_SIZE='34135392'

# Windows paths are case-insensitive, but the prefix is a Linux tree. Stone
# Giant's Inno payload is installed under the top-level Program Files (x86)
# path, and the product layout puts it under an already existing
# "Nvidia Corporation" root.  That root can be seen with several spellings,
# depending on which installer created it first.  Do not hard-code one Linux
# spelling when moving or checking the runtime: find the existing tree.
stonegiant_windows_path() {
    local path=$1 relative
    case "$path" in
        "$PREFIX/drive_c/"*)
            relative=${path#"$PREFIX/drive_c"}
            relative=${relative//\//\\}
            printf 'C:%s\n' "$relative"
            ;;
        *)
            local name=${path##*/}
            printf 'C:\\Program Files (x86)\\%s\n' "$name"
            ;;
    esac
}

stonegiant_nvidia_demos_roots() {
    local program_files="$PREFIX/drive_c/Program Files (x86)" root
    {
        nv_demo_root_candidates "$PREFIX" | grep -F -- "$program_files/" 2>/dev/null
        find "$program_files" -maxdepth 2 -type d \
            -ipath '*/nvidia corporation/*demos*' 2>/dev/null
    } | sort -u | while IFS= read -r root; do
        [ -d "$root" ] && printf '%s\n' "$root"
    done
}

stonegiant_existing_accepted_path() {
    local program_files="$PREFIX/drive_c/Program Files (x86)" root

    while IFS= read -r root; do
        if [ -d "$root/Stone Giant" ]; then
            printf '%s\n' "$root/Stone Giant"
            return 0
        fi
    done < <(stonegiant_nvidia_demos_roots)

    find "$program_files" -maxdepth 3 -type d -iname 'Stone Giant' \
        -ipath '*/nvidia corporation/*' 2>/dev/null | sort | head -1
}

stonegiant_target_accepted_path() {
    local program_files="$PREFIX/drive_c/Program Files (x86)" existing root corp

    existing=$(stonegiant_existing_accepted_path)
    if [ -n "$existing" ]; then
        printf '%s\n' "$existing"
        return 0
    fi

    while IFS= read -r root; do
        printf '%s/Stone Giant\n' "$root"
        return 0
    done < <(stonegiant_nvidia_demos_roots)

    corp=$(find "$program_files" -maxdepth 1 -type d -iname 'nvidia corporation' \
        2>/dev/null | sort | head -1)
    if [ -n "$corp" ]; then
        printf '%s/Nvidia Demos/Stone Giant\n' "$corp"
        return 0
    fi

    printf '%s/Nvidia Corporation/Nvidia Demos/Stone Giant\n' "$program_files"
}

stonegiant_physx_installed() {
    local program_files="$PREFIX/drive_c/Program Files (x86)" corp_root root

    while IFS= read -r corp_root; do
        root="$corp_root/PhysX"
        if [ -f "$root/Common/PhysXLoader.dll" ] &&
           [ -f "$root/Engine/v2.8.3/PhysXCore.dll" ]; then
            return 0
        fi
    done < <(find "$program_files" -maxdepth 1 -type d -iname 'nvidia corporation' \
        2>/dev/null | sort)

    return 1
}

# The Inno installer normally launches its bundled PhysX package through a
# ShellExecuteEx helper. That helper failed on Wine, while the Stone Giant game
# payload itself was installed. This fallback re-launches the exact known
# package bundled in the accepted payload interactively, with no silent switch,
# no response file and no simulated clicks.
stonegiant_physx_fallback() {
    local root=$1 sidecar=$1/install/$NV_STONE_GIANT_PHYSX_NAME h s

    if [ -z "$root" ]; then
        say "  ERROR: Stone Giant PhysX fallback received no installation root"
        return 1
    fi

    if stonegiant_physx_installed; then
        return 0
    fi

    if [ ! -f "$sidecar" ]; then
        say "  ERROR: Stone Giant's bundled NVIDIA PhysX installer is missing; run.sh stonegiant may fail to start"
        return 1
    fi

    h=$(sha256_of "$sidecar")
    s=$(stat -c '%s' "$sidecar" 2>/dev/null || stat -f '%z' "$sidecar" 2>/dev/null)
    if [ "$h" != "$NV_STONE_GIANT_PHYSX_SHA256" ] ||
       [ "$s" != "$NV_STONE_GIANT_PHYSX_SIZE" ]; then
        say "  ERROR: Stone Giant's bundled PhysX installer has an unexpected hash or size; not launching it"
        return 1
    fi

    say "  Stone Giant: PhysX runtime is missing; launching the bundled NVIDIA PhysX installer interactively"
    say "               follow the NVIDIA prompts. This fallback does not use silent flags or synthetic clicks."
    if ! ( cd "$root/install" && "$WINE" "$NV_STONE_GIANT_PHYSX_NAME" ); then
        say "  WARNING: the bundled PhysX installer exited with an error"
    fi

    if stonegiant_physx_installed; then
        say "  Stone Giant: PhysX runtime installed"
        return 0
    fi

    say "  FAILED: PhysX runtime is still missing after the bundled installer"
    return 1
}

stonegiant_move_if_needed() {
    local program_files="$PREFIX/drive_c/Program Files (x86)"
    local native="$program_files/Stone Giant"
    local accepted win_native win_accepted

    accepted=$(stonegiant_target_accepted_path)
    win_native=$(stonegiant_windows_path "$native")
    win_accepted=$(stonegiant_windows_path "$accepted")

    if [ -d "$native/exe" ] && [ ! -d "$accepted/exe" ]; then
        if [ -d "$accepted" ]; then
            if ! rmdir "$accepted" 2>/dev/null; then
                say "  ERROR: Stone Giant target exists but has no payload: $accepted"
                say "         refusing to create a nested duplicate"
                return 1
            fi
        fi
        mkdir -p "$(dirname "$accepted")" || return 1
        mv "$native" "$accepted" || return 1
        say "  Stone Giant: moved $win_native to $win_accepted"

        # Keep the Inno uninstall registry pointing at the product path.
        "$WINE" reg add 'HKLM\Software\Microsoft\Windows\CurrentVersion\Uninstall\Stone Giant_is1' /v 'Inno Setup: App Path' /d "$win_accepted" /f >/dev/null 2>&1
        "$WINE" reg add 'HKLM\Software\Microsoft\Windows\CurrentVersion\Uninstall\Stone Giant_is1' /v 'InstallLocation' /d "$win_accepted\\" /f >/dev/null 2>&1
        "$WINE" reg add 'HKLM\Software\Microsoft\Windows\CurrentVersion\Uninstall\Stone Giant_is1' /v 'UninstallString' /d "\\"$win_accepted\\unins000.exe\\"" /f >/dev/null 2>&1
        "$WINE" reg add 'HKLM\Software\Microsoft\Windows\CurrentVersion\Uninstall\Stone Giant_is1' /v 'QuietUninstallString' /d "\\"$win_accepted\\unins000.exe\\" /SILENT" /f >/dev/null 2>&1
    fi
}

install_stonegiant_runtime() {
    local exe=$1 bin root x32_dir
    [ -n "$exe" ] || return 1
    bin=$(dirname "$exe")
    root=$(dirname "$bin")
    shopt -s nocasematch
    case "$bin" in
        */'Stone Giant/exe') ;;
        *)
            shopt -u nocasematch
            echo "  ERROR: refusing to install Stone Giant runtime in $bin" >&2
            return 1
            ;;
    esac
    shopt -u nocasematch

    x32_dir=''
    if [ -d "$DIR/build-release/dxvk/x32" ]; then
        x32_dir="$DIR/build-release/dxvk/x32"
    elif [ -d "$DIR/build/dxvk/x32" ]; then
        x32_dir="$DIR/build/dxvk/x32"
    fi
    [ -n "$x32_dir" ] || {
        say "  ERROR: 32-bit DXVK is missing; run ./build.sh first"
        return 1
    }

    local dll
    for dll in dxgi.dll d3d11.dll d3d9.dll; do
        [ -f "$x32_dir/$dll" ] || {
            say "  ERROR: $x32_dir/$dll is missing; run ./build.sh first"
            return 1
        }
        cp -f "$x32_dir/$dll" "$bin/$dll" || return 1
    done

    local cuda_stub="$DIR/tools/nv_gf400_nvcuda_stub_x86.dll"
    [ -f "$cuda_stub" ] || {
        say "  ERROR: tools/nv_gf400_nvcuda_stub_x86.dll is missing; run ./build.sh first"
        return 1
    }
    cp -f "$cuda_stub" "$bin/nvcuda.dll" || return 1

    # DXVK reads `$PWD/dxvk.conf`. Stone Giant must run from its product root to
    # find `-bundle-dir bundle`, so the configuration lives in the root, not in
    # the exe directory where the DLLs live.
    printf '%s\n' "$NV_STONE_GIANT_DXVKCONF" > "$root/dxvk.conf" || return 1
    rm -f "$bin/dxvk.conf"

    # The vanilla Stone Giant path is now the native launcher, so there is no
    # direct payload profile that restores a previous enhanced-settings backup.
    # Remove a stale `.nvargsorig` created by older toolchain versions.
    rm -f "$root/bundle/settings.ini.nvargsorig"
    return 0
}

first_endlesscity=$(find_exe EndlessCity64.exe | grep -F -i 'Endless City/bin/EndlessCity64.exe' | head -1)
if [ -n "$first_endlesscity" ]; then
    if install_endlesscity_runtime "$first_endlesscity"; then
        say "  Endless City DXVK x64, GTX 480 dxvk.conf and nvcuda no-device stub installed"
    else
        say "  FAILED: Endless City runtime files were not completed; run.sh endlesscity will not start"
        falliti=$((falliti+1))
    fi
fi

if ! stonegiant_move_if_needed; then
    say "  FAILED: Stone Giant could not be moved to the product demo directory"
    falliti=$((falliti+1))
fi
stonegiant_accepted=$(stonegiant_target_accepted_path)
first_stonegiant=''
if [ -f "$stonegiant_accepted/exe/stone_giant.exe" ]; then
    first_stonegiant="$stonegiant_accepted/exe/stone_giant.exe"
else
    first_stonegiant=$(find_exe stone_giant.exe | grep -F -i 'Stone Giant/exe/stone_giant.exe' | head -1)
fi
if [ -n "$first_stonegiant" ]; then
    stonegiant_root=$(dirname "$(dirname "$first_stonegiant")")
    if install_stonegiant_runtime "$first_stonegiant"; then
        say "  Stone Giant DXVK x32, GTX 480 dxvk.conf and nvcuda no-device stub installed"
    else
        say "  FAILED: Stone Giant runtime files were not completed; run.sh stonegiant will not start"
        falliti=$((falliti+1))
    fi
    if ! stonegiant_physx_fallback "$stonegiant_root"; then
        say "  FAILED: Stone Giant PhysX runtime is incomplete"
        falliti=$((falliti+1))
    fi
fi

echo
say "where each demo lives now"
report
say "to run one: ./run.sh          (menu)     or     ./run.sh nalu"
