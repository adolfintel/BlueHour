# DXVK patch series

This directory holds the local DXVK changes used by the legacy GeForce 8 demos
that run through Direct3D 10/11, currently Cascades.

Applied as a plain `git apply` series from the DXVK top-level source directory:

```sh
git apply patches/dxvk/0001-nv-legacy-features.patch
```

The patch touches DXVK itself and also files inside its `subprojects/dxbc-spirv`
subproject. It is written with top-level paths, so the subproject part can be
applied after `git submodule update --init` or the Meson wrap download.

## Pinned source versions

The series was proven against:

```text
DXVK commit:       6e25a5e7af5a05e5729e7abc5bf1184df9242e2a
dxbc-spirv commit: 43d274a81abd3196725b2e6f9d0e9145f7e6d4d3
```

Those exact commit hashes are the ones used to generate the current patch.
`build.sh` clones/uses that base and applies the series before building the
32-bit DXVK DLLs needed by Cascades.

## Files

```text
0001-nv-legacy-features.patch  the DXVK features needed by Cascades
```

There is no separate diagnostics series for DXVK at the moment. Temporary
Cascades logging was removed before committing this patch.

## What the patch does

### 1. D3D11 transform-feedback shader key

`D3D11Device::ComputeShaderKey` has an upstream hashing bug: the transform
feedback hasher is finalized and then `getDigest()` is called on the already
reset hasher. In the local series this becomes:

```cpp
auto xfbHash = xfbHasher.finalize();
```

Without this fix, two D3D10 geometry shaders with stream output can collapse
onto the same shader key even though their output stride vectors differ. That
breaks Cascades's procedural rock and water passes.

### 2. Negative base `pow` and DXBC `log`

Cascades uses shaders like:

```hlsl
pow(moss_str, 3.0)
pow(ray_dir.y, 2.0)
```

where the base can be negative. In HLSL/DXBC `pow()` with a negative base is
undefined. D3DCompiler lowers it to:

```hlsl
exp2(log2(base) * exponent)
```

Under DXVK, a negative base fed to `FLog2` produces invalid values and can
propagate NaN through otherwise usable expressions. In Cascades this caused two
visible defects:

```text
black patches on the rock lichen blend weights
the floater volume culling pass
```

The series clamps the base of DXBC `eLog` to zero before `FLog2`, and the same
rule in the legacy `pow` lowering:

```cpp
base = max(base, 0)
```

This is a compatibility rule for an undefined operation. It matches the behavior
required by Cascades and keeps legacy D3D10 shader sources working without
patching the demo shader files.

### 3. 32-bit MinGW link compatibility

The 32-bit DXVK build uses a MinGW runtime that does not provide
`__libc_single_threaded`, while the C++ headers used during compilation refer to
it. The series defines a weak-enough compatibility symbol in
`src/util/log/log.cpp`:

```cpp
extern "C" {
  char __libc_single_threaded = 0;
}
```

This is required for the 32-bit cross build used by `cascades.exe`.

### 4. Fullscreen presentation dependency in Wine

The DXVK series alone does not make Cascades fullscreen use the whole desktop.
DXVK picks its swap chain extent from the Vulkan surface caps.  Wine normally
rewrites those caps to the Win32 client rectangle.  With FSHack the Win32 client
rectangle intentionally stays at the app mode, for example 1280x768, while the
X11 child is resized to the real monitor.

The matching Wine feature is `nv_fshack_vulkan_use_host_extent` in
`dlls/win32u/vulkan.c`, part of `patches/wine/0001-nv-legacy-features.patch`.
When FSHack is active and the host surface is larger than the Win32 client mode,
Wine keeps the host extents.  DXVK then creates a full desktop swap chain and
scales the original Cascades back buffer itself.

The DXVK features series also contains helpers in `src/dxgi/dxgi_swapchain.cpp`,
`src/dxgi/dxgi_output.cpp`, and `src/dxgi/dxgi_factory.cpp`.  If Wine's automatic
FSHack mode is still unset and the application requests a smaller fullscreen swap
chain, `DxgiSwapChain::ChangeDisplayMode` publishes that requested size through
`WINE_NV_FSHACK_MODE` before asking DXGI for the closest matching display mode.
This lets the resolution selected in Cascades' own `args.txt` drive the Wine virtual
desktop without the launcher forcing a fixed mode.

