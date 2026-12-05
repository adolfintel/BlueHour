# Medusa redist DLLs

Three redistributable DLLs that the Medusa installer does **not** deliver into
`Medusa/bin` when it runs under Wine. The demo payload imports them directly, so
without them Medusa will not start and its configuration panel will not load.

The files are carried here as plain DLLs with a pinned SHA-256, because they come
from Microsoft redistributable installers and cannot be fetched from a package
repository. They were taken out of an installation made with the official
Microsoft installers, not downloaded from a mirror. Re-hashing is how a later
swap of one of these files gets noticed.

```text
file                 bytes      product version     sha256
mfc80.dll          1101824      8.00.50727.762      ceef5aa7f9e6504bce15b72b29dbee6430370baa6a52f82cf4f2857568d11709
d3dx10_37.dll       462864      9.19.949.2187       61aaf973712f848b24c3e769e3252248ece96db63f206de0ca7ff43d9ed87a51
d3dcompiler_37.dll 1420824      9.22.949.2248       715876d15b590936e4d32602a764d810650eec134922b32eea742e2fa71791c1
```

Origin: `mfc80.dll` is the MFC library of the Microsoft Visual C++ 2005 SP1
redistributable package (x86). `d3dx10_37.dll` and `d3dcompiler_37.dll` are the
D3DX10 and D3DCompiler runtime DLLs of the Microsoft DirectX end-user runtime
redistributable. The two DirectX files here are **not** the same build
(9.19.949.2187 against 9.22.949.2248), which is what the installed prefix had;
measured, not assumed. If a single DirectX runtime package is ever re-run to
align them, the SHA-256 values above must be updated in the same change.

## Who needs what (measured with `objdump -p`)

```text
Medusa.exe          KERNEL32 USER32 GDI32 zlib1 fmodex IlmImf_dll d3d10.dll dxgi.dll d3dx10_37.dll
MedusaLoading.exe   PSAPI KERNEL32 USER32 GDI32 zlib1 IlmImf_dll d3d10.dll dxgi.dll d3dx10_37.dll
NVDemoSetup.exe     KERNEL32 USER32 COMCTL32 d3d9.dll MFC80.DLL MSVCR80.dll MSVCP80.dll
```

`d3dx10_37.dll` in turn loads `d3dcompiler_37.dll`. `d3d10.dll` and `dxgi.dll`
come from Wine and from the patched DXVK, see `patches/dxvk/doc.md`; the D3D10
API set is built by Wine on top of `d3d10core.dll` and `d3d11.dll`.

`NVDemoSetup.exe` also needs the Visual C++ 2005 CRT (`msvcr80.dll`,
`msvcp80.dll`, `msvcm80.dll`). Those are installed side by side by the official
redistributor under `drive_c/windows/winsxs/x86_microsoft.vc80.crt_*` and are not
carried here. `install_demos.sh` copies them next to the demo only when the
prefix already has them, and says so when it cannot find them, because the
"Medusa Configuration" panel (`./run.sh medusa-config`) is the only piece that
needs them.

**`mfc80.dll` next to `NVDemoSetup.exe` is required, not a convenience.** Measured
on 2026-12-05: Wine logs

```text
fixme:actctx:parse_depend_manifests Could not find dependent assembly
     L"Microsoft.VC80.MFC" (8.0.50727.762)
```

because the MFC side-by-side directory in this prefix is
`x86_microsoft.vc80.mfc_...8.0.50727.42...`, i.e. a **different version** from the
one the manifest asks for (`.762`, which is what the file in `Medusa/bin` reports
as its product version). The panel still starts because the plain search path
finds `mfc80.dll` in the application directory. Removing that copy would break
`./run.sh medusa-config`, so the hash check in `install_demos.sh` treats it as a
file the demo needs. The winsxs `.42` copy is deliberately not used instead: it
is not what the manifest asks for and it is not byte-identical to the shipped one
(1093632 against 1101824 bytes).

## What the installer is

```text
Nvidia-Techdemo-46-Geforce-GTX200-Medusa.exe   244975325 bytes
sha256 632d51c7a79c573536b093d1fa5f5693328145c981bdeda6210d3a1fcafb4f39
```

It is registered in `install_demos.sh` by that hash and size. The installer is
run interactively, like every other installer in this project: the user clicks
Next/Install/Finish. Nothing here simulates clicks.

