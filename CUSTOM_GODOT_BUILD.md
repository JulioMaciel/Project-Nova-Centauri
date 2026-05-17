# Custom Godot 4.6.2 build for Project Nova-Centauri

This project depends on a custom build of Godot 4.6.2 located at
`C:\Users\User\Documents\Godot\godot-4.6.2`. The GDScript addon that used to
live at `addons/polygon2d_plus/` has been ported to a native C++ editor module
plus a few engine-side patches, and is now compiled into the editor binary.
**Run the editor from
`C:\Users\User\Documents\Godot\godot-4.6.2\bin\godot.windows.editor.x86_64.exe`.**
The official Godot 4.6.2 release will not have these features.

## What changed in the engine

### New module: `modules/polygon_2d_plus/`

A module that registers two new node classes (`PolyPlus` and
`Triangles2D`, both `Polygon2D` subclasses) and, in editor builds, the
`Polygon2DPlusEditorPlugin`. Files:

- `config.py` / `SCsub` — `can_build` always true so the runtime
  classes are available outside the editor; editor-only files
  use `#ifdef TOOLS_ENABLED` internally.
- `register_types.{h,cpp}` — registers `PolyPlus` and `Triangles2D` at
  `MODULE_INITIALIZATION_LEVEL_SCENE`, and the editor plugin at
  `MODULE_INITIALIZATION_LEVEL_EDITOR`.
- `poly_plus.{h,cpp}` — `PolyPlus : public Polygon2D`. Trivial marker
  class with no runtime behavior beyond `Polygon2D`. Exists so the
  editor plugin can gate edge / face modes per node type.
- `triangles_2d.{h,cpp}` — `Triangles2D : public PolyPlus`. Also a
  marker class: no runtime behavior beyond `Polygon2D`. Used in the
  *non-auto-triangulated* authoring mode where `polygons` is the
  authoritative triangle list (each entry is a 3-vertex `Vector<int>`)
  and the perimeter outline is implicit/absent. Renders via the
  standard `Polygon2D` `polygons` path with no engine modification.
