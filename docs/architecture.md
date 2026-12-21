# Architecture and differences from Tidewater

This page is for people who want to change the addon, port more of Tidewater, or understand where
the GPU time goes.

## Layout

```text
addons/tidewater/
├── plugin.cfg, plugin.gd        editor plugin (globals, dock, gizmo)
├── core/
│   ├── tidewater_globals.gd     the tw_* global shader uniforms
│   └── tidewater_rd.gd          small RenderingDevice helper (shaders, pipelines, textures, uniform sets)
├── ocean/
│   ├── tidewater_ocean.gd       TidewaterOcean node
│   ├── ocean_simulation.gd      FFT cascades, foam, caustics, read-back (render thread)
│   ├── ocean_surface_lod.gd     CDLOD quadtree selection
│   ├── tidewater_wave_spectrum.gd, tidewater_wave_system.gd
│   ├── tidewater_water_appearance.gd, tidewater_seabed.gd
├── sky/
│   ├── tidewater_sky.gd         TidewaterSky node
│   └── sky_renderer.gd          atmosphere LUTs, clouds, cloud shadows (render thread)
├── post/tidewater_underwater_effect.gd   CompositorEffect
├── physics/tidewater_buoyancy.gd
├── effects/tidewater_wake.gd
├── editor/                      dock and buoyancy gizmo
├── shaders/
│   ├── compute/*.glsl           RDShaderFile compute shaders (#[versions] per kernel)
│   ├── include/*.gdshaderinc    shared code for the addon and your shaders
│   ├── water.gdshader, sky.gdshader, wake_foam.gdshader
├── presets/                     sea state and water appearance resources
└── icons/
```

## Frame flow

**TidewaterSky** (`_process`):

1. computes the sun and moon directions from the time of day,
2. on the render thread (`RenderingServer.call_on_render_thread`), rebuilds the atmosphere tables
   when the sun or the viewer height changed, ray marches a slice of the cloud panorama
   (interleaved over `clouds_refresh_frames` frames) and the cloud shadow map,
3. reads back the sky irradiance and sun transmittance asynchronously
   (`RenderingDevice.buffer_get_data_async`) a few times per second,
4. updates the light, the environment and the `tw_*` globals.

**TidewaterOcean** (`_process`):

1. advances the ocean time and, on the render thread, evolves the spectrum, runs the FFTs of the
   four cascades, builds the displacement, derivatives and foam texture arrays and their mips,
   splats the caustics, and copies a coarse displacement for the CPU,
2. selects the CDLOD patches for the camera and fills the `MultiMesh`,
3. updates the material and the `tw_*` globals, and hands the state the underwater effect needs
   to `TidewaterUnderwaterEffect.publish()`.

The GPU textures reach the shaders without copies: the compute results are wrapped in
`Texture2DRD` and `Texture2DArrayRD` resources and bound as global uniforms.

**TidewaterUnderwaterEffect** runs in the compositor at `POST_TRANSPARENT`, reads the resolved
colour and depth, and applies the water volume in a compute pass.

**Physics**: `TidewaterBuoyancy` and the wave queries only read the CPU copy of the displacement,
so they never wait for the GPU.

## Godot 4.8 features used

| Feature | Used for |
|---|---|
| `RenderingDevice` compute shaders, `RDShaderFile` with `#[versions]` | FFT, atmosphere, clouds, caustics, underwater |
| `Texture2DRD`, `Texture2DArrayRD`, `Texture3D` storage | sharing GPU results with shaders without copies |
| `buffer_get_data_async` | non-blocking read-backs (wave heights, sky irradiance) |
| `UniformSetCacheRD` | per-frame uniform sets in the compositor effect |
| Global shader uniforms | one source of truth for the sun, sky, clouds and waves |
| `CompositorEffect` | underwater fog |
| `Trail3D` (new in 4.8) | boat wakes |
| `GPUParticles3D` | bow spray |
| Shader includes (`.gdshaderinc`) | shared lighting for your materials |
| `MultiMeshInstance3D` | CDLOD ocean surface in one draw |
| `@export_tool_button`, group enable checkboxes, `@export_custom` | inspector UX |
| `EditorDock`, `EditorNode3DGizmoPlugin`, `EditorUndoRedoManager` | editor tools |
| Jolt Physics, `RigidBody3D.get_velocity_at_position()` | buoyancy |

## Differences from Tidewater

Tidewater is a WebGPU application; Godot has its own renderer, so some parts were adapted:

| Area | In this port |
|---|---|
| Clouds | Tidewater ray marches the clouds on screen. The port ray marches them into a panorama around the camera, refreshed over a few frames with temporal accumulation; the sky, the water reflections, the ambient light and the fog all sample it. |
| Sky lighting | A Godot `Sky` resource with the Tidewater sky shader, a `DirectionalLight3D`, and Godot's ambient light, ACES tonemapper and exponential fog with aerial perspective. |
| Underwater | The surface seen from below is in the water shader; the water volume is a `CompositorEffect`. |
| Caustics | Photons are splatted through one cascade into a world-space texture that every material can sample. |
| Wake | Tidewater simulates the Kelvin wake waves. The port draws foam trails (`Trail3D`) and a bow spray, and leaves a height field hook (`tw_wake`) for a simulation. |
| Night | An optional exposure boost at night (`night_exposure_boost`); set it to 0 for the original look. |
| Shore | Shallow water, wave attenuation and shore foam come from a `TidewaterSeabed` height map that you provide or bake. |
| Game | Tidewater's fishing game, user interface and assets are not ported. The addon contains the ocean, sky and water technology only, and the examples are new. |

The constants of the simulation and the shading (spectra, sea states, cascade sizes, absorption
and scattering coefficients, sun illuminance, exposure, atmosphere parameters, cloud layer) follow
Tidewater, so the look stays close to the original at the same settings.

## Performance

Measured on an Apple M5 (Metal, Forward+) at 1280 × 720:

| Scene | Frames per second |
|---|---|
| Island example, breezy sea, clouds medium | 85 to 105 |
| Island example, storm sea, broken clouds | 75 to 85 |
| Minimal example | about 90 |

Where to save time:

| Setting | Effect |
|---|---|
| `TidewaterSky.clouds_quality` | panorama size, the largest cloud cost |
| `TidewaterSky.clouds_refresh_frames` | more frames: cheaper per frame, slower cloud updates |
| `TidewaterSky.clouds_shadows` | skips the shadow march |
| `TidewaterOcean.grid_resolution`, `lod_levels`, `lod_range_factor` | vertex count of the sea |
| `TidewaterWaterAppearance.screen_space_reflections` | skips the screen-space reflection march |
| `TidewaterOcean.caustics` | skips the photon splatting |
| `TidewaterOcean.animate_in_editor` | keeps the editor light |

## Tests

`tests/` holds smoke scenes used during development (ocean, sky, underwater, boat) and
`tests/screenshot_driver.tscn`, which runs any scene with a few settings and saves screenshots
(used for the images of this documentation):

```bash
godot --path . res://tests/screenshot_driver.tscn -- res://examples/island/island.tscn shot 300 time=18.1 hideui=1
```

Screenshots are written to the project's `user://` folder.
