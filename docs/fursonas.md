# Mascots / fursonas for nv-legacy-toolchain

Two characters, proposed during a late-night conversation on 2026-12-01. Both are
described in enough detail to generate art from, and both are meant to live in the
same visual world so they can appear in one image together.

Naming notes:

* **PICA** — the magpie's genus is *Pica pica*, and `PICA` is also the name of the
  legacy software raster/blit engine in the old NVIDIA X driver / nouveau nv04
  paths, i.e. exactly the era this project exists to serve. If the name goes on a
  badge, double-check the PICA attribution against your own patch headers first;
  the pun is the whole point and it should be a true one.
* **UNCIA** — from *Panthera uncia*, snow leopard. Joking alternative name is
  **Zink**, because Zink (GL-on-Vulkan) is the sure-footed thing that walks
  terrain which looks un-walkable; use `Uncia` in docs so the character doesn't
  get confused with the driver it is named after in jest.

Shared continuity motif (put this in both, it is the project's actual subject):
**both animals wear something visibly mended** — a patch or darn in a slightly
different shade of the same material. A thing kept running after its original
part is gone, still recognisably itself. Also: neither character ever holds an
NVIDIA logo. Generated images mangle logos; use blank brackets and blank labels.

---

## 1. PICA — the magpie

**Species:** Eurasian magpie, *Pica pica*. Not a crow, not a raven: black-and-white
with a long stepped tail and blue-green structural sheen. Build: lean, upright,
quick, slightly too eager. Height ~1.6 m as an anthropomorphic character.

**Core idea:** the one who reads the machine code. Will not leave a dead binary
alone. Collects fragments — disassembly listings, old AGP cards, registry keys,
shader dumps — and has strong opinions about where each fragment goes.

**Canonical appearance**

| Element | Spec |
| --- | --- |
| Head / body plumage | deep matte black, near `#14161a`, with a broad white shoulder/belly panel at `#f2f3f0` (warm white, never pure `#ffffff`) |
| Sheen on wings, tail, nape | structural iridescence: teal `#1f6f7a` → bottle green `#2f7d32` → violet-blue `#39406e`, visible **only** at grazing angles; the rest of the coat stays flat black |
| Eye | very dark iris `#1b1d20`, hard round highlight, permanently slightly narrowed, head-on stare |
| Beak | slate grey-black `#2b2f33`, short and thick, a small chip in the upper mandible (repaired with a sliver of brass) |
| Legs / feet | scaly grey `#6f7175`, one talon missing a tip |
| Tail | long, stepped, white outer feathers; 3–4 feathers are a **different black** with a fainter green sheen — replaced over time |
| Age read | early grey at the nape, one white feather through the left eyebrow |

**Gear (this is what makes it identifiable at thumbnail size)**

1. **Satchel**, worn cross-body, overstuffed and badly organized: an old AGP
   graphics card sticking out of it (slot bracket visible, fan missing), a rolled
   printout of disassembly, a spray can of contact cleaner, a bent screwdriver.
   Satchel leather is bruised oxblood `#5a2f2c` with a **mended strap** in a
   lighter tan.
2. **One rumpled feather** standing up at the back of the head — permanently
   mussed from leaning too close to a CRT.
3. A **jeweller's loupe** on a cord around the neck, the lens cracked in one corner.
4. Ink smudge on the left wing-tip from handling listings.

**Signature details to include when there is room**

* A cache of small identical shiny objects (washers, solder blobs, rivets) arranged
  in a neat row, with one out of place — it will fix that later.
* A second, older satchel underneath the current one, falling apart, still in use.
* Standing on a warm heatsink as if it were a comfortable chair.

**Composition / pose options**

* *Working pose:* perched on a desk corner, head tilted 90 degrees, staring at a
  hex dump on a CRT, satchel open and spilling.
* *Portrait:* straight-on, one eye slightly narrowed, loupe in hand, tail
  sweeping the lower third of the frame.
* *Chibi/icon:* head-and-shoulders only, big beak, loupe around neck, satchel
  strap across the chest — reads well at 64 px.

**Prompt — long form**

> Anthropomorphic Eurasian magpie character, upright, lean build, matte black
> plumage with warm white shoulder and belly panels, teal-to-bottle-green
> iridescent sheen visible only on the wing and tail feathers at grazing angles,
> short thick slate-grey beak with a small brass repair at the tip, dark narrowed
> round-eyed stare, one white feather through the left eyebrow, one rumpled
> feather at the back of the head. Wearing an overstuffed cross-body oxblood
> leather satchel with a mended lighter-tan strap, an old AGP graphics card and a
> rolled disassembly printout sticking out of it, a jeweller's loupe on a cord
> around the neck with a cracked lens, ink smudge on one wing-tip. Perched on the
> edge of a cluttered workbench beside a glowing CRT, head tilted sideways,
> inspecting a hex dump. Dim workshop lighting, warm tungsten key light, cool
> screen glow as fill, shallow depth of field, painterly semi-realistic
> character-design illustration, three-quarter view, neutral dark background.

**Prompt — short tag form**

> fursona, anthropomorphic eurasian magpie, matte black and warm white plumage,
> teal green iridescent sheen, brass-repaired beak, jewellers loupe on cord,
> overstuffed oxblood leather satchel, AGP graphics card sticking out satchel,
> mended strap, ink stained wing, head tilted, hex dump on CRT, workbench,
> tungsten key light, cool screen glow, painterly character design, dark
> background

**Avoid:** crow/raven silhouette, all-black body, white eyes, pure-white feathers,
visible brand logos, techno armour, goggles, neon rim light, cartoon rubber-hose
style, extra wings growing out of the satchel.

---

## 2. UNCIA — the snow leopard

**Species:** snow leopard, *Panthera uncia*. Not a spotted leopard, not a cheetah:
smoky pale grey, faint rosettes, very thick fur, tail as long as the body, huge
wide paws. Build: broad-pawed, low-centred, quiet; noticeably heavier than the
magpie. Height ~1.7 m as an anthropomorphic character.

**Core idea:** the one who reads the terrain. Given a surface with no visible
route — an undocumented 2003 binary, a demo that requires extensions nobody
implements any more — finds a sequence of footholds that holds. Solitary, unhurried,
and hard to survey: you mostly know it is there from what it leaves behind.

**Canonical appearance**

| Element | Spec |
| --- | --- |
| Base coat | smoky blue-grey `#9aa3a8`, slightly warmer on the muzzle `#b6b2ac` |
| Under-fur / chest belly | pale cream `#e6e3da` |
| Rosettes | open, irregular, **not fully closed rings**, dark charcoal `#3a3f43`, low contrast so they read at a distance like a dithered pattern rather than spots |
| Face | short broad muzzle, high-set small round ears rimmed pale, thick ruff framing the face, faint dark tear-line from each eye |
| Eyes | pale grey-green `#8fa89b`, wide-set, calm, unblinking, no pupils shown at thumbnail size |
| Nose | dark slate with a pale ring |
| Paws | disproportionately large, wide, heavily furred on top and between the toes — snowshoe read, claws blunt |
| Tail | as long as the body, extremely thick, blunt dark tip; used as a blanket when resting |
| Throat | one small pale scar — the only character mark; it cannot roar, it chuffs |

**Gear (identifiability at thumbnail size)**

1. **Heavy knit scarf**, oatmeal/heather grey `#c9c4bb`, far too long, one end
   dragging; there is a **visible darn** in it at a different gauge than the rest
   of the knit. This is the single most important prop.
2. **Canvas messenger bag**, worn low, bulging with rolled topographic maps, a
   thermos, and a bundle of ribbon cables (the ribbon cables read as old IDE/pbus
   ribbon, which is the joke).
3. **Snow goggles pushed up on the forehead**, brass frames, one lens fogged.
4. A **headlamp / miner's lamp** clipped to the scarf, switched off in most shots
   so it can be lit in one shot and used as the "diagnostics build" variant.

**Signature details to include when there is room**

* Paw prints that resolve, one step at a time, into a wireframe mesh — the
  footholds becoming topology.
* Sitting with the tail wrapped fully around the front paws and over the muzzle.
* Never mid-leap in official art: it takes the slow route and it is right.

**Composition / pose options**

* *Ridge pose:* standing on a rock ledge at three-quarter rear, head turned to
  camera, tail in the wind, sparse wind-carved snowfield behind, tiny figure in a
  big frame.
* *Working pose:* crouched, one huge paw resting on a floating fragment of
  wireframe terrain, headlamp on, examining it.
* *Portrait / icon:* face and ruff only, goggles on forehead, scarf filling the
  lower frame — reads well at 64 px.

**Prompt — long form**

> Anthropomorphic snow leopard character, upright but low-centred and broad,
> very thick smoky blue-grey fur with pale cream chest and belly, open irregular
> low-contrast rosettes in charcoal that read like a dithered pattern, short
> broad muzzle, thick facial ruff, small high-set round ears, pale grey-green
> calm unblinking eyes, disproportionately large wide furred paws, an extremely
> thick tail as long as the body with a blunt dark tip, curled around the feet
> like a blanket. Wearing a too-long heather grey knit scarf with a visibly
> different-gauge darn in it, brass-framed snow goggles pushed up onto the
> forehead, a canvas messenger bag worn low holding rolled maps and flat grey
> ribbon cables. Standing on a wind-carved rock ledge above a wireframe mesh
> terrain fragment, overcast alpine light, cold diffuse key with a faint warm
> rim from a low sun, fine blowing snow, painterly semi-realistic character
> design illustration, restrained palette, neutral pale background.

**Prompt — short tag form**

> fursona, anthropomorphic snow leopard, smoky blue-grey thick fur, pale cream
> chest, open irregular rosettes low contrast dithered look, thick facial ruff,
> pale grey-green eyes, huge wide furred paws, very long thick tail wrapped
> around body, too-long heather grey knit scarf with visible darn, brass snow
> goggles on forehead, canvas messenger bag, ribbon cables, alpine rock ledge,
> wind blown snow, overcast cold diffuse light, faint warm rim, painterly
> character design, restrained palette

**Avoid:** bright black-on-yellow leopard spots, cheetah tear-mark-only face, thin
long tail, sleek athletic build, mid-air leaping pose, jungle/tropical setting,
sunglasses instead of goggles, visible brand logos, orange or amber fur tones.

---

## Drawing the two together

* Scale: Uncia roughly one head taller than Pica; Pica is all angles and
  movement, Uncia is mass and stillness. The contrast is the point.
* Palette rule: PICA owns **black + white + green/teal**; UNCIA owns **grey +
  cream + pale blue-green**. Do not let either borrow the other's accent.
* Shared lighting: cold ambient, one warm practical light (CRT glow for Pica,
  headlamp or low sun for Uncia). Same practical-light logic makes a two-character
  image coherent.
* Suggested relationship read: not friends-in-a-vacuum. One disassembles, one
  traverses. Pica brings the recovered fragment; Uncia decides where the next
  foot goes.
* Emblem variant: magpie head in profile left, leopard head in profile right,
  mirrored, inside a hexagon with a blank nameplate — works as a single-colour
  line mark for `docs/` and the `run.sh` banner.

## Style lock (repeat verbatim at the end of every generation)

> painterly semi-realistic character design illustration, soft matte finish,
> limited palette, no visible brand marks, plain dark background for Pica, plain
> pale background for Uncia, single character, no text