- `polygon_2d_plus_editor_plugin.{h,cpp}` — `EditorPlugin` that owns:
  - **Blender-style edit modes**: vertex (1), edge (2), face (3).
    Edges are segments between consecutive polygon vertices; faces
    are the triangles of `Geometry2D::triangulate_polygon`. Edge and
    face modes are gated to `PolyPlus` nodes only; vanilla `Polygon2D`
    nodes stay locked to vertex mode.
  - **Triangles2D mode**: for `Triangles2D` nodes (which inherit from
    `PolyPlus`), face-mode triangles are read straight from
    `node->get_polygons()` instead of being recomputed from
    `Geometry2D::triangulate_polygon`. Outline-edge concept goes
    away (every edge in edge-mode is a unique triangle edge from the
    cached set). Vertex mode cooperates with the stock editor — stock
    vertex select / drag still work; the stock Create / Edit / Delete
    tool buttons are hidden (`AbstractPolygon2DEditor::hide_tool_buttons`)
    and the editor is force-snapped into MODE_EDIT (the underlying
    polygon is a vertex bag, not a closed-loop perimeter, so those
    affordances would misbehave). Orphan vertices that no triangle
    references can be cleaned via the "Compact" toolbar button.
    A **Duplicate** (default `Ctrl+D`) toolbar button copies the
    selected triangles — each new triangle gets its own vertices
    (dedup'd within the duplicate batch so they keep sharing where
    the originals did) and the new triangles become the face-mode
    selection, ready to be nudged / dragged.
    Face-mode authoring offers two preview-and-place modes — both
    keep `polygons` as the authoritative triangle list:
    - **+Tri** toolbar toggle (also `T`) — ghost equilateral triangle
      tracks the cursor; rotate / scale ribbon buttons (`Q` / `R` /
      `[` / `]`, mouse wheel also scales) drive the ghost. `LMB`
      commits three integer-aligned vertices to `polygon` and a
      `[a,b,c]` triplet to `polygons`, single undo step.
    - **+TriE** toolbar toggle (also `Y`) — grid-snapped single new
      vertex previews under the cursor; the candidate triangle is
      formed with that new vertex plus the two endpoints of the
      *closest existing triangle edge*. `LMB` commits one new vertex
      to `polygon` (sharing the two edge endpoints) and `[new, a, b]`
      to `polygons`.
    - **Cut** toolbar toggle (also `X`) — hovers an existing triangle
      and previews splitting it from its apex vertex to a point `P`
      on the cursor-closest edge. `P` starts at `t = 0.5` (true "cut
      in half"); mouse wheel slides `t` along the cut edge (clamped
      to `[0.05, 0.95]` to avoid degenerate splits). `LMB` commits:
      adds `P` (integer-rounded) to `polygon`, removes the hovered
      triangle from `polygons`, and appends two sub-triangles
      `(a, P, apex)` and `(P, b, apex)` preserving the original
      winding. Single undo step.
    Preview modes stay on after commit so many triangles can be
    dropped in a row; `Esc` cancels and exits. The three preview
    modes plus paint-cursor mode are mutually exclusive — toggling
    one cancels the others before activating.
    Two adjacent ribbon toggles tune preview behavior globally:
    - **Auto** (auto-paint) — when on, newly-committed preview
      triangles get the ribbon swatch color in `vertex_colors`; when
      off, new vertices are white.
    - **α** (translucent) plus a small slider — when on, preview
      ghosts use alpha multiplied by the slider value (0.05–1.0,
      default 0.5).
  - **Frame guide**: a Frame toggle + size combo (64 / 128 (default) / 256)
    at the right end of the toolbar. When on, a world-space border-only
    rectangle is drawn at world `(0,0)` of the chosen size as a thin
    pink border. The border color and width are read each draw from
    *Editor Settings → Polygon 2D Plus → Frame Guide* (defaults:
    `Color(1, 0.4, 0.7, 1)`, width `1.5`), so changes apply live.
    Scope: only visible while a `Polygon2D` / `PolyPlus` / `Triangles2D`
    is being edited (i.e. our toolbar is up). A global per-canvas
    overlay would need a separate plugin or a deeper CanvasItemEditor
    hook — not done here.
    The same Rotate / Scale buttons (and their bindings) also act on
    the **current-mode selection** when the preview is off — they
    rotate / scale the implied vertex set around its centroid, one
    undo per click, with integer-rounded final positions. Every
    toolbar button on this plugin (mode V/E/F, Inner, +Tri, Compact,
    Mirror, Rotate Horizontal, Zero Position, Paint, Test Seamless,
    plus the four new transforms) is wired via `Button::set_shortcut`,
    so each binding is rebindable from *Editor Settings → Shortcuts →
    polygon_2d_plus/\** and the hover tooltip automatically shows the
    current key.
  - **Border display**: the inner-edges toolbar toggle controls whether
    triangulation diagonals (PolyPlus) or all triangle borders
    (Triangles2D) are painted. The state is kept per-node-type, so
    PolyPlus defaults to borders-on and Triangles2D defaults to
    borders-off (the triangle fills already read clearly on their own).
  - per-mode selection state (three `HashSet<int>` sets keyed by
    vertex / edge / face index)
  - LMB-drag marquee box-select (Shift = additive). Marquee tests
    vertices in vertex mode, edge midpoints in edge mode, triangle
    centroids in face mode.
  - drag-move of the current selection. The "implied vertex set" is
    derived per mode (edge → both endpoints; face → all three
    triangle verts) so all three modes share one drag pipeline and
    one undo entry per drag.
  - WASD nudge by current grid step (same implied-vertex-set logic)
  - Home / End to cycle the grid step through
    `{1, 2, 4, 8, 16, 32, 64, 128}` (also drives the real canvas grid)
  - Delete / Ctrl+A / Ctrl+I on the current-mode selection (Delete
    is vertex-only; Ctrl+A / Ctrl+I respect the active mode)
  - middle-click floating `ColorPicker` panel + Ctrl+LMB neighbor-average
    (both vertex-mode only)
  - inspector-lock: keeps the polygon "edited" when focus moves to a dock
  - canvas toolbar: V / E / F mode toggles followed by Mirror / Rotate
    / Zero Position / Fill Empty / Test Seamless, shown above the 2D
    viewport while a Polygon2D / PolyPlus is edited. E and F buttons
    are disabled for vanilla `Polygon2D`. The Paint toolbar button is
    a **toggle** that enters paint-cursor mode — a color swatch follows
    the cursor and `LMB` paints whichever vertex / edge / face hit-tests
    under the cursor (the implied vertex set of the hit element gets
    the picker color). `Esc` exits paint-mode. Edge and Face mode no
    longer draw a vertex dot at each polygon vertex (the colored fills
    and per-edge styling already convey position).
  - In edge / face mode, sets `AbstractPolygon2DEditor::suppress = true`
    so the stock editor's input + handle drawing yield to ours; in
    vertex mode `suppress = false` (cooperation, including the stock
    edge-midpoint "insert vertex" affordance).
  - rebindable `ED_SHORTCUT` entries under `polygon_2d_plus/*`
    (visible in *Editor Settings → Shortcuts*), including
    `mode_vertex` (1) / `mode_edge` (2) / `mode_face` (3).
