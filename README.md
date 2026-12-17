![Banner](.github/banner.png)

# Blue Hour - Techdemo Restoration Project
This project aims to bring **Vintage Nvidia Techdemos** to modern hardware, with a focus on correctness and future-proofing.

[![Showcase Video](.github/showcase_thumb.jpg)](https://downloads.fdossena.com/Projects/BlueHour/bluehour_showcase_1080_20261215.mp4)

## Download
**Blue Hour is currently only available for Linux.**

Here's a prebuilt binary package that should work on almost all distros: [Download](https://downloads.fdossena.com/geth.php?r=dusk-bin)

**Requirements:**
* A modern Linux distro (binaries are built on Debian 13)
* A GPU with Vulkan support and drivers
* Wine
* Zenity

If you prefer, you can also [build it yourself](docs/quickstart.md).

## Currently supported demos
Blue Hour currently supports 32 techdemos. All demos run faithfully with their original graphics, for some demos (marked with a ⭐) we were also able to provide an "Enhanced" version with features such as widescreen, native resolution, unlocked framerates, antialiasing and anisotropic filtering; these features are fully optional.

### GeForce 3 era (~2001)
* Zoltar the Magnificent ⭐
* Chameleon (DirectX and OpenGL versions) ⭐
* Inferno ⭐
* Hair
* Bumpy Shiny Patch
* Blobby Dino

### GeForce 4 MX era (~2002)
* Bugs ⭐
* Twister ⭐
* Chameleon (NV17 version)

### GeForce 4 Ti era (~2002)
* Grace ⭐
* Wolfman ⭐
* Squid ⭐
* Tidepool ⭐

### GeForce FX era (~2003)
* Dusk, Dusk Ultra ⭐
* Dawn, Dawn Ultra ⭐
* Blobby Dancer ⭐
* Last Chance Gas Station
* Time Machine ⭐
* Vulcan God of Fire ⭐
* Ogre ⭐

### GeForce 6 era (~2004)
* Clear Sailing ⭐
* Nalu ⭐
* Timbury

### GeForce 7 era (~2005)
* GeoForms ⭐
* Luna ⭐
* Mad Mod Mike ⭐

### GeForce 8 era (~2006)
* Adrianne
* Froggy, Froggy Lite
* Box of Smoke ⭐
* Cascades
* Human Head

### GeForce GTX 200 era (~2008)
* Medusa

More demos will be added in the upcoming weeks.

## How it works
Nvidia techdemos from this era made use of then-new hardware features that were exposed to applications through proprietary OpenGL extensions and non-standard DirectX APIs. These non-standard features were implemented in the drivers of the time, but were later removed as they were obsolete or equivalents became standard; as a result, these demos don't work correctly, if at all, on modern hardware.

This project is not a complete reverse engineering of these demos, instead we give the original code everything it needs to run properly on modern hardware. What this project does is implement patches for Wine, Mesa Zink, and DXVK to implement the necessary proprietary features using modern Vulkan APIs; this way, our beloved vintage techdemos can work on any modern PC.

For some demos, some patching was needed as well to make them work on modern CPUs.

The original demo code is never modified by Blue Hour: patches and other demo-specific tweaks, when needed, are always applied in memory or by our driver instead.

This project was developed entirely by me and a local instance of Qwen 3.8 Flash Next, using [period-correct hardware](.github/orpheus.jpg) for reference. To say that I'm impressed by this local LLM would be the understatement of the century.

## License
Copyright (C) 2026 Federico Dossena

This program is free software: you can redistribute it and/or modify
it under the terms of the GNU General Public License as published by
the Free Software Foundation, either version 3 of the License, or
(at your option) any later version.

This program is distributed in the hope that it will be useful,
but WITHOUT ANY WARRANTY; without even the implied warranty of
MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
GNU General Public License for more details.

You should have received a copy of the GNU General Public License
along with this program.  If not, see <http://www.gnu.org/licenses/>.
