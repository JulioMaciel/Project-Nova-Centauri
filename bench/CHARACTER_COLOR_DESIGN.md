# Character colour & animated eyes — design notes

Companion to [RENDERING_DESIGN.md](RENDERING_DESIGN.md). That doc settled how the
*world* renders (MultiMesh per art type). This one covers **recolourable
characters** — RimWorld-style runtime skin tone / hair / apparel, plus **animated
eyes** (gaze + blink + iris colour) — built on the same per-part-MultiMesh
architecture and the same three per-instance levers (`transform`, `color`,
`custom_data`).

> Scope: the runtime construct + the authoring data that feeds it. Like the rest
> of `bench/`, the renderer code is `RenderingServer`-level and transfers to the
> Rust projects; only `PolyPlusArt` / the editor are GDScript-specific.

---

## 1. The one insight

**Eyes and skin tone are the same problem:** *per-character runtime recolour of
named regions, constrained to authored limits.* So they're one feature, not two.
A clean split falls out of the MultiMesh constraint (one shared mesh, per-instance
you get only transform + one colour + one vec4):

| region | per-pawn variation | renders as |
|---|---|---|
| **Skin** | one flat tone from a melanin gradient | tint part — `instance.color` |
| **Hair / Apparel** | one flat colour from a palette / HSV box | tint part — `instance.color` |
| **Eyes** | gaze (2D) + blink + iris colour | **one masked eye part** — `custom_data` + shader |

