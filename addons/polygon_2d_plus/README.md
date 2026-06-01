# Polygon2D+ GDScript addon for Project Nova-Centauri

This project ships a pure-GDScript editor addon at
[addons/polygon_2d_plus/](addons/polygon_2d_plus/) that provides a
dedicated **PolyPlus** main-screen tab (next to *2D / 3D / Script /
AssetLib*) for authoring `Polygon2D` art. It runs on stock Godot 4.6.2
— no custom engine build required.

**Enable the plugin** from *Project Settings → Plugins → Polygon2D+*,
or by editing [project.godot](project.godot):

```
[editor_plugins]

enabled=PackedStringArray("res://addons/polygon_2d_plus/plugin.cfg")
```

A new **PolyPlus** tab appears in the top tab bar. Art is authored as
standalone `PolyPlusArt` resources (`.tres` files): **left-click a
`PolyPlusArt` in the FileSystem dock** to open it in the PolyPlus tab.
Scene-tree clicks on a `PolyPlusInstance` follow its `art` ref into the
same editor path.

## Where everything lives

```
addons/polygon_2d_plus/
├── plugin.cfg                           # EditorPlugin registration
├── plugin.gd                            # @tool extends EditorPlugin — main entry
├── poly_layer_border.gd                 # border tessellator (miter outward stroke + Blender silhouette) — shared editor + runtime
├── nodes/
│   ├── poly_plus_art.gd                 # Resource class — authoritative art data (geometry, layers, regions, layer_borders)
│   ├── poly_plus_instance.gd            # @tool extends Polygon2D — simple preview renderer (fill only; no borders)
│   ├── poly_plus_layer_border.gd        # Resource — per-layer external border (enabled / width / colour), bound by name
│   ├── poly_plus_region.gd              # Resource — binds a named layer to a runtime-colour role
│   ├── poly_plus_role_def.gd            # Resource — a runtime-colour role (tint / eye behaviours + rule)
│   └── poly_plus_color_rule.gd          # Resource — colour constraint for a role (fixed / gradient / palette / hsv)
└── editor/
    ├── main_screen.gd                   # PolyPlus tab Control: toolbar + canvas + status bar
    ├── canvas_view.gd                   # pan / zoom / grid / frame / draw / input pipeline
    ├── canvas_view_state.gd             # per-frame canvas transform state container
    ├── canvas_hit_tester.gd             # closest vertex / edge / face queries under cursor
    ├── canvas_pickers.gd                # floating ColorPicker affordances (Ctrl+MMB, Alt+MMB)
    ├── canvas_empty_overlay.gd          # "create new art" affordance when nothing is loaded
    ├── edit_session.gd                  # shared state (RefCounted); single source of truth
    ├── session_cache.gd                 # geometry cache: faces, edges, provenance (rebuilt on mutate)
    ├── session_undo_ops.gd              # undo/redo staging helpers (do/undo property setters)
    ├── mirror_normalize.gd              # pure normalize: left-half authoritative, right-half regenerated
    ├── vertex_locking.gd                # lock/unlock helpers; filter_out_locked; toggle_locks
    ├── vertex_pairing.gd                # pair/unpair helpers; BFS component closure for move-together
    ├── toolbar_builder.gd               # two-row toolbar construction (shared + mode-specific rows)
    ├── floating_panels.gd               # manages floating panel windows (preview tools, reference, etc.)
    ├── reference_image.gd               # reference image holder (paste, transform, opacity)
    ├── reference_storage.gd             # persist reference images to user:// sidecar (keyed by art path)
    ├── reference_panel.gd               # floating panel: reference visibility / opacity / adjust-mode
    ├── palette_storage.gd               # persist recent-paint palette to user://
    ├── debug_recorder.gd                # opt-in JSONL recorder: snapshots PolyPlusArt after each action
    ├── tools/
    │   ├── marquee.gd                   # box-select state machine
    │   ├── drag_move.gd                 # drag-move snapshot + commit
    │   ├── nudge.gd                     # nudge + delete (vertex mode); pins axis verts when Mirror Mode is on
    │   ├── preview_tools.gd             # New Triangle / Stitch / Cut / Paint preview helpers
    │   ├── paint_tools.gd               # paint / paint-avg helpers
    │   ├── poly_outline_ops.gd          # Polygon-layer outline: edge-insert, RMB-delete vertex
    │   └── geometry_ops.gd              # one-shot topology ops (Triangle Cut, Merge, Split,
    │                                    # Compact, Fill V, Fill E, Remove Tri, Test Seamless)
    └── shortcuts/
        ├── defaults.gd                  # const DEFAULTS dict: action_id → {label, category, key, mods}
        ├── shortcut_registry.gd         # RefCounted; persists to user://polygon_2d_plus_shortcuts.json
        └── shortcut_settings_ui.gd      # floating Window for click-to-rebind UX
```

