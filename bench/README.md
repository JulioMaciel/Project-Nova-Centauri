# PolyPlus rendering benchmark

A throwaway-but-reusable benchmark that answers: **how should a RimWorld-scale
world of ~50-triangle, vertex-coloured PolyPlus tiles be rendered?** It renders
the *same* tile layout four ways and reports draw calls / triangles / frame
time, so the cost of each approach is directly comparable on your hardware. The
project runs on the **Mobile** renderer (Vulkan); override per run with
`--rendering-method gl_compatibility|mobile|forward_plus` — every CSV row is
labeled with the active `renderer` + `msaa`. The reasoning + conclusions live in
[RENDERING_DESIGN.md](RENDERING_DESIGN.md) (renderer comparison in §11).

## Run it

Open the project in Godot 4.6.2 and run `res://bench/bench.tscn` (F6), **or**
from a terminal:

```
godot --path "<project>" res://bench/bench.tscn               # interactive
godot --path "<project>" res://bench/bench.tscn -- sweep      # ALL 4 modes → results.csv + world_results.csv
godot --path "<project>" res://bench/bench.tscn -- worldsweep # mode 4 only → world_results.csv

# renderer / MSAA comparison (rows are labeled by renderer + msaa):
godot --path "<project>" --rendering-method gl_compatibility res://bench/bench.tscn -- sweep
godot --path "<project>" --rendering-method mobile           res://bench/bench.tscn -- sweep msaa4x
```

Frame rate is uncapped (vsync off) so fps reflects real headroom, not the
monitor refresh.

## Controls

| key | action |
|---|---|
| `1` / `2` / `3` / `4` / `5` | mode: baseline / native MM / atlas MM / **world** / **characters** |
| `[` / `]` | step instance count (modes 1-3: 10k-120k · mode 5: 100-5000 pawns) |
| wheel, `+` / `-` | zoom (HUD shows effective on-screen tile px) |
| arrows | pan |
| `F` | run the **full** sweep (modes 1-3 then world) → `results.csv` + `world_results.csv` |
| **world mode:** `T` `G` `H` `C` | toggle terrain / vegetation / shadows / creatures |
| **world mode:** `M` | toggle creature motion (the buffer-churn cost) |
| **world mode:** `,` / `.` | step creature count (0 / 250 / 500 / 1k / 2k / 5k) |
| **world mode:** `V` | run the world sweep → `user://nc_bench/world_results.csv` |
| **characters mode:** `[` / `]` | step pawn count (100 / 500 / 1k / 2k / 5k); eyes animate live |

## The modes

- **1 baseline** — one `Polygon2D` per tile. The approach we're leaving; draw
  calls ≈ visible tiles. Hard-capped at 20k nodes (it crawls). *(See the cliff.)*
- **2 native MultiMesh** — one `MultiMeshInstance2D` per art type, native
  ~50-tri vertex-coloured mesh, per-instance transform + tint. **The recommended
  approach.** Draw calls ≈ art types.
- **3 atlas MultiMesh** — every art baked once into a mipmapped atlas; one
  `MultiMeshInstance2D` draws all tiles as quads, picking its atlas cell via
  `INSTANCE_CUSTOM`. Draw calls ≈ 1. The far-zoom / extreme-scale tier.
- **4 world** — the realistic layered scene: static terrain + sheared shadows +
  wind-shader vegetation + moving creatures, all native MultiMeshes. Toggle layers
  to read **overdraw** (frame-time delta per layer); toggle motion to read
  **buffer churn** (per-frame cost of re-transforming movers).
- **5 characters** — RimWorld-style recolourable pawns: a humanoid `PolyPlusArt`
  split by `build_render_plan` into per-role MultiMesh parts (skin/hair tint +
  one masked eye part). Per-pawn skin tone / hair / iris are sampled from authored
  colour rules; eyes animate (gaze/blink) via the eye shader's `custom_data`. See
  [CHARACTER_COLOR_DESIGN.md](CHARACTER_COLOR_DESIGN.md).

## What the pieces are

| file | role |
|---|---|
| `art_gen.gd` | generates faithful `PolyPlusArt` (≈50 tris, per-vertex colours) |
| `poly_art_to_mesh.gd` | `PolyPlusArt → ArrayMesh` — **reusable runtime code** for the real game |
| `atlas_baker.gd` + `atlas_quad.gdshader` | bake meshes → mipmapped atlas + quad material |
| `world_scene.gd` + `wind.gdshader` | layered world (mode 4): terrain/shadows/wind-veg/creatures |
| `humanoid_gen.gd` + `character_assembler.gd` + `eye.gdshader` | characters (mode 5): recolour + animated eyes |
| `bench_root.gd` | harness: shared assets/layout, camera, HUD, selection model, sweeps |
| `modes/bench_mode.gd` | base class for every mode: shared assets + grid maths + HUD interface |
| `modes/mode_{baseline,native,atlas,world,characters}.gd` + `.tscn` | one scene + script per mode, each `extends BenchMode` |
| `hud.gd` | perf readout (also feeds the CSV) |

## Reference results (RTX 4060 Ti, GL Compatibility, far zoom = whole map visible)

| tiles | baseline | native MM | atlas |
|---|---|---|---|
| 10k | 42 fps, 10,002 draw calls | 1325 fps, 26 dc | 4046 fps, 3 dc |
| 30k | 21 fps, 20,002 draw calls | 2229 fps, 26 dc | 4033 fps, 3 dc |
| 120k | (capped) | 688 fps, 5.8M tris, 26 dc | 3141 fps, 0.24M tris, 3 dc |

**Conclusions:** the ~50-triangle count is a non-issue — native MultiMesh pushes
5.8M triangles (120k × 48) at ~700 fps. Draw calls, not triangles, are what kill
the Polygon2D-per-tile baseline. Native MultiMesh per art type has enormous
headroom; the atlas tier is ~5× faster still (24× fewer vertices) but only
*needed* far beyond 120k instances or for clean far-zoom minification (mip
filtering vs sub-pixel-triangle shimmer — compare modes 2 vs 3 zoomed out).

## World mode results (same machine, 30k terrain + 30k veg, normal-play zoom ~24 px/tile)

**Overdraw** — each stacked layer adds ~0.33–0.39 ms:

| layers | fps / ms |
|---|---|
| terrain | 2675 / 0.37 |
| + vegetation (wind) | 1395 / 0.72 |
| + shadows | 951 / 1.05 |
| + 1k moving creatures | 696 / 1.44 |

**Buffer churn** — static creatures are free; only *motion* costs (≈ linear):

| moving creatures | static fps | moving fps | churn ms |
|---|---|---|---|
| 500 | 940 | 945 | ~0 |
| 1000 | 943 | 673 | +0.43 |
| 2000 | 921 | 404 | +1.39 |
| 5000 | 876 | 177 | +4.50 |

A full populated 4-layer world (30k terrain, 30k wind-veg, shadows, 1k movers) =
**1.44 ms / 696 fps**, ~10× over a 60 fps target. Churn is negligible at
RimWorld-realistic mover counts (≤1k) and only dominates past ~2k — and that's in
GDScript; the per-frame rewrite would shrink in the Rust layer.

> Note: `INSTANCE_CUSTOM` is only readable in `vertex()` under GLES3 canvas
> shaders, not `fragment()` — see `atlas_quad.gdshader`.