- `polygon_2d_plus_inspector.{h,cpp}` — `EditorInspectorPlugin` adding the
  Mirror / Rotate / Zero Position / Fill Empty / Paint All / Test Seamless
  buttons and the Nudge Pad to a Polygon2D's inspector panel.

### Engine patches (small, surgical)

These three edits sit in stock engine files so the new module can sit
alongside Godot's existing `Polygon2DEditorPlugin` without fighting it:

1. **`editor/scene/2d/abstract_polygon_2d_editor.h`**
   - Added three `static` fields used as coordination points with external
     plugins:
     - `static bool suppress;` — when `true`, the stock editor's input
       handler and handle-drawing routine both early-return.
     - `static const HashSet<int> *external_highlight;` and
       `static Color external_highlight_color;` — when set, the stock
       per-vertex handle draw uses this color for indices in the set.
     - `static bool suppress_outline_draw;` — finer-grained than
       `suppress`: hides only the stock outline-connecting-line draw
       and the edge-midpoint "insert vertex" affordance (both input
       and draw). Vertex handle draw + vertex drag input still work.
       Used by Triangles2D so its vertex-bag `polygon` doesn't render
       as a misleading closed-loop perimeter.
     - `static bool hide_tool_buttons;` together with
       `static AbstractPolygon2DEditor *active_instance;` and the
       public `apply_external_tool_button_visibility()` method —
       hides the stock Create / Edit / Delete tool buttons and snaps
       internal `mode` to `MODE_EDIT`. External plugins set the flag
       and call `active_instance->apply_external_tool_button_visibility()`
       (the back-pointer is registered in `edit()`) so the change
       takes effect regardless of which plugin's `edit()` ran first.
       Used by Triangles2D — its `polygon` is a vertex bag, so the
       stock authoring tools don't apply.
     - `static bool hide_toolbar;` — hides the entire stock toolbar
       HBox (not just the buttons inside). Honored by both
       `apply_external_tool_button_visibility()` (which now also calls
       `set_visible(!hide_toolbar)` on itself) and
       `AbstractPolygon2DEditorPlugin::make_visible(true)` (which
       skips `polygon_editor->show()` when the flag is set). The HBox
       going invisible also fires `visibility_changed`, which
       `CanvasItemEditor::_update_context_toolbar` listens for — so
       the leading `VSeparator` between the (now hidden) stock toolbar
       and the next plugin's toolbar collapses too. Used by
       polygon_2d_plus so its own ribbon is the sole context toolbar.
2. **`editor/scene/2d/abstract_polygon_2d_editor.cpp`**
   - Static field definitions.
   - Early-return at the top of `forward_gui_input` and
     `forward_canvas_draw_over_viewport` when `suppress` is `true`.
   - In the per-vertex draw loop, override the modulate color when the
     vertex is in `external_highlight`.
   - In `forward_canvas_draw_over_viewport`, gate the outline line loop
     and the `edge_point` add-handle draw on `!suppress_outline_draw`.
   - In `forward_gui_input`, gate the MODE_EDIT edge-midpoint-insert path,
     the MODE_CREATE click handler, and the motion-time `edge_point`
     hover update on `!suppress_outline_draw`.
   - In `edit()`, register / clear `active_instance` and call
     `apply_external_tool_button_visibility()` so newly-edited nodes
     pick up the external flag immediately.