**Data lives in `PolyPlusArt` resources, not on nodes.** A `PolyPlusArt`
holds: `polygon` (vertex bag), `vertex_colors`, `uv`, plus the layer
model split into two `Array[PackedInt32Array]` fields — `blender_layer`
(each entry a 3-vertex triangle) and `polygon_layers` (each entry an
N-vertex closed outline; one entry per **Polygon layer**). The Blender
triangles are partitioned into **N independent named Blender layers** by
`blender_layer_groups` (parallel to `blender_layer`; the group index of
each triangle) with one name per group in `blender_layer_names`;
`polygon_layer_names` names the Polygon layers. Per-art settings
(`frame_size`, `mirror_enabled`, `mirror_axis_x`, `locked_verts`,
`vertex_pairs`) live on the same resource, as do the runtime-colour
`roles` / `regions` and the per-layer external `layer_borders` (each a
`PolyPlusLayerBorder` bound to a layer by name). (Per-layer show/hide is
editor-only session state — see `EditSession.hidden_layers` — and is
intentionally **not** serialized; the border *geometry* is rendered, but
its "show triangles" debug wireframe is likewise session-only.)

A `PolyPlusInstance` (extends `Polygon2D`) is the runtime renderer:
on `_ready` and on `Resource.changed`, it pushes `art.polygon` +
`art.render_polygons()` (which concatenates `blender_layer + polygon_layers`)
+ `art.vertex_colors` + `art.uv` into the inherited `Polygon2D`
properties. Multiple instances may reference the same `PolyPlusArt` —
edits to the resource propagate to every instance in the scene.

The split into `blender_layer` / `polygon_layers` makes the layer model
**structural**: no parallel `layer_kind` meta is needed in the
resource. The editor still operates on a flat `polygons` view +
`layer_kind: PackedByteArray` cache in `EditSession`, and the
`stage_polygons_change` helper splits that flat view back into the
resource's two layer arrays on every commit.

`vertex_pairs` (PackedInt32Array, flat `[a,b,a,b…]`, always `a < b`,
sorted) encodes a persistent **move-together** relation independent of
topology. The session mirrors it as a `pair_adjacency` (Dictionary,
vertex → PackedInt32Array of partners) so BFS can walk multi-step
chains. A paired chain moves as one unit through drag and nudge.

## How to work with this addon

**Do not list specific button labels, shortcut keys, magic numbers, or
default values in this doc — those live in code and change often.
Update the code, leave this doc alone unless the file map or
architecture changes.**

When you need to change something, start at the file/symbol below
rather than greping blindly.

