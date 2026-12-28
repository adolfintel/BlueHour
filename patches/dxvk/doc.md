# DXVK patch series

This directory holds the local DXVK changes used by the legacy GeForce 8 demos
that run through Direct3D 10/11, currently Cascades, GeoForms and Medusa.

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
0001-nv-legacy-features.patch      what the D3D10/D3D9 demos need; compiles and
                                   renders on its own (24 paths, ~55 kB)
0002-nv-legacy-diagnostics.patch   the stream-output tracer, buffer/CB/SRV dumps,
                                   shader-creation logging, presenter frame
                                   capture, presentation timing logs and the old
                                   stride/DrawAuto A/B experiments (11 paths,
                                   ~290 kB)
```

The split follows the Mesa/Wine convention: a release build applies only 0001.
`build.sh` controls it with `DXVK_WITH_DIAG` (`--dxvk-diag`, `--no-dxvk-diag`;
`--release` implies off, `--debug` on). Verified both ways:

```text
base + 0001            == the features tree (byte for byte)
base + 0001 + 0002     == the annotated dxvk-src tree (byte for byte)
./build.sh --dxvk-only --release   ->  applies 0001 only, rc=0,
                                       d3d11.dll 8403639 bytes (dev build:
                                       10701932)
```

What stays in 0001 (besides the sections below): the transform-feedback shader
key fix, the D3D10 stream-output stride derivation (§6), the `DrawAuto` byte-count
clamp path (§7), FSHack presentation for D3D11/DXGI/D3D9, and the shader lowering
fixes. The only environment knobs the features series reads are the four
`NV_DXVK_DRAWAUTO_DIRECT*` ones. Boolean reads use `nvLegacyEnvEnabled()`:
empty, `0`, `false`, `no` or `off`, case-insensitively, disable the switch; any
other non-empty value enables it. Two small hooks also live in 0001 because the
diagnostics need them: `D3D11Buffer::GetNvBufferId()`.

What lives in 0002: the SO tracer (buffer identity, strides, counters, content
dumps, poison, CBV/SRV/sampler bindings), the source statistics, the frame
marker, the presenter frame capture, the presentation timing logs, the
shader-creation and SO-creation logging (`NV_DXVK_SHADER_LOG`,
`NV_DXVK_LOG_SO_CREATE`), the XFB logging in `DxvkContext`, the forced pixel
shader experiments (`dxvk_force_red_ps.h`, `dxvk_force_color_spv.h`), the
`NV_DXVK_SO_ZERO_STRIDE` mapping experiments including the two-line stride
comment that listed them, the `NV_DXVK_SO_ZERO_REVERSE_MATCH` slot reversal, the
`NV_DXVK_SAMPLE_CMP_ONE` depth-compare stub in the dxbc-spirv subproject, and the
old `DrawAuto` A/B experiment pile (41 knobs, ~1485 lines) that replaced the
clamp implementation in `D3D11ImmediateContext`.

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

### 6. D3D10 stream-output stride derivation (Medusa petrification)

D3D10's `CreateGeometryShaderWithStreamOutput` takes a **single**
`OutputStreamStride` for every output stream, while the declaration can spread
its entries over output streams 0..3. The D3D10 compatibility layer therefore
passes `NumStrides == 1` to D3D11, and upstream DXVK only consumed
`pBufferStrides[0]`: every other used slot kept a derived value, and slot 0 kept
whatever the application passed.

Medusa passes `OutputStreamStride = 0`. The real-hardware trace shows the same
declaration created twice, in a split form and in a packed form:

```text
{TEXCOORD0 slot=0, TEXCOORD1 slot=1, TEXCOORD2 slot=2, TEXCOORD3 slot=3}, stride 0
{TEXCOORD0..3 all slot=0},                                              stride 64
```

The packed form proves the rule the original runtime used: **the stride of a
stream is the sum of the component bytes of that stream** (4 x float4 = 16 per
stream / 64 packed, 4 x float3 = 12 per stream / 48 packed).

Without the derivation, slot 0 gets stride 0 and that stream is **never written**.
In Medusa, stream 0 is the channel that carries the petrification `stoneValue`,
so the stone mask stayed at the value the application had uploaded initially
(1.0 for every vertex), the crust-frontier test became true for every triangle,
the crust index pass overflowed its buffers and the petrification never became
progressive. This was the root cause of the Medusa petrification defect; see
`docs/medusa_petrification.md` in the development tree for the full investigation
(the release ships the fixes, not the investigation log).

The series derives the stride for every **used** slot and applies D3D10's
single-stride rule to all used slots. Non-zero application strides are always
respected, so pure D3D11 applications are unaffected. The
`NV_DXVK_SO_ZERO_STRIDE` mapping experiments (which override the derivation, and
where `keep-zero` reproduces the upstream behaviour) are in the diagnostics
series, layered on top of this rule rather than mixed into it.

### 7. `DrawAuto` on transform-feedback output, and its accepted limitation

`DrawAuto` in DXVK is `vkCmdDrawIndirectByteCountEXT`: the GPU reads the
transform-feedback byte counter itself, so nothing on the CPU can sanitize it.
On RADV, an overflowed transform-feedback buffer does **not** saturate the
counter at the buffer size as D3D10/D3D11 semantics require; the counter comes
back wrapped/negative, and the resulting giant vertex count wedges the GPU
(`VK_ERROR_DEVICE_LOST`). Reproduced in isolation with a small standalone D3D11
probe.

The accepted path keeps a CPU-side clamp, enabled with:

```text
NV_DXVK_DRAWAUTO_DIRECT=1                      read the counter back, draw with a CPU count
NV_DXVK_DRAWAUTO_DIRECT_MATCH=<shader names>   limit it to the passes that need it
NV_DXVK_DRAWAUTO_DIRECT_CLAMP=1                byteCount > bufferSize  ->  clamp to "buffer full"
NV_DXVK_DRAWAUTO_DIRECT_SATURATE_NEGATIVE=1    same for wrapped counters
```

Measured on the validated Medusa run: 43831 clamped `DrawAuto` events, 193
clamped for "buffer full" and 3082 where the counter was unusable and had to be
zeroed. So the clamp is a live safety net, not dead code; the cost is one flush
plus readback per crust `DrawAuto` (about 3 per frame).

A proper fix would remove the CPU round-trip: over-allocate the XFB buffers and
clamp the counter with a small GPU pass, maintain a DXVK-side shadow counter with
correct triangle-strip accounting, or fix the overflow saturation in RADV. None
of these is implemented; the deviation lives in the driver.










### Wine EDID and display-metadata logging fallback

The Windows WSI path reads the monitor EDID from the Windows registry. Wine does
not populate that registry value, so `readMonitorEdidFromKey` fails normally and
DXGI falls back to blank display metadata. Upstream reports both failures through
`Logger::err`, which makes a clean product run look broken when DXVK's log level
is `error`.

The feature series changes these expected Wine fallback messages to
`Logger::info`:

```text
readMonitorEdidFromKey: Failed to get EDID reg key size
readMonitorEdidFromKey: Failed to get EDID reg key data
DXGI: Failed to parse display metadata + colorimetry info, using blank.
```

Only the logging level changes. The return values and blank colorimetry fallback
remain upstream. Genuine DXVK errors still stay at error level.

### 8. Environment knobs read by `0001`

Thirteen: six `NV_DXVK_*` variables (the four accepted `DrawAuto` limitations of
section 7, the comparison-sampler `Dref` clamp of section 9 and the
pixel-shader interpolation override of section 10), and seven
`WINE_NV_FSHACK*` variables this series reads on the presentation side. The authoritative description of those seven lives in the Wine series
(`patches/wine/doc.md` section 2.5); they are named here because this patch reads them,
which is exactly what the shared gate `tools/nv_knob_documentati.py` checks.

| knob | default | what it does |
|---|---|---|
| `NV_DXVK_DRAWAUTO_DIRECT` | off | makes `DrawAuto` read the transform-feedback byte counter on the CPU (flush plus wait) and issue a normal indirect draw whose vertex count is computed there. Without it DXVK keeps the upstream `vkCmdDrawIndirectByteCountEXT`, which is the path that loses the device on RADV; see section 7 |
| `NV_DXVK_DRAWAUTO_DIRECT_CLAMP` | off | when the counter is larger than the bound buffer, clamp the drawn vertex count to the buffer size ("buffer full") instead of trusting the wrapped value. Measured live in the validated Medusa run: 193 of them |
| `NV_DXVK_DRAWAUTO_DIRECT_MATCH=<shader names>` | every DrawAuto | comma separated `vs.<hash>`, `gs.<hash>`, `fs.<hash>` names limiting the path above to specific draws. `confs/medusa.conf` deliberately does **not** set it: those names are DXVK shader hashes that fold in the transform-feedback metadata, so they move whenever our own stride derivation changes. The cost of no match is one flush plus readback per `DrawAuto` |
| `NV_DXVK_DRAWAUTO_DIRECT_SATURATE_NEGATIVE` | off | same idea for counters that came back wrapped or negative. Measured: 3082 counters were unusable and had to be zeroed |
| `NV_DXVK_CLAMP_COMPARISON_DREF=1|<shader names>` | off | clamps the depth-compare reference (`Dref`) fed to comparison samples to `[0,1]`. The accepted Alien vs. Triangles case is scoped to one shader whose reference GTX 1050 result is equivalent to the clamp; D3D leaves out-of-range behavior undefined, so this is not treated as a universal NVIDIA rule. `1` enables it for every shader; a comma separated list enables it only for shaders whose DXVK name contains one of the entries. See section 9 and `confs/alienvstriangles.conf` |
| `NV_DXVK_FORCE_PS_INTERP=<shader>:<input registers>=<mode>;...` | off | rewrites selected pixel-shader input interpolation modes in the generated IR. `centroid`, `sample`, `linear` and `noperspective` are supported. Entries are semicolon separated so register lists may use commas. See section 10 and `confs/anewdawn.conf` |
| `WINE_NV_FSHACK` | off | master switch of the Wine fullscreen hack; the DXVK presentation code asks it before adapting the present rectangle or publishing a mode |
| `WINE_NV_FSHACK_AUTO_MODE` | on | `0`/`no`/`off` stops the DXGI layer from publishing the mode the application requested as the Wine virtual desktop |
| `WINE_NV_FSHACK_MODE` | set by Wine | the virtual desktop size the Wine side settled on; the DXVK side reads it to keep the back buffer at the application mode while presenting over the whole host surface |
| `WINE_NV_FSHACK_MODE_BASE` | unset | when set to a size, means the virtual desktop was chosen by the launcher rather than discovered: the DXGI layer does not publish another mode |
| `WINE_NV_FSHACK_MODE_NATIVE` | unset | the native display size, `WxH`: the DXGI layer only publishes the requested mode when it is not already the native one |
| `WINE_NV_FSHACK_MOUSE_FIT` | contain | `contain`/`fit` keep the aspect ratio of the back buffer (centred, black bars); `stretch`/`fill` let DXVK fill the whole swap chain. Set by `confs/*.conf`, and `nv_conf_presentation_expect.py` checks the expectation per demo |
| `WINE_NV_FSHACK_WIN` | on when the master is on | `0` disables the hack for this window even when the master switch is on |

The `WINE_NV_FSHACK*` variables this series also reads belong to the Wine feature
and are documented in `patches/wine/doc.md` section 2.5.

### 9. Comparison-sampler `Dref` clamp for Alien vs. Triangles

The Fermi-era TessMan deferred lighting shader `fs.8b55985a...` can compute a
shadow comparison reference value outside the `[0,1]` range.  The observed GTX
1050 result matches a reference clamped to `[0,1]` for this shader, while DXVK
normally forwards the Dref to Vulkan. On a grazing terrain surface the
unclamped comparison produces a false PCF result and a wide dark band behind the
character. We do not treat this as a proven universal rule for every NVIDIA
comparison sampler: D3D leaves out-of-range Dref behavior undefined, and the
emulation is intentionally scoped to the shader that reproduces the difference.

The feature path is opt-in per profile and scoped through the shader-name list.
It was measured against the GTX 1050 reference trace replay at call `1701959`:

```text
NV_DXVK_CLAMP_COMPARISON_DREF off -> mean channel-sum difference 35.6, 697944 pixels > 60
NV_DXVK_CLAMP_COMPARISON_DREF fs.8b55... -> mean 0.62, 7 pixels > 60
```

The accepted profile `confs/alienvstriangles.conf` sets the exact shader hash.
Setting `1` is allowed when an application needs the clamp on every shader, but
it is deliberately not the product default because the old NVIDIA behaviour was
not necessary in any other accepted demo measured so far.

### 10. Pixel-shader input interpolation override for A New Dawn volumetric passes

`A New Dawn` (GeForce GTX 690 era) draws volumetric lantern glow with D3D11
pixel shaders that declare their `CORNER`, `TEXCOORD` and `TEXCOORD1` inputs
`noperspective`. On AMD/RADV, DXVK's Vulkan lowering of that interpolation can
overflow when the lantern geometry has large or behind-plane clip positions and
the interpolated input becomes NaN/Inf; the NVIDIA reference produces finite
values. The standalone D3D11 proof of concept for `vs.82eaf2eab555687d2d18a978cf04e548`
plus `fs.c1dd4926250e1f3b8fa2cc60b6e0d7d7` confirmed that the per-vertex shader
outputs themselves are identical and finite between NVIDIA and AMD, while the
NoPerspective-interpolated input register 1 diverges. `ClipDistance` and software
near-plane clipping were tested and are not used here because they did not
reproduce the reference PS discard behavior.

The accepted product rule is opt-in and scoped: the three volumetric pixel shaders
use `centroid` interpolation for input registers 1,2,3. The original application
DXBC is preserved; only DXVK's interpolation decoration is changed for those
inputs. The live visual comparison against the GTX 1050 reference showed clean
lanterns and normal wings/SSS. A later camera-specific background flash required
adding the third shader to the accepted group. The rule is deliberately **not**
global and is
not claimed as a universal D3D11 interpolation rule. It is a scoped
hardware-matching compatibility conversion.

The three accepted shader names are:

```text
fs.c1dd4926250e1f3b8fa2cc60b6e0d7d7
fs.1db780bb094ef32bfdf89a77cef3192a
fs.a62e08675298afd2380b17c55fcd9cdd
```

### 12. Forced rasterizer sample-count override

Apollo 11 requests `ForcedSampleCount=16` through its VXGI/UE4 path. AMD/RADV on
this host reports no-attachment sample counts up to 8, not 16. DXVK's upstream
fallback silently reduces the request to the next supported count, but that
fallback did not produce the expected visible AA for Apollo.

The feature series adds a sample-count override:

```text
NV_DXVK_FORCED_SAMPLE_COUNT=1|2|4|8|16
```

When set, any nonzero app request is replaced by that effective sample count in:

- the Vulkan rasterizer state sample count,
- the pipeline key that uses the rasterizer sample count,
- the `ApplyRasterizerSampleCount` spec constant.

The desc returned to the application (`GetDesc1/2`) still shows the app's original
request, so the application can keep querying its own state unchanged.

`confs/apollo11.conf` and `confs/apollo11-enhanced.conf` set `4`. This is an
Apollo-scoped compatibility rule, not a general MSAA policy.

### 11. Patched-DXVK shader-cache salt

The DXVK shader cache stores compiled SPIR-V under a key based on the shader
name and normal compiler options. Its file header only contained the upstream
DXVK version. A locally patched converter can therefore change generated SPIR-V
without invalidating a cache written by a previous patched build. This caused a
false product result during the Alien vs. Triangles Dref investigation: the
feature was active, but DXVK loaded the old unclamped shader from disk.

The feature series now computes an internal cache version containing:

```text
DXVK_VERSION
project feature revision
NV_DXVK_CLAMP_COMPARISON_DREF,
NV_DXVK_FORCE_PS_INTERP and any future shader-affecting NV knob
```

The visible upstream version remains in the header, followed by `-nv1-<salt>`.
The shader cache key does not include those environment variables; instead, the
version header rejects the whole old cache when a shader conversion feature
changes. This is deliberately conservative and avoids silently mixing SPIR-V
generated under incompatible local rules.

## Environment knobs read by `0002` (93)

Everything here is off until a variable is set, and none of it exists in a release
build: `build.sh --release` applies only `0001`. The note "A/B, not re-validated"
means the switch was written during an investigation, it compiled and produced the
measurement quoted in `docs/medusa_petrification.md` (development tree), and it has not been exercised
again since the features and diagnostics series were separated on 2026-12-04.

Ranges are `start:last:step` unless the row says otherwise (the middle field is the
last element, not a count). Budgets are plain integers and keep a long run from
filling the disk. Shader names are the DXVK names, `vs.<hex>` and so on, which
`NV_DXVK_SHADER_LOG` prints. Paths are Windows paths as seen inside Wine, normally
`Z:/home/...`.

### Stream-output tracer and content dumps

The chain that found the Medusa petrification defect; `docs/medusa_petrification.md` section 5 (development tree) says which of these produced which measurement.

| knob | default | what it does |
|---|---|---|
| `NV_DXVK_DUMP_RT_DRAW` | off | draw-sequence ranges whose render-target content is dumped |
| `NV_DXVK_DUMP_RT_GLOBAL_SEQ` | off | use the global draw sequence instead of the per-frame sequence for the `DUMP_RT_DRAW` ranges |
| `NV_DXVK_DUMP_SO_DRAW` | off | draw-sequence ranges whose SO targets are dumped (independent of the tracer) |
| `NV_DXVK_SHADER_LOG` | off | log every shader object created: stage, bytecode length, fourcc, FNV-64 digest and the SO declaration. It maps a runtime name like `vs.15603c7d...` back onto the demo shader files |
| `NV_DXVK_SO_TRACE` | off | turns the stream-output tracer on; a trace event is written for every draw that has SO targets, with buffer identity (D3D11 pointer, VkBuffer, offset, GPU address, cookie), stride, XFB record size and the SO counter buffer |
| `NV_DXVK_SO_TRACE_ALL_SO` | off | also log draws that write transform-feedback without matching the shader list; needs a budget |
| `NV_DXVK_SO_TRACE_BINDINGS` | off | log every CBV/SRV/sampler binding of traced draws, with texture dimensions and format. This is how the three 16x16x16 noise volumes of Medusa were confirmed bound and sampled |
| `NV_DXVK_SO_TRACE_CB_FLOATS` | off | also dump constant-buffer contents as floats (this row decoded Medusa `g_petrParams`) |
| `NV_DXVK_SO_TRACE_CB_MAX` | off | budget for constant-buffer dumps |
| `NV_DXVK_SO_TRACE_CB_SIZES` | off | also print the size of every bound constant buffer |
| `NV_DXVK_SO_TRACE_DIR` | off | directory for the tracer log (`nv_so_trace.log`) and for the content dumps; a Windows path, usually `Z:/home/...`. Without it the trace goes to the DXVK log |
| `NV_DXVK_SO_TRACE_DUMP` | off | dump the IA vertex buffers and the SO target ranges of traced draws as raw `.bin` files (`vb_e<evt>_f<frame>_slot<n>_id<buf>.bin`, `so_e...`) |
| `NV_DXVK_SO_TRACE_MATCH` | off | comma separated shader-name allow list that arms a trace event (`vs.<hash>`, `gs.<hash>`, `fs.<hash>` as DXVK names them); with no match nothing is armed |
| `NV_DXVK_SO_TRACE_MAX_ALL` | off | budget for the `_ALL_SO` rows |
| `NV_DXVK_SO_TRACE_MAX_BINDS` | off | budget for binding records |
| `NV_DXVK_SO_TRACE_MAX_DUMPS` | off | budget for content dumps |
| `NV_DXVK_SO_TRACE_MAX_EVENTS` | off | budget for trace events, so a whole run cannot fill the disk (default 200) |
| `NV_DXVK_SO_TRACE_MAX_FRAME` | off | last presenter frame the tracer considers (default: unbounded) |
| `NV_DXVK_SO_TRACE_MAX_POISON` | off | budget for poisoned draws |
| `NV_DXVK_SO_TRACE_MIN_FRAME` | off | first presenter frame the tracer considers (default 0) |
| `NV_DXVK_SO_TRACE_POISON` | off | fill the SO target ranges with `0x1234ABCD` before the draw and dump what was written afterwards: this is what proved that a stream with stride 0 is never written |
| `NV_DXVK_SO_TRACE_TRIGGER` | off | comma separated shader names that only *arm* tracing from that draw onwards, without producing an event themselves; this is how the crust consumer pass was used to reach the producer passes that run earlier in the same frame |

### D3D10 stream-output stride experiments

These sit on top of the product stride rule. The rule itself has no switch. `keep-zero` is the mode that reproduces the upstream defect, which is how the root cause was confirmed.

| knob | default | what it does |
|---|---|---|
| `NV_DXVK_SO_ZERO_LENGTHS` | off | restrict the length-filtered `SO_ZERO_STRIDE` modes to a comma separated list of DXBC byte lengths |
| `NV_DXVK_SO_ZERO_REVERSE_MATCH` | off | reverse experiment: take the bytecode lengths in `SO_ZERO_LENGTHS` and swap the four output slots (`buffer = 3 - i`) to test whether the producer and the consumer disagreed about slot order. It was disproved, kept to reproduce the measurement |
| `NV_DXVK_SO_ZERO_STRIDE` | off | A/B override of the D3D10 stride derivation: `keep-zero`/`0` (reproduces upstream, stride stays 0), `force-1/4/8/16`, `body4`, `body34`, `three3/three4/three34`, `one4/single4`, `all34one4`, `lengths/length34/length4/length3/length1/one4lengths`, `warrior4776`, `warrior4780`, `inferred`. Unset means the product rule |

### Presentation and frame capture

The presenter readback is how every image measurement in this repository was made (the `RADV_DEBUG=nodcc` A/B, the artefact masks, the petrification front coverage). On a release build, which has none of it, use `tools/nv_capture_run.sh` instead.

| knob | default | what it does |
|---|---|---|
| `NV_DXVK_DUMP_DIR` | off | directory for presenter frame captures (`frame_<n>.ppm`); this is the readback used for all image measurements in `docs/medusa_petrification.md` |
| `NV_DXVK_DUMP_FRAMES` | off | which frames to capture, as `start:last:step` ranges separated by commas. The second field is the last frame, not a count |
| `NV_DXVK_DUMP_MARKER_OFFSET` | off | capture frames at these offsets from the marked frame |
| `NV_DXVK_DUMP_PID` | off | append the process id to the captured file name (default on; `0` turns it off) |
| `NV_DXVK_LOG_PRESENT` | off | print presentation timings from `PresentImage`: acquire status, blit, flush, present-image and the delta between presents |

### Draw, pipeline and API logging

Plain log lines, ordered by how close they sit to the Vulkan command stream.

| knob | default | what it does |
|---|---|---|
| `NV_DXVK_DRAW_DIR` | off | print one line for each D3D10 entry point seen (`DrawInstanced`, `DrawIndexedInstanced`) in the D3D10 compatibility layer |
| `NV_DXVK_DRAW_FRAMES` | off | restrict the draw logging above to a presenter-frame range |
| `NV_DXVK_LOG_API` | off | print D3D11 API entry and exit points with a nanosecond stamp (Map, Unmap, Flush, BeginQuery, EndQuery, GetData) |
| `NV_DXVK_LOG_BUFFER_CREATE` | off | print every `D3D11Buffer` creation with the local buffer id, the `VkBuffer`, size, usage, bind, CPU and misc flags |
| `NV_DXVK_LOG_DRAW` | off | print one line per draw with the active shader names, in the D3D11/D3D10 command path |
| `NV_DXVK_LOG_DRAWAUTO` | off | print every `DrawAuto` with its SO buffer, counter buffer and stride |
| `NV_DXVK_LOG_IA_INPUT` | off | print the input-assembler layout and vertex-buffer bindings of the `DrawAuto` path |
| `NV_DXVK_LOG_PRESENT` | off | print presentation timings from `PresentImage`: acquire status, blit, flush, present-image and the delta between presents |
| `NV_DXVK_LOG_SO_BIND` | off | print every `SOSetTargets` with wall clock, buffer ids and strides |
| `NV_DXVK_LOG_SO_CREATE` | off | log the stream-output declaration of `CreateGeometryShaderWithStreamOutput` twice: what the application passed, and the resolved per-slot stride (`entry_final[...]`). This is how the stride derivation was measured |
| `NV_DXVK_LOG_XFB` | off | print the transform-feedback begin/end/bind stages in `DxvkContext`, including the four buffer/offset/length/stride sets and the indirect counter arguments |
| `NV_DXVK_LOG_XFB_STATE` | off | print the graphics-state view of transform-feedback at pipeline commit: gs pointer, pipeline, HasTransformFeedback flag, GpXfbActive flag, bound XFB buffers and the four metadata strides |
| `NV_DXVK_SO_QUERY_LOG` | off | log the result of the transform-feedback counter queries taken around `DrawAuto` |
| `NV_DXVK_SO_QUERY_MATCH` | off | shader-name allow list for the query logging above |
| `NV_DXVK_SO_QUERY_MIN_FRAME` | off | first frame for the query logging above |
| `NV_DXVK_XFB_STATS` | off | per-frame transform-feedback statistics (written per draw with a match/min-frame/bytes filter) |
| `NV_DXVK_XFB_STATS_BYTES` | off | also record the byte-count histogram for the XFB statistics |
| `NV_DXVK_XFB_STATS_MATCH` | off | shader-name allow list for the XFB statistics |
| `NV_DXVK_XFB_STATS_MIN_FRAME` | off | first frame for the XFB statistics |

### Forced colours and forced shader results (A/B, not re-validated)

They change the image on purpose, to attribute pixels to passes. Never leave them set in a normal run.

| knob | default | what it does |
|---|---|---|
| `NV_DXVK_FORCE_DEPTH_ALWAYS_AFTER` | off | force the depth compare to always pass after the draw at the given sequence, to test whether a discard was hiding the crust |
| `NV_DXVK_FORCE_PS_COLOR` | off | replace the SPIR-V of fragment shaders whose name matches a rule in `<needle>:<color>,...` with a solid colour program. Needle `*` matches any name. Diagnostics only: it is how pass ownership was identified by eye |
| `NV_DXVK_FORCE_RED_PS` | off | short form that paints the matching fragment shaders red |
| `NV_DXVK_PS_DEFAULT_COLOR` | off | colour used when no rule matched, so every pixel shader becomes distinguishable |
| `NV_DXVK_PS_HASH_COLORS` | off | colour chosen from a palette by hashing the shader name, to tell many near-identical passes apart at once |
| `NV_DXVK_SAMPLE_CMP_ONE` | off | in the dxbc-spirv front end, replace depth-compare sample results with 1.0, to isolate shadow/PCF passes from the rest of the frame |

### Skipping, masking and frame markers (A/B, not re-validated)

Blanking or recolouring selected draws to find who writes what.

| knob | default | what it does |
|---|---|---|
| `NV_DXVK_MARKER_MIN_FRAME` | off | first frame the marker shader may match |
| `NV_DXVK_MARKER_SHADER` | off | shader-name substring that sets the frame marker (used to name "the frame where the crust chain first appears") |
| `NV_DXVK_MASK_COLOR_DRAW` | off | overwrite the colour written by the draws in these sequence ranges, to identify who writes which region |
| `NV_DXVK_MASK_MARKER_OFFSET` | off | offset from the marker frame used by the masking ranges |
| `NV_DXVK_SKIP_COUNT_GE` | off | skip only draws with at least this many vertices |
| `NV_DXVK_SKIP_DRAW` | off | skip the draws in these sequence ranges (blank them) |
| `NV_DXVK_SKIP_DRAWAUTO` | off | skip `DrawAuto` calls (used to prove the crust chain is the only consumer of the petrification buffers) |
| `NV_DXVK_SKIP_DRAWAUTO_NAME_MATCH` | off | skip only `DrawAuto` whose shader names match |
| `NV_DXVK_SKIP_DRAWAUTO_NO_XFB` | off | skip `DrawAuto` when the bound buffer has no recorded XFB stride, with a line saying so |
| `NV_DXVK_SKIP_NAME_MATCH` | off | skip only draws whose shader names match this list |
| `NV_DXVK_SKIP_STDERR_SEQ` | off | print to stderr when a draw is skipped in these sequence ranges |

### The `DrawAuto` and transform-feedback experiment pile (A/B, not re-validated)

Most of the lines the diagnostics series adds to `D3D11ImmediateContext`. They probe the same counter from the query side, the source-buffer side and the native side. `NV_DXVK_DRAWAUTO_DIRECT_XFB` is the configuration that wedged the GPU and produced the accepted limitation in section 7.

| knob | default | what it does |
|---|---|---|
| `NV_DXVK_DRAWAUTO_COPY_3_TO_0` | off | copy the stream-3 buffer onto stream 0 before the draw, to test the slot-ordering hypothesis |
| `NV_DXVK_DRAWAUTO_COPY_LOG` | off | log that copy |
| `NV_DXVK_DRAWAUTO_DIRECT_IA_STATS` | off | histogram the IA vertex buffers of the CPU-clamped path |
| `NV_DXVK_DRAWAUTO_DIRECT_IA_STATS_BYTES` | off | dump the IA bytes for the histograms above |
| `NV_DXVK_DRAWAUTO_DIRECT_IA_STATS_MATCH` | off | shader-name allow list for the IA histograms |
| `NV_DXVK_DRAWAUTO_DIRECT_IA_STATS_MIN_FRAME` | off | first frame for the IA histograms |
| `NV_DXVK_DRAWAUTO_DIRECT_QUIET` | off | suppress the fallback log line (`NV DXVK DrawAuto direct fallback ...`) |
| `NV_DXVK_DRAWAUTO_DIRECT_VERIFY` | off | read the counter twice and compare, to tell a wrong count from a wrong buffer |
| `NV_DXVK_DRAWAUTO_DIRECT_VERIFY_ZERO` | off | also verify that the counter reads zero after the draw |
| `NV_DXVK_DRAWAUTO_DIRECT_XFB` | off | use the native `vkCmdDrawIndirectByteCountEXT` path but keep the CPU statistics: this is the configuration that wedged the device on RADV and produced the accepted limitation in section 7 |
| `NV_DXVK_DRAWAUTO_LOG_COUNTERS` | off | log the four transform-feedback counters of the pipeline state |
| `NV_DXVK_DRAWAUTO_NATIVE_COUNTER_MIN_FRAME` | off | first frame for those statistics |
| `NV_DXVK_DRAWAUTO_NATIVE_COUNTER_STATS` | off | statistics of the counter values the GPU reads in the native path |
| `NV_DXVK_DRAWAUTO_NATIVE_COUNTER_STATS_MATCH` | off | allow list for those statistics |
| `NV_DXVK_DRAWAUTO_NATIVE_SOURCE_STATS` | off | same histograms for the native (GPU counter) path, for A/B against the clamped one |
| `NV_DXVK_DRAWAUTO_NATIVE_SOURCE_STATS_BYTES` | off | dump the bytes for the native histograms |
| `NV_DXVK_DRAWAUTO_NATIVE_SOURCE_STATS_MATCH` | off | allow list for the native histograms |
| `NV_DXVK_DRAWAUTO_NATIVE_SOURCE_STATS_MIN_FRAME` | off | first frame for the native histograms |
| `NV_DXVK_DRAWAUTO_QUERY_CACHE` | off | reuse the queried counter value instead of re-reading it |
| `NV_DXVK_DRAWAUTO_QUERY_COUNTERS` | off | take GPU queries around `DrawAuto` and read the transform-feedback counters back |
| `NV_DXVK_DRAWAUTO_QUERY_LOG` | off | log the queried counter values |
| `NV_DXVK_DRAWAUTO_QUERY_LOG_MIN_FRAME` | off | first frame for that logging |
| `NV_DXVK_DRAWAUTO_QUERY_MATCH` | off | shader-name allow list for the counter queries above |
| `NV_DXVK_DRAWAUTO_RESET_AFTER` | off | reset the SO counters after `DrawAuto`, to test whether a stale counter explained the wrapped value |
| `NV_DXVK_DRAWAUTO_SET_MARKER` | off | set the frame marker from `DrawAuto` or from an SO query, so captures can be anchored to the crust chain |
| `NV_DXVK_DRAWAUTO_SOURCE_STATS` | off | histogram the vertex-buffer contents read by `DrawAuto` |
| `NV_DXVK_DRAWAUTO_SOURCE_STATS_BYTES` | off | dump the source bytes for the histogram above |
| `NV_DXVK_DRAWAUTO_SOURCE_STATS_MATCH` | off | shader-name allow list for the source histograms |

### Census

```text
read by 0001            11
read only by 0002       93
total in the tree       104
```

The census comes from the source, not from the tables above:

```sh
python3 - <<'PYGEN'
import os, re
S = 'tmp/nv_scratch/split'
out = {}
for tree in ('feat', 'dev'):
    s = set()
    for base in ('src', 'subprojects'):
        for r, _, fs in os.walk(os.path.join(S, tree, base)):
            for f in fs:
                if not f.endswith(('.cpp', '.h')):
                    continue
                for l in open(os.path.join(r, f), errors='replace'):
                    for m in re.finditer(r'"(NV_DXVK_[A-Z0-9_]+)"', l.split('//')[0]):
                        s.add(m.group(1))
    out[tree] = s
print('0001:', len(out['feat']), '0002 only:', len(out['dev'] - out['feat']))
PYGEN
```

A knob documented here but absent from that census is documentation drift; a knob
in the census and absent here is a documentation hole. Both were checked when this
section was written.

## How to regenerate the series

The working tree `dxvk-src` holds features and diagnostics together, separated
by comment markers:

```c
// nvdiag: begin <tag>
... diagnostics only ...
// nvdiag: end <tag>
```

A file that is diagnostics as a whole starts with `// nvdiag: file ...` and is
left out of 0001 entirely. Regeneration therefore needs only the pinned base and
`dxvk-src`:

```sh
tools/make_nv_dxvk_patches.py --regen     # strips the marked regions -> 0001,
                                          # features -> dxvk-src        -> 0002
tools/make_nv_dxvk_patches.py --check     # shows what the derived features tree
                                          # changes against the published 0001
tools/nv_check_diag_markers.py            # every nvdiag region must be brace
                                          # balanced, or stripping breaks the build
```

`--regen` writes `tmp/nv_scratch/split/{dev,feat}`, where `feat` is derived, and
keeps the previous manual `feat` copy in `tmp/nv_scratch/split/feat_manual`.

Two paths are declared as exceptions in the tool, `src/d3d11/d3d11_context.cpp`
and `src/d3d10/d3d10_device.cpp`: in them 0002 is not purely additive, it also
replaces the features implementation of `DrawAuto` with the instrumented one.
Stripping markers cannot reproduce their features side, so the tool takes that
side from the published 0001 (applied onto the base with `patch -p1`). Follow-up:
port the tracer onto the clamp implementation so those two exceptions disappear.

Verification of a regenerated series, in a tree that has its own `.git`:

```text
base + 0001                    == the derived features tree (byte for byte)
base + 0001 + 0002             == dxvk-src (byte for byte)
./build.sh --dxvk-only --release   and  ./build.sh --dxvk-only --debug
```

Three traps this design exists to avoid:

1. New files must be known to `git diff`, otherwise they silently vanish from the
   series and a fresh clone does not compile:
   `git -C dxvk-src add -N src/dxvk/dxvk_force_color_spv.h src/dxvk/dxvk_force_red_ps.h`.
2. `git apply` run inside a copy of a tree that has **no `.git`** resolves the
   patch paths against the *parent* repository, prints `Skipped patch ...` for
   every path, and still exits 0. Verify series application inside a tree with
   its own `.git` (or with `patch -p1`).
3. The series creates files that are untracked in the annotated tree. After
   `git reset --hard` those files are still on disk, so the `new file` hunks are
   rejected. `build.sh` calls `dxvk_clean_series_newfiles`, which removes exactly
   the paths the series recreates and never touches `submodules/` or
   `subprojects/` (they belong to another repository; the superproject only sees
   them as untracked).

Markers were placed by hand region by region; the nesting bug that the checker
now catches was an `end` marker two lines early inside a region that contained
another region, which left two dangling closing braces in the features tree and
broke the release compile.

### The manual recipe (background)

From a clean DXVK base, apply the patch, edit, then recreate it with this
pattern:

Before replacing the series file, verify both directions and a pristine apply:

```sh
git apply -R --check $S/nv_dxvk_series.patch          # from the annotated tree
S=../tmp/nv_scratch/pristine; rm -rf $S; mkdir -p $S/subprojects/dxbc-spirv
git archive HEAD | tar -x -C $S
git -C subprojects/dxbc-spirv archive HEAD | tar -x -C $S/subprojects/dxbc-spirv
(cd $S && git apply --check ../../nv_dxvk_series.patch)   # on the pristine base
```

Also confirm the previous series is fully contained in the tree, so the
regeneration cannot lose earlier work (context drift makes `-R --check` fail
even when nothing is lost, so test the added lines instead):

```sh
python3 - <<'PY'
import re, os
patch = open('patches/dxvk/0001-nv-legacy-features.patch', errors='replace')
cur = None; missing = 0
def path(c):
    if c.startswith('subprojects/dxbc-spirv/'):
        return 'dxvk-src/' + c
    return 'dxvk-src/' + c
for line in patch:
    m = re.match(r'diff --git a/(\S+) b/', line)
    if m:
        cur = m.group(1); continue
    if line.startswith('+') and not line.startswith('+++') and line[1:].strip():
        if line[1:].rstrip() not in open(path(cur), errors='replace').read():
            print('LOST:', cur, line.strip()); missing += 1
print('missing additions:', missing)
PY
```

The final proof is a patched build, which resets the tree and re-applies the
series:

```sh
./build.sh --dxvk-only --release          # no --no-patches: patches are the truth
```