RimWorld skin is a single flat multiply per pawn — the gradient is the *space* of
allowed tones, each pawn picks one point. So skin/hair/apparel need **no shader**:
a flat colour sampled at spawn into a per-part MultiMesh's `instance.color`. The
**eye** is the only part needing a shader, because it carries *both* per-pawn
multi-region colour (white sclera / coloured iris / dark pupil — one
`instance.color` can't paint three) *and* animation.

---

## 2. Decisions locked

1. **Regions = named layers.** A region binds an existing PolyPlus layer (by
   name) to one of the art's **roles**. No new vertex-selection system — reuse the
   layer model the editor already has.
2. **Roles are customizable, defined per `PolyPlusArt`.** Each art declares its
   own role list (a humanoid: skin/hair + eye roles; a plant: leaf/stem/flower).
   The Region inspector only offers that art's roles, so **"Eye" never appears on
   a plant** — restriction is inherent (the art's role list *is* its allow-list).
   A role = `name` + **behavior** + colour **rule**; rules live on the role
   (shared by every layer tagged with it), so they ride on the art.
3. **Behavior is a fixed, code-backed vocabulary.** A role can be *named* anything
   but must *behave* as one the renderer implements: **Tint** (flat recolour
   region — skin/hair/leaf/…, add as many as you like, pure data) or the built-in
   **Eye** family (sclera/iris/pupil/eyelid). A genuinely new *animated* behavior
   needs shader+code. STATIC = a layer with no role (baked).
4. **Eyes = one masked-shader part (option A).** the eye-behavior layers fold into
   a single MultiMesh; a per-vertex mask says which sub-region is which;
   `custom_data` drives gaze/blink/iris per pawn. One draw call per species.

The mask-channel risk from the planning discussion is **retired**: the eye mesh
is untextured, so its `UV` is free — the mask rides in **`UV.x`**, which every
canvas shader can read. No reliance on `UV2`/`CUSTOM0` whose 2D-pipeline support
was uncertain.

---

## 3. The data model (Phase 1)

- [`poly_plus_role_def.gd`](../addons/polygon_2d_plus/nodes/poly_plus_role_def.gd)
  — `PolyPlusRoleDef`: `name` + `behavior` (TINT / EYE_SCLERA / EYE_IRIS /
  EYE_PUPIL / EYE_EYELID) + `rule`. Statics map behavior → renderer path
  (`is_eye` / `is_tint` / `eye_mask_id`).
- [`poly_plus_color_rule.gd`](../addons/polygon_2d_plus/nodes/poly_plus_color_rule.gd)
  — `PolyPlusColorRule`: `kind` ∈ {FIXED, GRADIENT, PALETTE, HSV_RANGE} + the
  authored range. `sample(t)` resolves a 0..1 param to a concrete in-range colour;
  `to_palette_texture()` bakes the iris palette for the shader.
- [`poly_plus_region.gd`](../addons/polygon_2d_plus/nodes/poly_plus_region.gd)
  — `PolyPlusRegion`: thin — `layer_kind` + `layer_name` (binds by name → survives
  reorder/delete) + `role_name` (references one of the art's roles).
- `PolyPlusArt`: `roles: Array[PolyPlusRoleDef]` + `regions: Array[PolyPlusRegion]`,
  with `add_role`/`remove_role`/`rename_role`/`find_role`/`role_names` and
  `find_region`/`ensure_region`/`set_region_role`/`prune_orphan_regions`. Removing a
  role detaches its regions; renaming a layer/role keeps bindings valid.

## 4. Authoring UI (Phase 2)

The editor's right island gains two sections under the layer list
([floating_panels.gd](../addons/polygon_2d_plus/editor/floating_panels.gd)):
**ROLES** — this art's role list, `+` to add (Tint / Eye·sclera/iris/pupil/eyelid),
rename inline, `x` to remove; and **LAYER ROLE** — a dropdown assigning one of the
art's roles (or "none") to the active layer, with the role's **colour rule** editor
(fixed / gradient / palette / HSV) shown in place for Tint/Iris roles. Changes
persist to the `.tres` via the existing autosave path
([main_screen.gd](../addons/polygon_2d_plus/editor/main_screen.gd)
`_on_region_edited`); rename/delete keep bindings synced.

> Limitation: role/region edits aren't on the custom undo stack yet (they
> autosave). And this UI is addon-only — no C++ counterpart on the custom build,
> so authoring happens in the GDScript editor. See [§7](#7-caveats).

## 5. Converter → render plan (Phase 3)

[`poly_art_to_mesh.gd`](poly_art_to_mesh.gd) `build_render_plan(art)` looks up each
region's role behaviour (`art.find_role(region.role_name).behavior`) and splits the
art into parts:
- **static** — every unroled triangle, baked colours (one part).
- **tint** — one part per Tint role (carries `role_name` = the per-pawn param key +
  the role's rule); keeps authored verts, recoloured by `instance.color`.
- **eye** — all Eye-behaviour triangles in one sub-mesh, each vertex's `UV.x` = its
  behaviour's mask (0 sclera, 1 iris, 2 pupil, 3 eyelid); the iris role's rule +
  name (`iris_param`) ride along for the palette + per-pawn index.

A plant art (only Tint roles, no Eye roles) yields no eye part — verified.

An art with no regions yields a single static part == the old `to_array_mesh()`,
so the plan is a strict superset.

## 6. Runtime + shader (Phase 4) and the bench (Phase 5)

- [`character_assembler.gd`](character_assembler.gd) builds one
  `MultiMeshInstance2D` per plan part: tint parts sample their rule into
  `instance.color` at spawn; the eye part gets [`eye.gdshader`](eye.gdshader) and
  per-pawn `custom_data = (gaze.x, gaze.y, blink, iris_coord)`. `update_eyes(dt)`
  drifts gaze + fires blinks and re-uploads **only** the eye buffer (the eye
  layer's churn cost).
- [`eye.gdshader`](eye.gdshader): vertex stage shifts iris+pupil by gaze and
  slides the eyelid down by blink; fragment recolours iris-masked verts from the
  palette. `INSTANCE_CUSTOM` read in `vertex()` → varyings (GLES3-safe, same as
  `atlas_quad.gdshader`).
- [`humanoid_gen.gd`](humanoid_gen.gd) builds a worked-example face (skin/hair +
  two eyes) tagged exactly as an artist would, for **bench mode 5** (`bench.tscn`,
  press **5**; `[` `]` step pawn count). Eyes animate live so you can eyeball
  gaze/blink and measure the eye-part churn vs. the static/tint parts.

**Measured:** _TBD — run mode 5 on the target machine and record fps / frame_ms
across `CHAR_PRESETS` (100→5000) here, the way §7/§10 of the rendering doc do._
Expectation from the architecture: tint parts are free (static buffers); the eye
part's cost is the per-frame `custom_data` re-upload, i.e. mover-churn-class
(≤1k pawns ⇒ sub-ms), and one extra draw call per part.

## 7. Caveats

- **Eyelid colour** is baked (in the eye part), so it doesn't track per-pawn skin
  tone. Fine for now; a production fix is an eyelid tint sub-part or sampling skin
  in the shader.
- **custom_data budget** is one vec4. Gaze(2) + blink(1) + iris(1) fills it; two
  eyes share gaze (realistic). Independent eyes / brow / more expression would
  need a second lever or the LOD-node path (option C).
- **Editor parity:** net-new addon feature, no C++ mirror — author regions in the
  GDScript editor. Revisit when the addon becomes the primary editor (port Phase 9).