| You want to… | Look at |
|---|---|
| add / rename / remove a toolbar button or tooltip | [toolbar_builder.gd](addons/polygon_2d_plus/editor/toolbar_builder.gd) `_build_toolbar_shared()` / `_build_toolbar_tri_only()` / `_build_toolbar_poly_only()` |
| register a new keyboard shortcut | [shortcuts/defaults.gd](addons/polygon_2d_plus/editor/shortcuts/defaults.gd) `DEFAULTS` dict + handler in [canvas_view.gd](addons/polygon_2d_plus/editor/canvas_view.gd) `_dispatch_action()` |
| change canvas pan / zoom / grid / frame / mirror axis draw | [canvas_view.gd](addons/polygon_2d_plus/editor/canvas_view.gd) `_draw*` family |
| change the art data model | [nodes/poly_plus_art.gd](addons/polygon_2d_plus/nodes/poly_plus_art.gd) (`polygon` / `vertex_colors` / `uv` / `blender_layer` / `blender_layer_groups` / `blender_layer_names` / `polygon_layers` / `polygon_layer_names` / `roles` / `regions` / `layer_borders` / `frame_size` / `mirror_*` / `locked_verts` / `vertex_pairs`) |
| change the per-layer border (mitered outward stroke) | data model [nodes/poly_plus_layer_border.gd](addons/polygon_2d_plus/nodes/poly_plus_layer_border.gd) + `PolyPlusArt.layer_borders` helpers; geometry [poly_layer_border.gd](addons/polygon_2d_plus/poly_layer_border.gd); editor UI [floating_panels.gd](addons/polygon_2d_plus/editor/floating_panels.gd) `_build_border_section`; preview [canvas_view.gd](addons/polygon_2d_plus/editor/canvas_view.gd) `_draw_layer_border_fills`; runtime bake `PolyArtToMesh.build_render_plan` |
| change the runtime renderer | [nodes/poly_plus_instance.gd](addons/polygon_2d_plus/nodes/poly_plus_instance.gd) (`_resync` / `art` setter / `_ready`) |
| change the layer model | [edit_session.gd](addons/polygon_2d_plus/editor/edit_session.gd) `layer_kind` / `active_layer_index` / `add_polygon_layer` / `set_active_layer` / `_sync_layer_kind_to_polygons` / `layer_for_face` / `layer_for_edge` / `layers_for_vertex` / `entry_to_layer_index` / `current_layer_verts` / `is_vertex_in_active_layer` |
| add / change a selection helper | [edit_session.gd](addons/polygon_2d_plus/editor/edit_session.gd) `toggle_in_selection` / `select_only` / `add_to_selection` / `select_linked_from_hover` / `expand_to_linked` / `implied_vertex_set` |
| change drag / nudge / snap behavior | [tools/drag_move.gd](addons/polygon_2d_plus/editor/tools/drag_move.gd) + [tools/nudge.gd](addons/polygon_2d_plus/editor/tools/nudge.gd). Both gate to the active layer via `EditSession.is_vertex_in_active_layer` and `canvas_view.gd` `_filter_to_active_layer`. |
| change marquee behavior | [tools/marquee.gd](addons/polygon_2d_plus/editor/tools/marquee.gd) + the marquee branches in [canvas_view.gd](addons/polygon_2d_plus/editor/canvas_view.gd) input handlers |
| change preview-mode (cursor ghost) behavior | [tools/preview_tools.gd](addons/polygon_2d_plus/editor/tools/preview_tools.gd) + the `_update_preview` / `_commit_preview` / `_draw_preview` family in [canvas_view.gd](addons/polygon_2d_plus/editor/canvas_view.gd) |
| change Poly-mode edge-insert + RMB-delete | [tools/poly_outline_ops.gd](addons/polygon_2d_plus/editor/tools/poly_outline_ops.gd) `insert_vertex_on_poly_edge` / `remove_vertex_from_poly_layer` + `canvas_view.gd` `_update_edge_insert_ghost` / `_draw_edge_insert_ghost` / `_try_rmb_delete_vertex` |
| change paint / picker behavior | [tools/paint_tools.gd](addons/polygon_2d_plus/editor/tools/paint_tools.gd) + [canvas_pickers.gd](addons/polygon_2d_plus/editor/canvas_pickers.gd) |
| change mirror behavior | [edit_session.gd](addons/polygon_2d_plus/editor/edit_session.gd) `set_mirror_enabled` / `set_mirror_axis_x` / `mirror_counterparts` / `_normalize_mirror_if_needed` / `_stage_mirror_normalize_into`; [mirror_normalize.gd](addons/polygon_2d_plus/editor/mirror_normalize.gd) `build_mirrored_state` / `clamp_to_authoritative_side` / `side_of` |
| change vertex-lock behavior | [vertex_locking.gd](addons/polygon_2d_plus/editor/vertex_locking.gd) `toggle_locks` / `filter_out_locked` / `is_locked` |
| change vertex-pair / move-together behavior | [vertex_pairing.gd](addons/polygon_2d_plus/editor/vertex_pairing.gd) `toggle_pair` / `partners_of` / `component_of` (BFS); `EditSession.pair_adjacency` |
| add a one-shot geometry op | drop a static function into [tools/geometry_ops.gd](addons/polygon_2d_plus/editor/tools/geometry_ops.gd), then call `_add_action_button(...)` in [toolbar_builder.gd](addons/polygon_2d_plus/editor/toolbar_builder.gd) — pick the right row builder |
| change how a resource / node opens into the editor | [plugin.gd](addons/polygon_2d_plus/plugin.gd) `_handles` / `_edit` / `_on_editor_selection_changed` / `_resolve_art` |
| change shortcut capture UI | [shortcuts/shortcut_settings_ui.gd](addons/polygon_2d_plus/editor/shortcuts/shortcut_settings_ui.gd) (registry storage lives in [shortcut_registry.gd](addons/polygon_2d_plus/editor/shortcuts/shortcut_registry.gd)) |
| change reference image behavior | [reference_image.gd](addons/polygon_2d_plus/editor/reference_image.gd) + [reference_storage.gd](addons/polygon_2d_plus/editor/reference_storage.gd) + [reference_panel.gd](addons/polygon_2d_plus/editor/reference_panel.gd) |

