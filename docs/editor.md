# Editor tools

Enabling the plugin (*Project Settings > Plugins > Tidewater*) adds:

## The Tidewater dock

An `EditorDock` (right side by default, it can float) that acts on the `TidewaterOcean` and
`TidewaterSky` of the edited scene (the selected ones first):

- **Add Ocean + Sky to Scene**: adds both nodes to the scene root.
- **Sea State**: Calm, Breezy, Choppy, Storm presets for the ocean's spectrum.
- **Water clarity**: scales absorption and scattering together.
- **Time of day** and **Cloud coverage** sliders for the sky.
- **Debug** view of the ocean.

Every change goes through the editor's undo history.

## Live preview

`TidewaterOcean` and `TidewaterSky` are `@tool` scripts: the waves, the sky, the clouds and the
lighting run in the editor viewport, around the editor camera.

- `TidewaterOcean.animate_in_editor` animates the waves (turn it off to freeze them and save GPU
  time).
- `TidewaterSky.animate_in_editor` runs the clock in the editor when `day_speed` is above 0.
- **Restart Simulation** and **Restart Sky** (inspector buttons) rebuild the GPU resources.

## Buoyancy gizmo

Select a `TidewaterBuoyancy` node to see its probes in the 3D viewport: a cross at each probe and a
vertical line showing `probe_height`. Drag the handles to move probes. **Generate Probes** in the
inspector places them from the parent's collision shapes.

## Presets

`addons/tidewater/presets/` contains ready-made resources:

| File | Type |
|---|---|
| `sea_calm.tres`, `sea_breezy.tres`, `sea_choppy.tres`, `sea_storm.tres` | `TidewaterWaveSpectrum` |
| `water_clear_tropical.tres`, `water_coastal.tres` | `TidewaterWaterAppearance` |

Drag them onto the `spectrum` and `appearance` properties of the ocean, or duplicate them to make
your own.

## Global shader uniforms

On enable, the plugin writes the `tw_*` globals into *Project Settings > Shader Globals* and saves
the project settings. They are not removed when you disable the plugin, because materials that
use them would stop compiling.

## Built-in documentation

Every class, property and method has documentation comments. Press F1 (*Search Help*) and type
`Tidewater` to browse them.
