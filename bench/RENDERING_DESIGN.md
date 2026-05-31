# Rendering PolyPlus art at world scale — design notes

Design discussion + decisions for rendering a RimWorld-scale world built from
PolyPlus art. This is the *reasoning* companion to [README.md](README.md) (which
is just how to run the benchmark). It captures the question, the dead ends, the
measured results, and the architecture we landed on — refined by what the
benchmark taught us.

> Scope: this is about the **runtime renderer** for the actual game, not the
> PolyPlus editor. The findings are at the `RenderingServer` level, so they
> transfer whether the final renderer is driven from GDScript (Nova-Centauri) or
> Rust (the performance-focused NC-AI / eldaria projects). The benchmark lives
> here because this is where PolyPlus and `PolyPlusArt` already exist.
>
> **Renderer:** the project now uses the **Mobile** renderer (Vulkan), switched
> from GL Compatibility after the comparison in §11. The architecture is
> renderer-agnostic — only the `project.godot` flag changed. Older measurements
> in §7/§10 were taken on Compatibility and still hold *as Compatibility numbers*;
> §11 has the Mobile-vs-Compatibility data.

---

## 1. The question

The world is RimWorld-like: a grid of ~250×250 ≈ **62,500 tiles**, plus
vegetation, items, and creatures. Each art piece is a PolyPlus mesh of **~50
triangles with individual vertex colours**. The worry: won't 62k × 50 triangles
(~3M+) crush performance? And should we instead render each tile as a flat quad
and reconstruct the look with a shader?

Short answer, established by measurement: **the triangle count is a non-issue;
the original quad-shader idea solves the wrong problem.** What actually matters is
draw calls and overdraw. The rest of this doc explains why and what to build.

---

## 2. Decisions (TL;DR)

1. **Don't render one `Polygon2D` per tile.** That's fine for authoring and a
   handful of hero objects, but it produces one draw call per visible tile and
   pays CPU per node — it falls off a cliff in the thousands.
2. **Render each layer as `MultiMeshInstance2D`s, one per art type**, feeding
   meshes converted from `PolyPlusArt`. Draw calls collapse to ~the number of art
   types, constant regardless of tile count.
3. **Keep the native ~50-triangle vertex-coloured mesh.** Do **not** bake to a
   texture atlas as the default. The triangles are effectively free, and native
   geometry is what makes animation, wind, shadows, and zoom-in crispness work.
4. **A baked atlas is a narrow optimization**, justified only for the *static
   terrain floor* (mip-filtered far zoom) or very weak hardware — not a
   world-wide default. See §6.
5. **Everything dynamic is transform-only or shader-driven**, which is exactly
   what MultiMesh is good at. No bones, no physics (per the game design). See §8.

---

## 3. How PolyPlus fits in

`PolyPlusArt` (`../addons/polygon_2d_plus/nodes/poly_plus_art.gd`) is the
authoritative, resolution-independent art data, serialized as a `.tres`:

- `polygon` — `PackedVector2Array` of vertices (in a `frame_size` box, default 128)
- `vertex_colors` — `PackedColorArray`, parallel to `polygon` (this is the art's colour)
- `uv` — `PackedVector2Array`, parallel
- `blender_layer` — `Array[PackedInt32Array]`, each entry a 3-vertex triangle
- `polygon_layers` — `Array[PackedInt32Array]`, each an N-vertex closed outline
- plus authoring-only state (`mirror_*`, `locked_verts`, `vertex_pairs`,
  layer names/groups) that is irrelevant at render time — it's already resolved
  into the arrays above.

Today, `PolyPlusInstance` (`extends Polygon2D`) copies those arrays onto a
`Polygon2D` per art piece. That's the authoring/preview path and the thing we are
**not** using for the world.

The runtime bridge is **`PolyPlusArt → ArrayMesh`** —
[poly_art_to_mesh.gd](poly_art_to_mesh.gd) — which is reusable game code, not
benchmark scaffolding (nothing in the project built meshes before). It produces a
2D `ArrayMesh` (`PRIMITIVE_TRIANGLES`) with:

- `ARRAY_VERTEX` ← `polygon`
- `ARRAY_COLOR` ← `vertex_colors` (the authored colour rides on the mesh)
- `ARRAY_TEX_UV` ← `uv`
- `ARRAY_INDEX` ← `blender_layer` triangles ++ each `polygon_layers` outline
  triangulated via `Geometry2D.triangulate_polygon`

That `ArrayMesh` is what feeds the MultiMeshes. **`PolyPlusArt` stays the single
source of truth; the converter is the only coupling point** between authoring and
the performance renderer.

Key consequence of vertex colours on the mesh: the canvas pipeline computes
`final = mesh_vertex_colour × instance_colour × modulate`. So a per-instance
colour both **tints** a tile and — set to black — **flattens** it (used for
shadows, §8.3).

---

## 4. The core constraint: what a MultiMesh can and can't do

A `MultiMeshInstance2D` renders **one shared mesh** instanced N times. Per
instance you get exactly **three levers**:

| lever | type | enable | notes |
|---|---|---|---|
| `transform` | `Transform2D` | always | translate / rotate / **non-uniform scale (squash)** / skew |
| `color` | one `Color` | `use_colors` | a single modulate tint per instance |
| `custom_data` | one `vec4` | `use_custom_data` | arbitrary per-instance data for the shader |

That's the whole budget. **Anything dynamic must be expressible through those
three feeding a shader — and a shader can only deform geometry that actually
exists.** That single sentence decides most of the architecture below: it's why
wind needs real triangles, why a single colour can't paint a multi-coloured pawn,
and why a baked-flat-quad atlas can't animate.

Two GLES3 specifics we hit and verified:

- **`INSTANCE_CUSTOM` is readable only in `vertex()`, not `fragment()`** under the
  Compatibility renderer. Read it in the vertex stage and forward via a `varying`
  (see [atlas_quad.gdshader](atlas_quad.gdshader)).
- **MultiMesh2D has no per-instance frustum culling.** It transforms *every*
  instance every frame even when most are off-screen (the benchmark shows native
  `near ≈ far` fps and identical primitive counts). Implication: **chunk large
  static layers spatially** (per-region MultiMeshes) so you can cull whole chunks,
  and so you can update one region without re-touching the rest.

---

## 5. Why the triangle worry was misattributed

In 2D the dominant cost is **fill rate × overdraw** (fragments shaded × how many
layers stack per pixel), not triangle count. A 50-triangle silhouette and a
2-triangle quad covering the same footprint shade the **same pixels** → identical
fill cost. The GPU rasterizes 50 tiny triangles essentially for free.

So the original "render a quad and rebuild the colours in a shader" idea:

- The 50→2 triangle reduction saves time that was already ~zero.
- A fragment shader reconstructing 50 triangles of vertex-colour gradient would
  do *software rasterization per pixel* — **more** expensive than the hardware
  rasterizer it replaces.
- And it wouldn't fix draw calls at all unless combined with batching.

The real enemy at world scale is **draw calls + per-node CPU cost** (the
Polygon2D-per-tile failure mode) and **overdraw** (stacked transparent layers).
MultiMesh fixes the first; overdraw is a budget you manage by layer count and
alpha, independent of triangles.

---

## 6. Native mesh vs baked atlas — the real tradeoff

Both are MultiMesh approaches; they differ in what the shared mesh *is*:

- **Native:** the actual ~50-tri vertex-coloured `ArrayMesh`. One MultiMesh per
  art type (meshes differ, so they can't share one). Draw calls ≈ art types.
- **Atlas:** bake each art once into a mipmapped texture atlas; draw all tiles as
  a shared **quad** that picks its atlas cell via `INSTANCE_CUSTOM`. Draw calls ≈
  1 per layer. See [atlas_baker.gd](atlas_baker.gd) + [atlas_quad.gdshader](atlas_quad.gdshader).

The benchmark (§7) shows atlas is **~5× faster** than native. So why is native the
default?

**Because that 5× is headroom you can't spend.** Both modes run at *hundreds to
thousands* of fps at 120k tiles — 10–50× over any 60 fps target. Above the
monitor refresh, extra fps is invisible margin. Optimizing a number already 20×
past the bar is the wrong axis. The benchmark's real result is "the simple
approach clears the bar with enormous room," which **frees** us to choose on other
axes:

What native gives that atlas can't:

- **Resolution independence.** Vertex-colour meshes are crisp at any zoom. A baked
  atlas locks texel density (zoom past it → blur). You zoom *in* on a RimWorld-like
  to read pawns/items — native stays sharp for free.
- **Geometric animation.** A vertex shader can bend real triangles (wind, squash).
  A flat quad has 4 corners — it shears like cardboard. (§8.2)
- **The colour-multiply tricks.** Per-vertex colour + per-instance tint enables
  free flat shadows (§8.3) and per-region tinting on real geometry.
- **No bake pipeline.** Atlas needs SubViewport rendering, packing, mip
  generation, gutter/bleed management, max-texture-size limits, and a **re-bake
  whenever art changes** — real complexity and a class of bugs native simply
  doesn't have.

So **atlas earns its place only on layers that are static, non-deforming, and
rarely zoomed into** — i.e. the **terrain floor**, where mips also genuinely help
far-zoom minification (vs sub-pixel-triangle shimmer in native). Or as a blanket
choice if you ship to much weaker GPUs than the test machine. Everywhere else,
native wins on capability, not speed.

---

## 7. Measured results

Stock **Godot 4.6.2**, **GL Compatibility (GLES3)**, **RTX 4060 Ti**. Two sweeps
32 min apart agreed tightly → reproducible. "Far zoom" = the whole map on screen
(the stress case). Full data: `user://nc_bench/results.csv`.

| tiles | baseline (Polygon2D/tile) | native MultiMesh | atlas |
|---|---|---|---|
| 10k | 42–44 fps · **10,002** draw calls | ~1300 fps · **26** dc | ~4000 fps · **3** dc |
| 30k | 21–22 fps · **20,002** draw calls | ~2200 fps · 26 dc | ~4000 fps · 3 dc |
| 60k | (cap artifact) | ~1290 fps · 2.9M tris · 26 dc | ~4000 fps · 3 dc |
| 120k | (cap artifact) | **688 fps · 5.8M tris** · 26 dc | ~3300 fps · 0.24M tris · 3 dc |

Reading it:

- **Triangles are free.** Native pushes 5.8M triangles (120k × ~48) at 688 fps.
  Extrapolating `fps ≈ 80M/count`: the real ~62k single layer ≈ **~1280 fps**, a
  4-layer ~250k world ≈ **~320 fps** — still 5× over target.
- **Draw calls are the whole story.** Baseline draw calls = tile count and fps
  collapses (42→21). Native holds **26, flat**, from 10k to 120k.
- **Don't misread two artifacts:** baseline's 60k/120k "far" rows show high fps /
  2 draw calls only because Polygon2D mode is capped at 20k nodes and the camera
  centres off the built block — the honest baseline numbers are 10k/30k far. And
  native's 10k row is noisy (first sample after a heavy mode teardown).

Caveats that bound these numbers:

- **Overdraw is under-stressed.** Tiles barely overlap and there's a single layer,
  so these fps are an **optimistic per-layer ceiling**. A real terrain + shadow +
  veg + creature stack with alpha will be lower.
- **No per-instance culling** (native `near ≈ far`) → all instances cost every
  frame → chunk for very large maps.

---

## 8. The dynamic layers

The game's animation is deliberately simple — **translate / rotate / squash, no
bones, no physics** — which is precisely the MultiMesh sweet spot. Each dynamic
layer is still "native mesh in a per-type MultiMesh," differing only in *which
lever* drives the motion.

### 8.1 Creatures — transform-only

Translate/rotate/squash map one-to-one onto a per-instance `Transform2D`:
translate → origin, rotate → basis, **squash/stretch → non-uniform scale**.
Author the art with its **origin at the feet** so a Y-scale squashes from the
ground up, not the centre. "Animating" a creature is just recomputing its
`Transform2D` from game state each frame.

- **Native MultiMesh per species** (or per part). Hundreds of creatures, so perf
  never forces atlas; native is chosen for zoom-in quality and pipeline
  uniformity. (Plain nodes also work at these counts — pick on ergonomics.)
- **Keep movers in a dedicated buffer**, never mixed into the 62k static terrain:
  changing any instance re-uploads that MultiMesh's *whole* buffer. Measured (§10):
  ≤1k movers ≈ ≤0.43 ms/frame (negligible); it only becomes the dominant cost past
  ~2k simultaneous movers.
- **Multi-region colour** (skin / hair / apparel): one instance `color` can't
  paint multiple regions of one mesh. Use **per-part MultiMeshes** (body, head,
  each apparel layer — one instance per pawn in each, each with its own instance
  colour), the way RimWorld layers pawn sprites. Or bake colours into vertices if
  per-pawn dyeing isn't needed.

> Note: an earlier version of this discussion said animated creatures must be
> individual rigged nodes — that assumed skeletal animation. With transform-only
> animation that's wrong; they fit MultiMesh cleanly.

### 8.2 Vegetation — wind via vertex shader

Wind is a `canvas_item` **vertex** shader swaying the top while anchoring the
base: displace `VERTEX` by `sin(TIME + phase) · f(VERTEX.y)`, with a **per-instance
`phase` from `INSTANCE_CUSTOM`** so plants don't move in lockstep.

- One MultiMesh, thousands of plants, **one draw call**, **zero per-frame CPU
  cost** — the buffer is built once and the GPU animates it every frame.
- **Requires native geometry.** The shader bends the real 50-tri silhouette into a
  natural arc. A baked atlas quad can only shear its 4 corners → cardboard. This
  is the clearest case where atlas actively fails and the "wasted" triangles are
  exactly what makes the effect work. Vertex shading is cheap (a couple of `sin()`
  on top of 5.8M-verts-at-688fps headroom is nothing).

### 8.3 Shadows — sheared silhouette, RimWorld-style

Simple angular shadows = a flat, dark, sheared copy of the silhouette offset by a
global sun angle. Cheap and elegant here:

- A **parallel shadow MultiMesh per caster layer**, drawn between terrain and
  entities (z: terrain → shadows → entities).
- Each shadow instance = the caster's transform composed with a **global shear**
  (`Transform2D` skew from the sun direction), with per-instance **colour
  `(0,0,0,~0.4)`**. Because `final = vertex_colour × instance_colour`, black
  collapses any vertex-coloured mesh to flat transparent black — **the same native
  mesh is its own shadow**, no separate asset.
- For moving casters, derive the shadow from **translation + facing only, ignoring
  the squash scale**, so the shadow stays grounded while the body bobs. Static
  trees → static shadow buffer. Cost: **+1 draw call per caster layer**, plus one
  semi-transparent overdraw layer (watch this, not the triangles).

---

## 9. The refined per-layer architecture

The dynamic side collapses into one uniform pattern:

> **native mesh → per-type MultiMesh → animated by per-instance `Transform2D`
> (creatures) and/or a vertex shader (veg wind) → tint via `color`, phase/variation
> via `INSTANCE_CUSTOM` → a dedicated buffer per dynamic layer, separate from the
> static terrain.**

| layer | count | dynamics | rendering | buffer |
|---|---|---|---|---|
| **Terrain** | ~62k | none | atlas candidate, **or** chunked native | build-once, static |
| **Vegetation** | thousands | wind (vertex shader) | native MultiMesh | static, GPU-animated |
| **Creatures** | hundreds | translate/rotate/squash | native MultiMesh per species/part | updated per frame |
| **Shadows** | = casters | sheared by sun angle | native MultiMesh, black instance colour | follows its caster |

Atlas shrinks to "maybe just the terrain floor." Everything that moves, bends, or
reuses a silhouette is native MultiMesh. The no-bones constraint is what makes
this line up so cleanly — it keeps every dynamic effect inside the three
per-instance levers.

General rules that fell out of all this:

- **Separate static from dynamic buffers** (terrain never re-uploads; movers live
  in small dedicated buffers).
- **Chunk very large static layers spatially** (no per-instance culling).
- **Budget overdraw, not triangles** — keep transparent layers (shadows, alpha
  veg) thin.
- **`PolyPlusArt` stays authoritative**; only `poly_art_to_mesh.gd` couples it to
  the renderer.

---

## 10. Measured: overdraw + buffer churn (world mode)

The two things the single-layer sweep couldn't show are now measured by **mode 4
(world)** — a realistic stack of static terrain + sheared shadows + wind-shader
vegetation + moving creatures, all native MultiMeshes. Same machine, 30k terrain +
30k veg at normal-play zoom (~24 px/tile). Full data: `user://nc_bench/world_results.csv`.

**Combined overdraw — each stacked layer adds ~0.33–0.39 ms:**

| layers | fps / ms |
|---|---|
| terrain | 2675 / 0.37 |
| + vegetation (wind) | 1395 / 0.72 |
| + shadows | 951 / 1.05 |
| + 1k moving creatures | 696 / 1.44 |

So the single-layer numbers in §7 *were* an optimistic ceiling — but the full
populated 4-layer world still runs at **1.44 ms / 696 fps**, ~10× over a 60 fps
target. Overdraw is real, modest, and linear in layer count at play zoom. The
shadow layer (+0.33 ms) is almost pure overdraw — 30k extra transparent sheared
silhouettes — which sets the price of the shadow pass.

**Buffer churn — static creatures are free; only motion costs (≈ linear):**

| moving creatures | static fps | moving fps | churn |
|---|---|---|---|
| 500 | 940 | 945 | ~0 ms |
| 1000 | 943 | 673 | +0.43 ms |
| 2000 | 921 | 404 | +1.39 ms |
| 5000 | 876 | 177 | +4.50 ms |

Static creatures barely move the number (876 fps at 5000 static ≈ 885 at 0) — the
cost is the **motion**, i.e. re-transforming each mover's instance (plus its
shadow) every frame and re-uploading the buffer. It's **negligible at
RimWorld-realistic counts (≤1k movers ⇒ ≤0.43 ms)** and only becomes the dominant
cost past ~2k. Two things make even that conservative: this is the GDScript
rewrite loop (the Rust layer would shrink the CPU half), and each mover here also
updates a shadow (skip/throttle shadows and churn ~halves).

**Net:** both numbers the architecture rested on are now confirmed comfortable.
The one knob to respect is keeping movers in their own small buffer (done) so the
62k static terrain never re-uploads.

Still single-machine and one density/zoom — re-run mode 4 on weaker target
hardware and at your real veg/creature densities to confirm the margins hold.

---

## 11. Renderer choice: Mobile (switched from GL Compatibility)

All the §7/§10 numbers were taken on **GL Compatibility** (GLES3), originally
chosen for lowest overhead + web export + (assumed) parity. Two things forced a
revisit: web export was ruled out for this game, and a survey of Godot 4.4–4.6
surfaced real Compatibility gaps. Net result: **the project now uses the Mobile
renderer (Vulkan).** Same architecture — only the `project.godot` flag changed.

**What Compatibility lacks vs Mobile/Forward+ (4.4–4.6):**

- **No 2D MSAA / FXAA / SMAA** — our hard-edged polygon art (rotating creatures,
  non-integer zoom) has no hardware AA on Compatibility; only supersampling.
- **No compute shaders** (OpenGL 3.3) — so **no `GPUParticles2D`** (CPU particles
  only) and no GPU culling/animation.
- **`INSTANCE_CUSTOM` is 16-bit half-float** on Compatibility (32-bit on Mobile) —
  fine for our smooth UV/phase use, but can't pack precise discrete data.
- **Stencil buffer (4.5)** is partial/uncertain on GLES3 — relevant if fog-of-war
  ever uses stencil.
- (Glow is *not* a gap — it was added to Compatibility in 4.3 and improved in 4.6.
  The addon README's "No glow" line was stale.)

**Measured Compatibility vs Mobile (same RTX 4060 Ti, identical scenes):**

| scenario | Compatibility | Mobile | Mobile + 4× MSAA |
|---|---|---|---|
| **Full populated world, 1k movers** | 616 fps | **836 fps** | 861 fps |
| Buffer churn @1k movers (moving−static) | +0.38 ms | **+0.13 ms** | +0.08 ms |
| Native mode @120k far | 703 fps | 759 fps | 621 fps |
| Terrain-only (light) | 2701 fps | 1876 fps | 1819 fps |
| Atlas @120k far | 3563 fps | 2316 fps | 2304 fps |
| video / texture mem | ~32 / 8 MB | ~41 / 6 MB | ~54 / 19 MB |

Reading it: **Mobile wins where the real game lives** — the populated, *moving*
world (~35% faster), because Vulkan's buffer-upload path makes the per-frame
mover churn **~3× cheaper**. Crucially, **4× MSAA is nearly free** in that scene
(within noise at play zoom; the ~18–24% cost only shows in the synthetic
pure-native far-zoom test) — so you get crisp anti-aliased rotating creatures at
no practical cost. Compatibility only wins on *light/static* scenes
(terrain-only, atlas) where its lower baseline overhead shows — scenes you're
nowhere near being bottlenecked by.

**Decision:** Mobile. Faster on the dynamic real-game workload, MSAA effectively
free for the edge quality we want, plus the feature set (particles, compute,
stencil, 32-bit custom data) Compatibility can't offer — at the cost of ~+10 MB
VRAM and a Vulkan-class hardware floor (fine: Windows target, no web). Compute +
indirect-draw MultiMesh (4.4) are now *available* as future levers (GPU culling
of the static terrain, GPU-side mover transforms) but **not needed** at measured
scale. The bench labels every CSV row with `renderer` + `msaa`; run
`--rendering-method gl_compatibility -- sweep` to reproduce the Compatibility side.

---

## 12. The bench files

| file | role |
|---|---|
| [art_gen.gd](art_gen.gd) | generates faithful `PolyPlusArt` (~50 tris, per-vertex colours) |
| [poly_art_to_mesh.gd](poly_art_to_mesh.gd) | `PolyPlusArt → ArrayMesh` — **reusable runtime code** |
| [atlas_baker.gd](atlas_baker.gd) + [atlas_quad.gdshader](atlas_quad.gdshader) | bake meshes → mipmapped atlas + quad material (the atlas tier) |
| [world_scene.gd](world_scene.gd) + [wind.gdshader](wind.gdshader) | mode 4: layered terrain / shadows / wind-veg / moving creatures |
| [humanoid_gen.gd](humanoid_gen.gd) + [character_assembler.gd](character_assembler.gd) + [eye.gdshader](eye.gdshader) | mode 5: recolourable characters (skin/hair tone + animated eyes) — see below |
| [bench_root.gd](bench_root.gd) | harness: 5 modes, layout, camera, sweeps |
| [hud.gd](hud.gd) | perf readout (also feeds the CSV) |
| [bench.tscn](bench.tscn) | scene; run with F6, or `-- sweep` for batch |
| [README.md](README.md) | how to run + controls |

## 13. Characters (skin tone + animated eyes)

RimWorld-style runtime recolour (skin/hair) and animated eyes (gaze/blink/iris)
are built on this same per-part-MultiMesh architecture — skin tone is just a flat
`instance.color` sampled at spawn; eyes are the one part that needs a shader.
Full design, data model, authoring UI, and how to run **bench mode 5** are in
[CHARACTER_COLOR_DESIGN.md](CHARACTER_COLOR_DESIGN.md). The runtime bridge there
(`poly_art_to_mesh.gd build_render_plan` → `character_assembler.gd`) is a superset
of the converter above: an art with no `regions` still yields a single native part.