## How the editor is organised

Architectural concepts only — see the source for current button names,
shortcuts, default values, and exact numbers.

- **`EditSession.set_resource(art: PolyPlusArt)`** is the single entry
  point. Every read goes through accessors (`current_polygon()`,
  `current_polygons()`, `current_vertex_colors()`, `current_uv()`,
  `current_default_color()`) that pull from `edited_resource`; every
  write goes through `stage_polygon_change` / `stage_polygons_change`
  / `stage_vertex_colors_change` / `stage_uv_change`, which add do/undo
  property writes on the resource plus an explicit `emit_changed` on
  both branches so subscribing `PolyPlusInstance` nodes re-render in
  lockstep. `stage_polygons_change` is where the flat editor view
  (`new_polygons` + parallel `new_kind` byte array) splits back into
  the resource's `blender_layer` / `polygon_layers` arrays.
- **Single shared state in `EditSession`** (RefCounted). Holds the
  open resource, edit mode, three per-mode selection arrays, snap value,
  frame size, hover indices, preview state, paint colour, recent-colour
  palette, mirror state, per-entry `layer_kind` array, active-layer
  index, vertex-magnet flag, locked vertex set, pair-adjacency graph,
  Poly-mode edge-insert flag, the undo_redo handle, the shortcut
  registry, reference image, and view-config. Mutations route through
  `EditSession`'s mutator methods, which emit a single
  `state_changed(hint)` signal with a `HINT_*` discriminator so
  subscribers (the canvas, the toolbar, the status bar) can switch on
  the hint and pull updated data directly from the session.
- **Geometry cache in `SessionCache`** (RefCounted, separate file).
  Rebuilt on resource load or polygon mutation. Maintains `faces`
  (Array[Vector3i]), `edges` (Array[Vector2i]), and parallel
  `face_entry` / `edge_entry` provenance arrays. All hit-test queries
  (`vertex_at_point`, `edge_at_point`, `face_at_point`) delegate here.
