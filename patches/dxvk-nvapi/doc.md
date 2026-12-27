# DXVK-NVAPI patch series

This directory holds the local DXVK-NVAPI changes required by Apollo 11, a
GameWorks/VXGI demo from the GeForce GTX 900 era.

Applied as a plain `git apply` series from the DXVK-NVAPI top-level source
directory:

```sh
git apply patches/dxvk-nvapi/0001-nv-legacy-features.patch
```

The series has only one patch.

## Pinned source versions

The patch was proven against:

```text
DXVK-NVAPI commit: 1e0dc821639b505bd0a950e37074eb3a5d32efd0
DXVK-NVAPI tag:    v0.9.3
```

`build.sh` clones/uses that base and applies the series before building the
32/64-bit `nvapi.dll`/`nvapi64.dll` DLLs.

## Files

```text
0001-nv-legacy-features.patch   compatibility features needed by VXGI/GIWorks
```

The release build and the dev build use the same single patch. There is no
separate diagnostics series for DXVK-NVAPI yet.

## What the patch does

### 1. `NvAPI_D3D_SetResourceHint()`

Upstream DXVK-NVAPI reports this function as `NVAPI_NO_IMPLEMENTATION`.

Apollo 11 calls it repeatedly on resources after `NvAPI_D3D_GetObjectHandleForResource()`.
The NVAPI headers say this entry point only carries SLI hints. On a single
logical GPU those hints cannot change the rendered image, so the patch accepts
them as harmless no-ops and returns a stable value.

This keeps GIWorks on the same normal path used by NVIDIA hardware instead of
making the demo treat an otherwise harmless hint call as a driver failure.

### 2. `NvAPI_D3D11_CreateRasterizerState()`

Apollo 11 queries and calls:

```text
NvAPI_D3D11_CreateRasterizerState
```

This is the NVIDIA extension used for VXGI voxelization raster states. The patch
maps the common NVAPI description fields to a normal D3D11/D3D11.1 rasterizer
state and, when `ConservativeRasterEnable` is set, creates a D3D11.3 rasterizer
state with conservative rasterization enabled.

Important limits:

```text
programmable sample positions      not emulated
interleaved sampling               not emulated
coverage-to-color                  not emulated
post-Z coverage                    not emulated
target-independent raster depth    not emulated
```

Apollo 11 uses these calls in a way where the conservative-raster flag and the
normal rasterizer fields matter; the unsupported subfeatures are logged and
ignored.

### 3. `NvAPI_D3D11_CreateGeometryShaderEx_2()` is deliberately not offered

Apollo 11 calls this function, but the argument struct used by the demo carries
NVIDIA-private geometry-shader semantics:

```text
UseViewportMask
ForceFastGS
DontUseViewportOrder
UseCoordinateSwizzle
NVAPI shader extensions
```

Returning a normal D3D11 geometry shader through that entry point was tried and
made VXGI worse: the voxel visualization became black. The correct emulation
would require changing the shader semantics, not simply forwarding the call to
`ID3D11Device::CreateGeometryShader()`.

So the entry point remains unavailable. GIWorks then takes its non-extension
fallback path, which is the path validated visually with the current product
runtime.
