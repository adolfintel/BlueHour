# Quick start

This is the shortest path to build the project, install the old NVIDIA tech demos
into the bundled Wine prefix, and launch them from the GUI.

## 1. Build

```sh
./build.sh --release
```

This clones the pinned upstream trees, applies the needed patches, builds Mesa, Wine
and the 32-bit DXVK DLLs, installs them into `./build-release`, and builds the small
Windows helper `tools/nv_display_args.exe`.

The build needs a lot of disk space and CPU time.

### Packages needed to build

On Arch Linux, install these build packages:

```sh
sudo pacman -S --needed \
  git meson ninja pkgconf python3 bison flex gcc make autoconf patch \
  llvm vulkan-headers vulkan-icd-loader \
  fontconfig freetype2 gnutls libpng lcms2 ncurses \
  libx11 libxcursor libxext libxi libxrandr libxrender libxxf86vm \
  mingw-w64-gcc nasm 7zip
```

On Debian or Ubuntu, the equivalent package names are roughly:

```sh
sudo apt install git meson ninja-build pkg-config python3 bison flex build-essential \
  autoconf patch llvm vulkan-headers libvulkan-dev \
  libfontconfig1-dev libfreetype6-dev libgnutls28-dev libpng-dev liblcms2-dev libncurses-dev \
  libx11-dev libxcursor-dev libxext-dev libxi-dev libxrandr-dev libxrender-dev libxxf86vm-dev \
  gcc-mingw-w64-i686 nasm 7zip
```

If your distribution splits development packages differently, install the normal
build dependencies for Mesa, Wine, MinGW i686 and NASM.

### Packages needed to run

The project runs with the Mesa and Wine built in this repository. It does not need
the system Wine or system Mesa.

For a normal desktop installation, you only need:

* a working Wine installation
* `zenity`
* a GPU recent enough to support Vulkan

A normal Wine installation brings the libraries needed to run this project. Installing
Wine is the simplest way to be sure that your desktop has the required graphics and
audio libraries.

## 2. Install the demos

Download the old NVIDIA tech demo installers from here:

```text
https://archive.org/download/old_amd_nvidia_tech_demos/NVIDIA/
```

Put the installer `.exe` files in a folder. The normal project folder is:

```sh
./techdemo_installers
```

Then run:

```sh
./install_demos.sh
```

If `./techdemo_installers` exists, the installer uses it. If it does not exist, a
folder picker opens and you can select the folder that contains the installers.

The installer:

* creates the Wine prefix if needed;
* scans for installers this project recognizes;
* launches one supported installer after another;
* shows a progress bar with the current demo name.

Each installer is interactive. Click Next, Install and Finish when the installer asks.
Leave the normal default directory unless you know why to change it.

After installation, verify what was found:

```sh
./install_demos.sh --list
./install_demos.sh --verify
```

Useful command-line install options:

```sh
./install_demos.sh --only nalu
./install_demos.sh --installers /path/to/installer/folder
./install_demos.sh --prefix /path/to/new/wineprefix
```

## 3. Run the demos

Start the graphical launcher:

```sh
./run_gui.sh
```

It lists only the demos already installed in the current Wine prefix. Select a row to
start it. When the demo exits, the launcher returns to the menu.

If you do not have `zenity`, or if you prefer the terminal:

```sh
./run.sh
./run.sh nalu
./run.sh nalu-enhanced
```

## 4. Supported demos

The base key runs the original demo. If an `enhanced` key exists, it uses the accepted
modern variant for that demo. If a `config` key exists, it starts the original
configuration program for that demo.

### GeForce FX demos

* Blobby Dancer: `blobby`, `blobby-enhanced`
* Ogre: `ogre`, `ogre-enhanced`
* Time Machine: `truck`, `truck-enhanced`
* Dawn: `dawn`, `dawn-enhanced`
* Dawn Ultra: `dawnultra`, `dawnultra-enhanced`
* Toys: `toys`, `toys-enhanced`
* Vulcan: `vulcan`, `vulcan-enhanced`
* Dusk: `dusk`
* Dusk Ultra: `duskultra`, `duskultra-enhanced`
* Last Chance Gas: `gas`

### GeForce 6 series demos

* Nalu: `nalu`, `nalu-enhanced`
* Clear Sailing: `cs`, `cs-enhanced`
* Timbury: `timbury`

### GeForce 7 series demos

* Luna: `luna`, `luna-enhanced`
* Mad Mod Mike: `mike`, `mike-enhanced`
* GeoForms: `geoforms`, `geoforms-config`

### GeForce 8 series demos

* Adrianne: `adrianne`, `adrianne-config`
* Froggy: `froggy`, `froggy-config`
* Froggy Lite: `froggylite`, `froggylite-config`
* Cascades: `cascades`, `cascades-config`
* Box of Smoke: `smoke`, `smoke-enhanced`
* Human Head: `humanhead`, `humanhead-config`

## 5. Package the finished product

If you want to give another user a finished copy that is already built and already has
the demos installed, create a tar containing only these paths:

* `build-release/`
* `wineprefix/`
* `tools/`
* `confs/`
* `run.sh`
* `run_gui.sh`

Do not include the upstream source directories, the patch series, the installer files,
or the intermediate build work directories such as `build-release/work-mesa`,
`build-release/work-wine`, and `build-release/work-dxvk`.