- **Undo/redo staging in `SessionUndoOps`**. Provides the typed
  do/undo property-setter helpers consumed by `stage_*_change` and all
  geometry ops, keeping `edit_session.gd` free of raw
  `UndoRedo.add_do_property` calls.
- **Blender / Polygon layers per node**. A `Polygon2D` holds **N named
  Blender layers** (each a group of `polygons` entries tagged
  `LAYER_KIND_BLENDER`, partitioned by `EditSession.blender_group`) plus
  any number of **Polygon layers** (each one `polygons` entry tagged
  `LAYER_KIND_POLYGON`, an N-vertex closed outline). The active layer is
  `EditSession.active_layer_index`, encoded so `< 0` is a Blender layer
  (`-(group + 1)`, hence `-1` = Blender layer 0 — the legacy singleton
  value) and `>= 0` is a Polygon entry index. `entry_to_layer_index`
  maps any flat entry to that canonical layer index. New Blender /
  Polygon layers are created from the `+` menu in the right-side LAYERS
  panel (each seeded with a starter equilateral triangle); the **Add
  Triangle** tool drops triangles into the active Blender layer. Layers
  are renamed by double-clicking their panel row and shown/hidden with
  the per-row eye.
- **Four edit modes** (vertex / edge / face / layer), available
  regardless of layer kind. In Polygon layers the face list comes from
  `Geometry2D.triangulate_polygon` of that layer's outline; in the Tri
  layer each `LAYER_KIND_BLENDER` entry contributes exactly one face.
  Layer mode selects and moves entire layers as units. Edges + faces
  carry per-element provenance (`face_entry` / `edge_entry`, parallel to
  the flat `faces` / `edges` caches in `SessionCache`) so hit-tests can
  resolve the owning layer.
- **Click-to-switch active layer**: a click on any element belonging
  to a non-active layer first calls `set_active_layer(target)` then
  proceeds with selection on the now-active layer.
- **Two-row ribbon**: row 1 is shared (mode buttons, paint group,
  layer switchers, lock / pair / merge / subdivide, mirror, frame size,
  snap, shortcuts); row 2 swaps its content on `HINT_ACTIVE_LAYER` —
  Tri subset (preview tools, Compact, Tri Cut, Split, Fill V, Fill E,
  Seamless) when active = Blender, Polygon subset (Inner Edges, Insert
  on Edge) when active = Polygon. Shared buttons never appear twice.
  Toolbar construction lives in `toolbar_builder.gd`, not
  `main_screen.gd`.
- **Per-mode selection state**: three `PackedInt32Array` sets (vertex,
  edge, face), sorted-and-unique by construction. Membership is `bsearch`
  (`O(log n)`); insertions/removals shift the tail. The **implied
  vertex set** abstraction (`EditSession.implied_vertex_set()`) maps
  the current mode's selection back to a vertex set, then expands it
  through the `pair_adjacency` graph, so drag-move, paint, and nudge
  all include paired verts automatically. Selection clears on layer
  switch so stale cross-layer indices don't linger.
- **Linked / Connected selection**: `select_linked_from_hover()` and
  `expand_to_linked()` walk the triangle adjacency graph via shared
  vertices, returning the connected island in the active mode's element
  type. This is topological linkage — distinct from **vertex pairing**
  (see below).
- **Vertex pairing** (persistent move-together): `vertex_pairs` on the
  resource stores undirected pairs as a flat sorted int array; the
  session mirrors it as `pair_adjacency` (vertex → partners). The
  `component_of` BFS in `vertex_pairing.gd` walks multi-hop chains so
  A↔B↔C all move together. Visual indicator: dashed pair rings on
  paired verts in vertex mode.
- **Marquee box-select**: LMB drag in empty space, additive when Shift
  is held. 100% containment rule (an edge needs both endpoints inside
  the box, a face needs all three triangle vertices). Selection updates
  live during the drag; the cancel action rolls back to the snapshot
  taken at drag start.
