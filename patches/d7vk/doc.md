# D7VK patch series

D7VK (`https://github.com/WinterSnowfall/d7vk`) is used by GeForce2 Toy
Soldiers, a Direct3D 7 / DirectDraw demo. It is not DXVK: it keeps Wine's
DirectDraw surface objects and wraps them with a Vulkan-backed D3D9/D3D7
compatibility layer.

The pinned upstream tree is at:

```text
D7VK_SEEN_COMMIT = 73b8daf0afc884113c176c578d36f0c4c427a53a
D7VK default branch used at clone time: devel
```

## 0001 - nv legacy features

This is the only D7VK series file. It changes the DirectDraw7 cube-map
wrapper, fixes the cases that GeForce2 Toy Soldiers hits, and adds the
host-surface compatibility rule needed by Cave:

- Wine enumerates an unexpected positive-X cube-map sublevel; the previous
  code warned and leaked the reference instead of releasing it.
- Cube-map face enumeration and mip-chain enumeration both used
  `DDSCAPS_MIPMAP`, so the D3D7 wrapper could walk cube faces as if they
  were mip levels. The cube textures used by the Toy Soldiers hats had
  missing mip data and looked over-reflective.
- D3D7 `D3DTSS_TCI_CAMERASPACEREFLECTIONVECTOR` and cube-map orientation were
  investigated with a Direct3D7 probe. Simple face selection and the real room
  cube maps, sampled along the six axis directions, match the reference
  hardware closely. The badge/hat reflection mismatch is still open. A D3D9
  `D3DTOP_ADDSIGNED` stage-1 experiment was tried and rejected because it
  darkened the hats too much and removed the visible cube/badge contribution.
- The wrapper could try to upload a cube face whose mip object had become
  null. `BlitToD3D9CubeTexture` then called `Lock()` on null and the game
  crashed immediately after the D3D7 device was created.
- D7VK deliberately creates a windowed D3D9 device beneath D3D7 so Wine's
  DirectDraw code owns display-mode switching. On Wine's FSHack path, however,
  the Win32 client rectangle remains at the application mode (for example
  640x480) while the host X/Vulkan surface is the real monitor (for example
  3840x2160). D3D9 previously chose the Win32 client size for `dstRect`, so
  Cave drew a 640x480 image in the upper-left corner of a full-size swapchain.
  `Presenter::getCurrentSurfaceExtent()` now reads `currentExtent` from the Vulkan
  surface capabilities, and the D3D7 path expands the D3D9 presentation
  destination to that host extent using a centered contain fit. When host and
  Win32 sizes are equal the original path is unchanged.
- Direct3D7 indexed vertex-buffer draws can contain more index entries than
  D7VK's largest static index buffer, even though every individual index is
  16-bit. `DrawIndexedPrimitiveVB()` now splits those calls into smaller D3D9
  draws. Lists are split on primitive boundaries; triangle strips, fans and
  line strips reuse the required shared vertices so the primitive chain is not
  broken. GeForce256 Crystal Ball's castle models use such large triangle lists.
- An opt-in compatibility clear was added for Crystal Ball. When
  `D7VK_NV_AUTO_CLEAR_TARGET=1`, D3D7 `BeginScene()` clears the current render
  target black before the application starts drawing. Crystal Ball blends and
  tumbles transparent effects over the previous target; without the clear the
  product result retains old-frame residue. The knob is disabled unless the
  product profile requests it.
- GeForce256 Launch Demos probe the alternate DirectDraw module name
  `ddraw_.dll` before normal `ddraw.dll`. D7VK's upstream proxy discovery also
  loads `ddraw_.dll`, so installing D7VK under both names made the DirectDraw
  module proxy itself. `GetProxiedDDrawModule()` now reads the basename of the
  module that contains it: when D7VK itself is named `ddraw_.dll`, it skips the
  self-proxy load and uses Wine's DirectDraw module underneath. This is why the
  Launch Demos runtime can install the same D7VK binary as both `ddraw.dll` and
  `ddraw_.dll`.

- GeForce2 Toy Soldiers `setup_fullscreen.txt` uses a flippable primary surface
  with attached back buffers. A `DDraw7Surface` constructor cached the next
  flippable surface by calling `EnumAttachedSurfaces()`, and that enumeration
  wrapped every attached surface. A primary and a back buffer attached to each
  other could then construct each other repeatedly until the 32-bit process
  stack overflowed. `DDraw7Surface` now keeps a proxy-surface-to-wrapper map and
  all D7 creation paths (`CreateSurface`, `DuplicateSurface`, `EnumSurfaces`,
  `GetAttachedSurface`, `EnumAttachedSurfaces`, GDI/DC wrappers and cube faces)
  reuse the existing wrapper for the same proxy object. Registration happens at
  the start of the constructor, so the flippable chain can be cached without
  recursive wrapper construction. The map entry is removed from the destructor.
  This fixes the original fullscreen Toy Soldiers path on Wine's FSHack surface
  scaling; the accepted profile uses the shipped `setup_fullscreen.txt`, keeps
  FSHack on, and reports a stable 60fps on the current 1920x1080 desktop.

- The expected Wine monitor EDID fallback is logged at info level rather than
  product error level. Wine does not populate the Windows EDID registry value, so
  D7VK's WSI code normally receives an empty EDID and uses blank colorimetry. The
  return values and fallback behavior are unchanged; only the log severity
  changes.

The patch guards the cube paths, adds the D3D7 host-surface fit used by Cave,
splits oversized Direct3D7 indexed draws, adds the opt-in Crystal Ball render
clear, prevents D7VK from self-proxying when loaded as `ddraw_.dll`, keeps a
proxy-to-DDraw7Surface wrapper map for flippable attached-surface chains, and
keeps failure logging at debug level, so the normal product run is silent. The
oversized-index path, alternate-name proxy guard and wrapper cache are
unconditional because they restore paths upstream D7VK previously mishandled;
the black clear is title-scoped by the product profile knob.
