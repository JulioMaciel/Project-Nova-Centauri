# Project Nova-Centauri

Project Nova-Centauri is a Godot project exploring scalable 2D polygon-art rendering, procedural scene assembly, and custom art-authoring tools. Its current main scene is a rendering benchmark and interactive prototype rather than a finished game.

## What’s in the repository

- **Rendering benchmark** in [`bench/`](bench/): compares five ways to render generated 2D art—one `Polygon2D` per instance, native `MultiMesh` rendering, an atlas-baked `MultiMesh`, a layered world scene, and recolorable animated characters. The harness shares precomputed art and instance layouts across modes for more consistent comparisons.
- **Polygon2D+ editor plugin** in [`addons/polygon_2d_plus/`](addons/polygon_2d_plus/): a GDScript editor for authoring polygon-art resources, with its own main-screen tab. See the [plugin README](addons/polygon_2d_plus/README.md) for its features and workflow.
- **IDE conveniences plugin** in [`addons/ide/`](addons/ide/), currently providing an F2 rename refactor for project scripts.
- **Art and resource files** at the repository root and under [`art/`](art/) and [`art_deprecated/`](art_deprecated/).

Both editor plugins are enabled in [`project.godot`](project.godot).

## Run the project

1. Install **Godot 4.6.2**.
2. Import or open this repository’s `project.godot` file in the Godot editor.
3. Run the project from the editor. The configured main scene opens the benchmark harness.

The benchmark includes baseline, native, atlas, world, and characters modes. Use its on-screen HUD to switch modes and inspect rendering results.

## Project layout

```text
addons/
  ide/                  Godot script-editor rename plugin
  polygon_2d_plus/      Polygon2D+ art-authoring plugin
art/                    Current art resources
art_deprecated/         Legacy art and references
bench/                  Rendering benchmark and prototype scenes
project.godot           Godot project configuration
```