- **Drag-move pipeline**: single LMB drag on a selected element moves
  the entire implied vertex set (selection + paired partners), in one
  undo step. The drag delta is snapped to `EditSession.snap_step()`. The
  implied set is filtered to the active layer so a drag never mutates a
  non-active layer's verts. Locked vertices are filtered out. If mirror
  mode is on, the matching counterpart of each affected vertex also
  moves with `(-Δx, Δy)`.
- **Non-active-layer dimming**: vertex / edge / face draws use
  `entry_to_layer_index(layer_for_*(...))` to compare against the
  active layer and dim non-active elements. Selection / hover highlights
  only render for active-layer elements.
- **Preview-mode system**: five mutually-exclusive previews —
  `PREVIEW_TRI` / `PREVIEW_TRI_E` / `PREVIEW_CUT` (Tri-layer only,
  auto-switch to face mode on activate, drop on leaving face mode) and
  `PREVIEW_PAINT` / `PREVIEW_PAINT_AVG` (work in any mode). LMB
  commits, the cancel action exits. Wheel adjusts triangle size or cut
  `t`. Triangle-placement previews refuse to commit on the read-only
  half when mirror mode is on. `PREVIEW_TRI` creates a fresh triangle, so
  activating it auto-switches the active layer to Blender; `PREVIEW_TRI_E`
  (Stitch) refuses activation unless a Blender layer is already active, only
  targets *exterior* edges of the shape (those owned by a single Blender
  triangle, not interior shared edges), pins the new vertex to the outside of
  that edge, and shows no preview at all while the cursor is inside a Blender
  triangle — so it always grows the silhouette outward, never inward;
  `PREVIEW_CUT` (Slice) stays armed on a Polygon layer but produces no
  ghost and commits nothing until a Blender layer is active.
- **Poly-mode edge-insert + RMB delete**: logic lives in
  `tools/poly_outline_ops.gd`. A Poly-only toolbar toggle enables a
  Godot-Polygon2D-style "ghost vertex on edge hover"; LMB inserts a new
  vertex there. Independent of the toggle: RMB on a hovered vertex of
  the active Polygon layer removes it — refuses below 3 verts; orphan
  vertex slots in `polygon` / `vertex_colors` / `uv` are also dropped
  if no other entry references them.
- **MMB family**: plain MMB drag pans the canvas. Plain MMB click
  without drag paints the hovered element with the ribbon colour.
  Ctrl + MMB opens a floating ColorPicker that live-paints the
  hovered or selected verts and commits one undo step on close.
  Alt + MMB opens a ColorPicker bound to the ribbon swatch (no vertex
  change, no undo step). Picker logic lives in `canvas_pickers.gd`.
- **Mirror Mode**: lives on the `PolyPlusArt` resource
  (`mirror_enabled` / `mirror_axis_x`). Authoritative-half model
  (Blender Mirror Modifier style): the **left half is the editable
  source of truth**; the right half is an auto-generated exact mirror.
  Right-half vertices / edges / faces are dimmed and not hoverable /
  clickable / marquee-selectable. Vertices within EPS of the axis are
  pinned singletons — they stay on the axis through drag / nudge and
  are not duplicated.
  Symmetry is enforced by a post-commit normalize pass
  ([`mirror_normalize.gd`](addons/polygon_2d_plus/editor/mirror_normalize.gd)).
  The pass classifies each vertex (LEFT / AXIS / RIGHT), drops the
  RIGHT side, and regenerates it as the exact mirror of LEFT,
  spawning reversed-winding mirror entries for every Tri triangle /
  Polygon layer outline that has at least one LEFT vertex.
  Commit sites pass their `action_name` to `notify_polygon_mutated`;
  when Mirror Mode is on and the just-committed state isn't already
  symmetric, the normalize commits a same-named follow-up action with
  `UndoRedo.MERGE_ALL` so the merged result is a SINGLE undo entry.
  Drag / nudge clamp + propagate to the counterpart tick-by-tick
  (fast-path via `is_already_normalized`).
