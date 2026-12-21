# Tidewater for Godot

![A boat and floating crates in the shallow turquoise water around the example island](docs/images/hero.jpg)

**Tidewater for Godot** is an addon for **Godot 4.8** that brings physically based open-ocean
rendering to your game: an FFT ocean with four wave cascades, a physically based atmosphere with
volumetric clouds and a day/night cycle, underwater rendering with refraction caustics, buoyancy
for rigid bodies and foam wakes for boats.

It is an **unofficial port** of [Tidewater](https://github.com/dgreenheck/tidewater) by
Dan Greenheck, a WebGPU ocean demo released under the MIT license. The rendering techniques,
constants and look come from Tidewater; the Godot port rebuilds them with Godot's
`RenderingDevice` compute shaders, spatial and sky shaders, `CompositorEffect`, global shader
uniforms, Jolt physics and the new `Trail3D` node. This project is not affiliated with or
endorsed by the original author.

## Features

- **FFT ocean**: JONSWAP/TMA spectrum with local wind waves and swell, four cascades
  (733 m to 7 m), Jacobian whitecaps with persistence, sea state presets (calm, breezy, choppy,
  storm), CDLOD surface mesh with a dozen levels drawn in a single `MultiMeshInstance3D`.
- **Water shading**: exact dielectric Fresnel, GGX sun glints, sky and screen-space reflections,
  refraction with Beer-Lambert absorption and in-scattering, subsurface glow in wave crests,
  foam, wind gusts, slicks and windrows, shallow water and shore foam from a seabed height map.
- **Sky**: Hillaire 2020 atmosphere (transmittance, multiple scattering and sky-view LUTs
  computed on the GPU), sun disk, moon, stars, day/night cycle from latitude and declination,
  automatic `DirectionalLight3D` and `Environment` setup.
- **Volumetric clouds**: ray-marched cumulus layer with temporal accumulation, cirrus, multiple
  scattering approximation, aerial perspective and cloud shadows on the sea and on your scene.
- **Underwater**: a `CompositorEffect` for fog and light extinction below the surface, Snell's
  window and total internal reflection seen from below, a waterline meniscus, and refraction
  caustics computed by splatting photons through the animated surface.
- **Physics**: `TidewaterBuoyancy` turns any `RigidBody3D` into a floating object (probe based
  Archimedes force, drag, water velocity), plus CPU queries such as `get_wave_height()`.
- **Boat wakes**: `TidewaterWake` draws foam trails with Godot 4.8's `Trail3D`, draped on the
  waves, and a bow spray with `GPUParticles3D`.
- **Your own materials**: shader includes give your terrain, rocks and props the same cloud
  shadows, underwater light absorption and caustics.
- **Editor integration**: a Tidewater dock (sea state, time of day, clouds, debug views), draggable
  buoyancy probes, sea state presets, custom node icons and a live preview in the editor.

| | |
|:-:|:-:|
| ![Sunset over the sea](docs/images/sunset.jpg) | ![Storm sea under broken clouds](docs/images/storm.jpg) |
| ![Underwater view with caustics on the sea floor](docs/images/underwater.jpg) | ![Night with stars and moonlight](docs/images/night.jpg) |
| ![A boat with a foam wake](docs/images/wake.jpg) | ![The island example with its settings panel](docs/images/example_island.jpg) |

## Requirements

- **Godot 4.8** (stable) with the **Forward+** renderer. The addon uses compute shaders through
  `RenderingDevice`, so the Compatibility renderer is not supported. The Mobile renderer is
  should work but is untested.
- A GPU with Vulkan, Direct3D 12 or Metal support. Developed and tested on macOS (Metal, Apple
  silicon).
- Jolt Physics is recommended for buoyancy (the example project uses it).

## Installation

1. Copy the `addons/tidewater` folder into your project (or install it from a release zip).
2. Open **Project > Project Settings > Plugins** and enable **Tidewater**. The plugin registers the
   `tw_*` global shader uniforms in your project settings (under *Shader Globals*); the shaders
   of the addon need them.
3. Restart the editor once if your own shaders that use the Tidewater includes do not compile
   right away.

## Quick start

1. Create a 3D scene with a `Camera3D`.
2. In the **Tidewater** dock (right side of the editor) press **Add Ocean + Sky to Scene**, or add a
   `TidewaterOcean` (a `Node3D`) and a `TidewaterSky` (a `Node`) yourself.
3. Run the scene. The sky creates its own `DirectionalLight3D` and `WorldEnvironment` when you do
   not assign yours, and the ocean installs the underwater effect on the active camera.

To make something float, add a `TidewaterBuoyancy` node as a child of a `RigidBody3D` and press
**Generate Probes** in the inspector:

```gdscript
var crate := RigidBody3D.new()
# ... add a CollisionShape3D and a mesh ...
var buoyancy := TidewaterBuoyancy.new()
crate.add_child(buoyancy)
add_child(crate)
buoyancy.generate_probes() # probes and volume from the collision shapes
```

To query the waves from code:

```gdscript
var ocean := TidewaterOcean.get_active()
if ocean.is_ready():
    var height := ocean.get_wave_height(global_position)
    var normal := ocean.get_surface_normal(global_position)
    var wet := ocean.is_underwater(global_position)
```

## Examples

The repository is a Godot project. Open `project.godot` with Godot 4.8 and press **Run**.

- `examples/island/island.tscn` (main scene): a procedural island with a matching seabed, a boat
  you can drive (W A S D), floating crates, a free camera (F) to dive under the water, and a
  settings panel for the sea state, wind, time of day, clouds, water clarity and debug views.
- `examples/minimal/minimal.tscn`: the smallest setup, an ocean, a sky, a camera and a buoy.

## Documentation

- [Getting started](docs/getting-started.md)
- [Ocean](docs/ocean.md): spectrum, sea states, appearance, seabed, surface mesh, queries
- [Sky, lighting and clouds](docs/sky.md)
- [Underwater and caustics](docs/underwater.md)
- [Buoyancy and wakes](docs/buoyancy-and-wakes.md)
- [Custom shaders](docs/custom-shaders.md): the `tw_*` globals and the shader includes
- [Editor tools](docs/editor.md)
- [Architecture and differences from Tidewater](docs/architecture.md)

Every class also has built-in documentation: press F1 in the editor and search for
`TidewaterOcean`, `TidewaterSky`, `TidewaterBuoyancy` and so on.

## Performance

On an Apple M5 (Metal) at 1280×720 the island example runs at 85 to 105 frames per second, and
around 75 to 85 in a storm. The main costs are the clouds (`clouds_quality`,
`clouds_refresh_frames`), the ocean mesh (`grid_resolution`, `lod_levels`) and screen-space
reflections (`TidewaterWaterAppearance.screen_space_reflections`). See
[Architecture](docs/architecture.md#performance) for details.

## Differences from Tidewater

The port follows Tidewater closely, but a few parts work differently in Godot:

- Clouds are rendered into a panorama that is refreshed over a few frames and sampled by the sky,
  the water reflections and the fog, instead of a full-screen ray march every frame.
- Caustics are splatted from one wave cascade into a world-space texture that any material can
  read.
- `TidewaterWake` draws foam trails; it does not simulate the Kelvin wake waves. The water shader
  has a hook for a wake height field if you want to add your own simulation.
- The fishing game, its UI and its assets are not part of the port: this addon is the ocean,
  sky and water technology only.
- A night exposure boost (`TidewaterSky.night_exposure_boost`) keeps nights readable; set it to 0
  for Tidewater's darker nights.

The full list is in [Architecture and differences](docs/architecture.md).

## Credits and license

- Original project: [Tidewater](https://github.com/dgreenheck/tidewater) by Dan Greenheck,
  Copyright (c) 2026 DRG Software Solutions LLC, MIT license.
- Godot port: Copyright (c) 2026 Tidewater for Godot contributors, MIT license.

See [LICENSE](LICENSE) and [CREDITS.md](CREDITS.md) for the full license text and the research
the rendering is based on.