3. **`editor/scene/canvas_item_editor_plugin.{h,cpp}`**
   - Added a public `Point2 get_grid_step()` inline getter and a public
     `void set_grid_step(const Point2 &p_step)` method that mirrors
     `_snap_changed`: writes `grid_step`, stores the project metadata,
     resets `grid_step_multiplier`, and queues a viewport redraw.
   - `_is_node_movable()` returns `false` for any `Polygon2D` (and
     subclasses including `PolyPlus`). The canvas editor uses this to
     gate drag handling, transform gizmos (move/rotate/scale handles),
     and resize handles, so Polygon2D nodes can only be edited via
     their `polygon` vertices — `position` / `scale` stay at default.
   - `_draw_selection()` skips Polygon2D in its per-item loop, so the
     orange selection rectangle and red anchor dots are not drawn for
     Polygon2D either. Together with the `_is_node_movable` opt-out,
     the canvas-level CanvasItem gizmo is fully hidden for Polygon2D.
   - In `_gui_input_zoom_or_pan`, when `p_already_accepted` is true AND
     the event is a wheel-up / wheel-down / wheel-left / wheel-right
     mouse button, return false without invoking `panner->gui_input`.
     This lets external plugins consume wheel scrolls (e.g.
     polygon_2d_plus's cut-position slider and preview-scale) without
     viewport zoom also firing. Pan via middle / right drag is
     unaffected.

## Building the custom editor

Same machine setup the user already had (MSVC + Python 3.14 + SCons). The
Direct3D 12 driver is intentionally disabled because the dependencies are
not installed on this machine, and the project doesn't use it anyway
(see *Renderer choice* below).

```
"C:\Users\User\AppData\Local\Python\pythoncore-3.14-64\python.exe" -m SCons ^
    -C "C:\Users\User\Documents\Godot\godot-4.6.2" ^
    platform=windows target=editor arch=x86_64 d3d12=no -j8
```

Output: `bin/godot.windows.editor.x86_64.exe` (and `.console.exe`).

## Renderer choice (2D-only)

Project Nova-Centauri renders Polygon2D-based art and uses no 3D features,
so `project.godot` is configured for Godot's **GL Compatibility** renderer:

```
[rendering]
renderer/rendering_method="gl_compatibility"
renderer/rendering_method.mobile="gl_compatibility"
```

That renderer uses OpenGL 3.3 / GLES 3 directly, bypassing the Vulkan-based
`RenderingDevice` entirely. Trade-offs vs. the default `forward_plus` /
`mobile` renderers:

- **No** clustered lighting, SDFGI, SSAO, volumetric fog, glow, light
  probes, decals, voxel GI, screen-space reflections, etc. (we don't use
  any of these.)
- **Yes** all CanvasItem features needed for 2D: polygons, shaders,
  particles, lights2D, viewports, materials, blend modes, etc.
- Lowest VRAM and lowest draw-call overhead of the three renderers.
- No `rendering_device/driver.*` setting is needed (RenderingDevice isn't
  used). Don't re-add a `d3d12` or `vulkan` driver override unless you
  switch back to `mobile` / `forward_plus`.

## Persisting the engine changes

The changes live in a small private repo —
[**JulioMaciel/nova-centauri-godot-patches**](https://github.com/JulioMaciel/nova-centauri-godot-patches)
— containing only the module folder and a `.patch` of the engine hooks,
**not** a full fork of Godot's ~1 GB history. The local working copy of
that repo on this machine is
`C:\Users\User\Documents\Godot\nova-centauri-godot-patches`.

### Bootstrapping the build on a fresh machine

```
# 1. Clone Godot at the target version (shallow is fine).
git clone --depth 1 --branch 4.6.2-stable https://github.com/godotengine/godot.git
cd godot

# 2. Drop the module into modules/.
git clone https://github.com/JulioMaciel/nova-centauri-godot-patches.git ../ncg-patches
cp -r ../ncg-patches/modules/polygon_2d_plus modules/

# 3. Apply the engine hooks.
git apply ../ncg-patches/patches/4.6.2-stable.patch

# 4. Build (Windows; D3D12 omitted since gl_compatibility doesn't need it).
python -m SCons platform=windows target=editor arch=x86_64 d3d12=no -j8
```

`bin/godot.windows.editor.x86_64.exe` is the resulting binary.

### Updating one of the two halves

When you edit the engine hooks again in
`C:\Users\User\Documents\Godot\godot-4.6.2`, regenerate the patch and
re-copy the module folder:

```
cd C:\Users\User\Documents\Godot\godot-4.6.2
git diff 4.6.2-stable HEAD ^
    -- editor/scene/2d/abstract_polygon_2d_editor.h ^
       editor/scene/2d/abstract_polygon_2d_editor.cpp ^
       editor/scene/canvas_item_editor_plugin.h ^
       editor/scene/canvas_item_editor_plugin.cpp ^
    > ..\nova-centauri-godot-patches\patches\4.6.2-stable.patch

robocopy modules\polygon_2d_plus ..\nova-centauri-godot-patches\modules\polygon_2d_plus /MIR /XD __pycache__

cd ..\nova-centauri-godot-patches
git add -A && git commit -m "Update for ..." && git push
```

### When Godot releases a new version

Use a fresh checkout of the new tag (say `4.7-stable`) and try
`git apply --3way patches/4.6.2-stable.patch`. Resolve conflicts in the
engine hooks (the abstract editor and canvas-item editor are pretty
stable, expect small drift at most). Regenerate the patch as
`patches/4.7-stable.patch` and commit it alongside the old one — keep
both so anyone building the old version has the right patch.

The `modules/polygon_2d_plus/` folder is engine-version-agnostic and
usually carries over without changes.

### Why patches-only instead of a fork?

A full private fork of Godot would mirror ~80 k upstream commits to track
twelve files of actual divergence — wasteful storage and slow first-clone
for collaborators. The patches-only repo is ~50 KB, contains only the
intentional changes, and any future rebase work is the same conflict
resolution either way.