- **Vertex locking**: logic in `vertex_locking.gd`. Lives on
  `PolyPlusArt.locked_verts`. Locked vertices stay put through drag,
  nudge, and delete; `toggle_locks(indices)` flips locks in one undo step.
- **Vertex magnet**: when on, drag-end snaps the moved vertex onto an
  existing nearby vertex within tolerance, merging them.
- **Absolute snap mode**: when on, drag / nudge snaps the final vertex
  position to a grid multiple (not just the delta), ensuring all moved
  verts land on exact grid points regardless of their starting position.
- **Test Seamless visualization**: when on, renders the art tiled in
  its eight surrounding positions so wrapping continuity is visible live
  while editing. Session-only; not persisted and not undone.
- **Inner edges toggle**: shows / hides interior shared edges of
  Blender triangles for adjacency inspection. Session-only.
- **Per-layer external borders** (a real, rendered feature — not a debug
  overlay): each Blender or Polygon layer can carry a crisp, sharp
  **mitered outward stroke** with its own **width + colour**, edited in the
  active layer's *LAYER BORDER* inspector section (enable / width / colour).
  The border is **baked into the render mesh** by
  `PolyArtToMesh.build_render_plan` (a prepended static-coloured `"border"`
  part drawn behind the fills; the colour rides on the mesh vertices so a
  tint role never recolours it) and previewed filled on the canvas
  (`canvas_view.gd::_draw_layer_border_fills`). The geometry lives in
  [`poly_layer_border.gd`](addons/polygon_2d_plus/poly_layer_border.gd):
  each edge is offset outward into a quad (2 tris) and each convex corner
  closed by 2 triangles at the miter apex; Blender layers derive their
  silhouette from the group's boundary edges stitched into loops. Borders
  are **mirror-aware** — both halves show, and the part of a one-sided loop's
  stroke that overhangs the axis is **cut away** along a clean vertical line
  (a proper half-plane clip; the kept side keeps its exact shape, not squashed). The
  border data (`PolyPlusLayerBorder`, bound to a layer by name) is
  **serialized on the art**; a per-layer *Show triangles (editor)* checkbox
  draws the border's triangle edges as a session-only wireframe.
  (`PolyPlusInstance`, the simple `Polygon2D` preview node, renders fill
  only — borders are part of the MultiMesh render path.)
- **Reference image**: paste (Ctrl+V) drops a clipboard image as a
  canvas overlay. Adjust-mode (Shift+R) lets LMB-drag reposition it and
  wheel scale it. Opacity, show/hide, and adjust-mode are exposed in the
  floating Reference panel. The image and its transform are persisted to
  a `user://` sidecar file keyed by art resource path via
  `reference_storage.gd`.
- **Recent-colour palette**: every successful paint commit records the
  colour into a session-side most-recent-first list, persisted to
  `user://polygon_2d_plus_palette.json` via `palette_storage.gd` and
  exposed on the toolbar as click-to-restore swatches.