Once the virtual mode is known, `DxgiSwapChain::NvlegacyFshackForceVirtualSize` keeps the
D3D back-buffer source at that app mode even when the game asks for a host-sized swap
chain. `DxgiOutput::FindClosestMatchingMode1` and `DxgiSwapChain::ChangeDisplayMode`
clamp host-sized mode queries to the same virtual desktop. The Vulkan presenter can still
use the host drawable extent, but Cascades renders its selected source size and DXVK scales
it during presentation. This matches the mouse FSHack rule: the visible presentation and the
coordinate translation use the same host drawable.

For the D3D11/DXGI presentation path used by Cascades, `D3D11SwapChain::ComputeDstPresentRect`
also applies the aspect-ratio fit when Wine FSHack is active and `WINE_NV_FSHACK_MOUSE_FIT` is
not `stretch`. Cascades can select its mode after the swap chain is created, so this rule is
applied at present time, not only from the swap-chain description. With a 1024x768 source on a
3840x2160 host, DXVK blits into a centered 2880x2160 rectangle and leaves the unused side area
black, exactly where the Wine mouse helper maps pointer coordinates.

### 5. D3D9 present region under the Wine fullscreen hack

GeoForms uses the 32-bit DXVK D3D9 path. The launcher parses the resolution GeoForms
selected in its `bin/args.txt` and publishes it as the Wine virtual desktop. Win32 reports
that smaller client rectangle, while Wine's Vulkan surface keeps the real X11 drawable
extent.

Upstream D3D9 calculates its present destination rectangle from `wsi::getWindowSize`, which
is the Win32 client size. On a Wine FSHack desktop that size is smaller than the real Vulkan
surface, so the 512x512 back buffer is blitted into the upper-left corner of a 1920x1080
swap chain instead of being stretched.

The series adds `Presenter::nvlegacySurfaceExtent()`. `D3D9SwapChainEx::UpdatePresentRegion`
calls it only when Wine FSHack is active. If the Vulkan surface is at least 90 percent of
the Win32 client dimensions on both axes and larger in one axis, D3D9 uses the Vulkan surface
extent as the real presentation target. The D3D9 back buffer remains at the application's
selected size.

D3D9 normally stretches the source into the full destination rectangle. The Wine FSHack
product rule is different: the source aspect must be preserved. DXVK therefore builds a
centred fit rectangle inside the real swap chain and disables the GDI partial-copy fallback
for this case. The Vulkan swap-chain blitter clears the bars black. A 512x512 GeoForms mode
on a 1920x1080 output becomes a 1080x1080 centred image rather than a small upper-left
corner or a stretched full-width image.

## How to regenerate the patch

From a clean DXVK base, apply the patch, edit, then recreate it with this
pattern:

```sh
cd dxvk-src
git diff -- src/d3d11/d3d11_device.cpp src/util/log/log.cpp > /tmp/dxvk-main.diff

cd subprojects/dxbc-spirv
git diff -- dxbc/dxbc_converter.cpp ir/passes/ir_pass_arithmetic.cpp > /tmp/dxbc.diff

sed -E '
  s|^diff --git a/([^ ]+) b/(.+)$|diff --git a/subprojects/dxbc-spirv/\1 b/subprojects/dxbc-spirv/\2|
  s|^--- a/(.+)$|--- a/subprojects/dxbc-spirv/\1|
  s|^\+\+\+ b/(.+)$|+++ b/subprojects/dxbc-spirv/\1|
' /tmp/dxbc.diff > /tmp/dxbc.rewritten.diff

cat /tmp/dxvk-main.diff /tmp/dxbc.rewritten.diff \
  > ../patches/dxvk/0001-nv-legacy-features.patch
```

Before writing a new series file, verify that the generated patch applies to a
pristine tree and reverses cleanly from the annotated tree:

```sh
git apply --check /path/to/0001-nv-legacy-features.patch
git apply -R --check /path/to/0001-nv-legacy-features.patch
```
