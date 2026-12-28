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
Blue Hour currently supports 58 techdemos. All demos run faithfully with their original graphics, for some demos (marked with a ⭐) we were also able to provide an "Enhanced" version with features such as widescreen, native resolution, unlocked framerates, antialiasing and anisotropic filtering; these features are fully optional.

### Riva TNT/TNT2 series (~1998)
* Zoom
* Ring
* Bee
* Bike
* Principles of 3D ⭐
* Hand Sculpture
* Duck Pond
* Stone Storm

### GeForce 256 series (~1999)
* Bubble ⭐
* Grass ⭐
* Crystal Ball ⭐
* Boxster
* Firetruck
* Scorpion
* Wanda

### GeForce 2 series (~2000)
* Lightning ⭐
* Grove (both the original and the "Tree9" version) ⭐
* Cave
* Small Pond ⭐
* Gothic Chapel
* Creature ⭐
* Toy Soldiers ⭐
* Principles of Shading ⭐

### GeForce 3 series (~2001)
* Zoltar the Magnificent ⭐
* Chameleon (Original DX+GL version and "Multiskin" GL version) ⭐
* Inferno ⭐
* Hair
* Bumpy Shiny Patch
* Blobby Dino

### GeForce 4 MX series (~2002)
* Bugs ⭐
* Twister ⭐
* Chameleon (NV17 version)

### GeForce 4 Ti series (~2002)
* Grace ⭐
* Wolfman ⭐
* Squid ⭐
* Tidepool ⭐

### GeForce FX series (~2003)
* Dusk, Dusk Ultra ⭐
* Dawn, Dawn Ultra ⭐
* Blobby Dancer ⭐
* Last Chance Gas Station
* Time Machine ⭐
* Vulcan God of Fire ⭐
* Ogre ⭐

### GeForce 6 series (~2004)
* Clear Sailing ⭐
* Nalu ⭐
* Timbury

### GeForce 7 series (~2005)
* GeoForms ⭐
* Luna ⭐
* Mad Mod Mike ⭐

### GeForce 8 series (~2006)
* Adrianne
* Froggy, Froggy Lite
* Box of Smoke ⭐
* Cascades
* Human Head

### GeForce GTX 200 series (~2008)
* Medusa

### GeForce GTX 400 series (~2010)
* Endless City
* Stone Giant ⭐
* Alien vs. Triangles

### GeForce GTX 600 series (~2012)
* A New Dawn

### GeForce GTX Titan (~2013)
* FaceWorks Human Face (Digital Ira)

### GeForce GTX 900 series (~2014)
* Apollo 11 ⭐

## Unsupported demos

### GeForce 3 series (~2001)
* ChameleonMark: it's just another version of Chameleon GL with scripts that measure the framerate, no reason to add it

### GeForce GTX 400 series (~2010)
* Supersonic Sled: CUDA, PhysX, CuFFT
* Design Garage: CUDA, OptiX, SceneiX, doesn't run on modern hardware

### Others
* All third party demos: X-Isle, Isle of Morg, Dagoth Moor, etc.. These demos have nothing to do with Nvidia, they just happened to target Nvidia GPUs of their era, and some of them are so broken that they don't even run on an original GeForce 2. Support may be added in future versions of Blue Hour but it's unlikely
* All demos that require CUDA or anything based on it like PhysX. Unfortunately there is no good portable emulator for CUDA yet

## How it works
Nvidia techdemos from this era made use of then-new hardware features that were exposed to applications through proprietary OpenGL extensions and non-standard DirectX APIs. These non-standard features were implemented in the drivers of the time, but were later removed as they were obsolete or equivalents became standard; as a result, these demos don't work correctly, if at all, on modern hardware.

This project is not a complete reverse engineering of these demos, instead we give the original code everything it needs to run properly on modern hardware. What this project does is implement patches for Wine, Mesa Zink, DXVK and D7VK to implement the necessary proprietary features using modern Vulkan APIs; this way, our beloved vintage techdemos can work on any modern PC.

For some demos, some patching was needed as well to make them work on modern CPUs.

The main focus while developing the project was always trying to replicate __original hardware behavior__, and not just getting the demos to run: whenever an issue emerged, instead of looking for cheap workarounds or hiding them like other projects do, we developed small PoC programs to compare the behavior or modern hardware to the original hardware and try to mimic it to the best of our abilities. For a handful of demos where doing this would have hurt performance or compatibility, app-specific or shader-specific tweaks are applied, but the __original demo code is never altered__ by Blue Hourin any way, and their rendering is always faithful to the original hardware.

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