- **Entry points**: `plugin.gd::_handles` claims `PolyPlusArt`
  resources and `PolyPlusInstance` nodes (subclasses of `Polygon2D`).
  `_edit` and the silent `EditorSelection.selection_changed` hook both
  route through `_resolve_art(object)`, which returns the
  `PolyPlusArt` for the click (the object itself if it's a resource,
  the `art` ref if it's a `PolyPlusInstance`) and then calls
  `set_resource(art)`.
- **Shortcuts**: every keyboard action goes through
  `EditSession.shortcuts.match_event(event)` → `action_id` →
  `match`-statement dispatch in
  [canvas_view.gd](addons/polygon_2d_plus/editor/canvas_view.gd)
  `_dispatch_action()`. Defaults live in
  [shortcuts/defaults.gd](addons/polygon_2d_plus/editor/shortcuts/defaults.gd);
  rebindings persist to
  `user://polygon_2d_plus_shortcuts.json` via the registry.

## Persistence

- **Per-user keyboard shortcuts**:
  `user://polygon_2d_plus_shortcuts.json`. Delete the file (or click
  *Reset all to defaults* in the Shortcuts window) to revert.
- **Per-user recent paint palette**:
  `user://polygon_2d_plus_palette.json`.
- **Per-art reference image + transform**:
  `user://polygon_2d_plus_ref_<hash>.json` (one sidecar per art resource
  path, managed by `reference_storage.gd`).
- **Debug-mode recordings** (opt-in via the toolbar Debug toggle):
  `res://addons/polygon_2d_plus/debug_logs/<timestamp>_<art_name>.jsonl`. One file per
  on→off cycle. Each line is a JSON snapshot of the full `PolyPlusArt`
  state plus the action_name that produced it (undo/redo are labeled by
  UndoRedo version delta). Auto-disables on art swap or 50 MB cap.
- **Per-art data**: serialized to the `PolyPlusArt` `.tres` file —
  `polygon`, `vertex_colors`, `uv`, `blender_layer`, `blender_layer_groups`,
  `blender_layer_names`, `polygon_layers`, `polygon_layer_names`, `roles`,
  `regions`, `layer_borders`, `frame_size`, `mirror_enabled`, `mirror_axis_x`,
  `locked_verts`, `vertex_pairs`. One art piece = one `.tres`; instancing is
  by file-reference.
- **Per-instance state**: only the `Polygon2D` transform + `modulate`
  + `z_index` live on the in-scene node. The strict-view rule: nodes
  carry no per-instance vertex overrides; if you need divergence,
  duplicate the resource or use *Make Local*.
- **Not persisted** (session-only, reset on editor restart): edit
  mode, preview mode, snap value defaults, paint ribbon colour, hover
  indices, inner-edge visibility, the per-layer border "show triangles"
  wireframe overlay, vertex magnet toggle, absolute-snap toggle,
  test-seamless toggle, Poly-mode edge-insert toggle, active layer index,
  per-mode selection sets — all editor workflow state.

## Renderer choice (2D-only)

Project Nova-Centauri is configured for Godot's **Mobile** renderer
(Vulkan / `RenderingDevice`):

```
[rendering]
renderer/rendering_method="mobile"
renderer/rendering_method.mobile="mobile"
```

It was originally on **GL Compatibility** (GLES3, lowest overhead), but a
renderer benchmark of the actual MultiMesh-based world workload moved it to
**Mobile** — see [bench/RENDERING_DESIGN.md](../../bench/RENDERING_DESIGN.md) §11
for the data. In short, on the populated *moving* world Mobile is faster
(Vulkan's per-frame buffer-upload path makes mover churn ~3× cheaper), and 2D
**MSAA** — which Compatibility does **not** support — is nearly free at play zoom,
giving crisp edges on rotating art. Mobile also unlocks `GPUParticles2D`, compute
shaders, full stencil, and 32-bit MultiMesh custom data.

The PolyPlus editor itself is renderer-agnostic — it works under any renderer;
this choice is about the *game's* runtime, not the addon. Mobile needs a
Vulkan/D3D12/Metal-class GPU (we don't target web or pre-2015 hardware). If you
ever need the widest hardware reach, `gl_compatibility` still runs everything
here (glow included, since Godot 4.3) minus 2D MSAA and GPU particles.

## Adding the addon on a fresh machine

The addon is part of the project repo — just clone the project and
enable the plugin. No external build step, no SCons, no custom Godot
binary needed. The required Godot version is documented in
[project.godot](project.godot):

```
[application]
config/features=PackedStringArray("4.6", "Mobile")
```

Stock Godot 4.6.2 from godotengine.org is sufficient.