`setup_medusa_runtime()` in `install_demos.sh` runs after the installer and
places, next to `Medusa.exe`: the three DLLs above, the patched 32-bit DXVK
`d3d10core.dll`, `d3d11.dll` and `dxgi.dll`, and a local `dxvk.conf` that reports
the demo's own era (NVIDIA GeForce GTX 280). No frame rate limit is written: the
demo runs above 60 without trouble and vsync is its own choice in
`bin/displayArgs.txt`. Validated on this machine on two displays, read out with
`xrandr`: HDMI at 1920x1080 60 Hz and DisplayPort at 3840x2160 239.99 Hz. On the
60 Hz panel a plain `./run.sh medusa` presents 60.0 frames per second, from the
demo's own vsync and not from the panel. The demo owns `bin/args.txt` and `bin/displayArgs.txt`;
the launcher does not touch either. To re-run only that step on an already installed demo:

```sh
./install_demos.sh --only medusa --runtime-only
```

## The shader compiler chain: five DLLs, and why they are here

Medusa compiles its shaders at run time through D3DX10 plus D3DCompiler, and the
compiled programs survive in the demo folder as `*.bin` caches.  Wine registers
`d3dx10_*` and `d3dcompiler_*` as **builtin** module names, so by default the
compile goes through Wine's proxy, which uses **vkd3d's HLSL compiler**.  That
compiler miscompiles this demo: it runs, but every character gets deformed
geometry and both executables fault.

The fix is not a system-wide DirectX install.  The five compiler DLLs below sit in
this folder and `install_demos.sh` copies them **next to Medusa.exe**; 
`confs/medusa.conf` then forces those module names native (`n,b`, so Wine falls
back to its own proxy if the files ever disappear).  Both halves are needed: the
files alone do nothing while Wine insists on the builtin, and the override alone
does nothing when the only file to be found is Wine's proxy.

| file | bytes | sha256 (prefix) | Microsoft file version |
|---|---|---|---|
| `d3dx10_37.dll` | 462864 | `61aaf973712f848b` | 9.19.949.2187 |
| `d3dx10_43.dll` | 470880 | `56fcd13650fd1f07` | 9.29.952.3111 |
| `d3dcompiler_37.dll` | 1420824 | `715876d15b590936` | 9.22.949.2248 |
| `d3dcompiler_39.dll` | 1493528 | `b99b655abc4ec458` | 9.24.949.2307 |
| `d3dcompiler_43.dll` | 2106216 | `2f23182ec6f48893` | 9.29.952.3111 |

Plus `mfc80.dll` (1101824 bytes, `ceef5aa7f9e6504b`, version 8.00.50727.762),
which has nothing to do with shaders: `NVDemoSetup.exe` needs the VC80 MFC
assembly and Wine cannot satisfy the side-by-side lookup for version
8.0.50727.762, so a plain copy in the application directory is what works.

### Measurement behind the set

Done on a from-scratch prefix, purging the demo's shader caches between runs, and
counting the Wine `D3DCompile2VKD3D` lines and the Wine `Unhandled page fault`
lines:

```text
compiler files                    native override   vkd3d compiles   faults
Wine proxies (nothing shipped)    no                508              2
Wine proxies (nothing shipped)    yes               508              2
the five DLLs in the demo folder  no                508              2
the five DLLs in the demo folder  yes                 0              0
d3dx10_37 + d3dcompiler_39 only   yes                 0              2
```

`d3dcompiler_47.dll` was tried and is not needed: with it removed the result is
identical (0 compiles, 0 faults), so it is not shipped.  The two-DLL subset shows
`d3dcompiler_39` alone is not enough either, so the five are treated as one unit
and `install_demos.sh` verifies all five hashes as a post-condition.

### Do not identify these files by vendor string

Wine's proxies for the same names also carry `Microsoft Corporation` in their
version resource, so `strings -el <dll> | grep "Microsoft Corporation"` passes on
the broken files - that test was tried and misled an entire debugging round.  The
discriminators that work are the sha256 (table above, pinned in
`install_demos.sh`), the file size, and the Microsoft version numbers, which are
of the 9.x DirectX family while Wine's proxies carry the Wine version.

### Redist provenance, and the alternative for people who would rather not ship them

These are the unmodified DLLs that Microsoft's own **DirectX End-User Runtime
(June 2010)** package installs - `directx_Jun2010_redist.exe`, extracted to
`C:\dx` and installed by `C:\dx\DXSETUP.exe`.  They are kept here in the small
subset this demo needs (6.4 MB plus 1.1 MB of MFC) instead of carrying the 99 MB
Microsoft package or making every user run its installer: the same effect is
obtained with the five files next to the executable.  If you prefer to install the
runtime yourself, do that and delete the copies from the demo folder: the `n,b`
overrides will then resolve to the system copies, which is also how the older
development prefix in this project has been running.
