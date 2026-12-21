# Getting started

This page takes you from an empty Godot 4.8 project to a scene with an ocean, a sky, a floating
object and a boat wake.

## 1. Install the addon

1. Copy `addons/tidewater` into your project, keeping the path `res://addons/tidewater`.
2. Make sure the project uses the **Forward+** renderer (*Project Settings > Rendering >
   Renderer*). The addon runs compute shaders on the `RenderingDevice`, which the Compatibility
   renderer does not have.
3. Enable the plugin in *Project > Project Settings > Plugins*.

When the plugin is enabled it adds the `tw_*` global shader uniforms to *Project Settings > Shader
Globals* and saves `project.godot`. The water, sky and foam shaders of the addon (and your own
shaders that include the Tidewater helpers) read those globals, so they must exist before the
shaders compile. If the nodes run in a project where the plugin was never enabled they register
the globals at runtime, which works in exported games, but the editor will show shader errors
until the plugin is enabled.

> Disabling the plugin does **not** remove the globals: materials that use them would stop
> compiling. Remove them by hand in *Shader Globals* if you uninstall the addon.

## 2. Ocean and sky

Open a 3D scene that has a `Camera3D`, then either:

- press **Add Ocean + Sky to Scene** in the **Tidewater** dock, or
- add a `TidewaterOcean` node and a `TidewaterSky` node from the *Create New Node* dialog.

That is all you need. In the editor the ocean animates around the editor camera (turn off
`animate_in_editor` to freeze it) and the sky follows `time_of_day`.

The **ocean** is an infinite sea centred on the camera. Its node's global Y position is the mean
sea level; its X and Z do not matter. It uses the camera of the viewport unless you assign one to
`camera`.

The **sky** drives a `DirectionalLight3D` and a `WorldEnvironment`. If you do not assign yours
(`sun_light`, `world_environment`) it creates internal ones. With `manage_environment` on it also
sets the tonemapper (ACES, exposure 0.55), the ambient light and the aerial perspective fog; turn
it off to keep full control of your `Environment` (keep a sky background with the material the
node assigns, ambient light from the sky, and ACES tonemapping for the intended look).

Try the sea states from the dock (Calm, Breezy, Choppy, Storm) and drag the time of day slider.

## 3. Something that floats

```text
Crate (RigidBody3D, mass 300)
├── CollisionShape3D (BoxShape3D 1 × 1 × 1)
├── MeshInstance3D
└── TidewaterBuoyancy
```

Select the `TidewaterBuoyancy` node and press **Generate Probes** in the inspector: it places eight
probes over the bounding box of the collision shapes and sets the `volume` and `probe_height`.
A body floats when its mass is lower than `volume × water_density` (1025 kg/m³): a 1 m³ box of
300 kg floats with about 30 % of it under water.

The probes are drawn in the 3D viewport and can be dragged. See
[Buoyancy and wakes](buoyancy-and-wakes.md) for tuning.

## 4. A boat with a wake

Add a `TidewaterWake` node as a child of the boat's `RigidBody3D`, at the stern and at the
waterline. Set `stern_width` to about the width of the transom and `bow_distance` to the distance
from the wake node to the bow. Push the boat (for example with `apply_force()` from a script) and
foam trails appear behind it.

`examples/shared/boat.gd` is a complete small boat with a procedural hull, buoyancy, a wake,
throttle and rudder.

## 5. Your own materials

Terrain, rocks and props look better when they get the same cloud shadows as the water, and
caustics and light absorption under the surface. Include the lighting helpers in a spatial shader:

```glsl
shader_type spatial;
#include "res://addons/tidewater/shaders/include/tidewater_lighting.gdshaderinc"

varying vec3 l_world;

void fragment() {
	ALBEDO = vec3(0.8, 0.7, 0.55);
	l_world = (INV_VIEW_MATRIX * vec4(VERTEX, 1.0)).xyz;
}

void light() {
	vec3 k = tw_key_light_factor(l_world, LIGHT_IS_DIRECTIONAL);
	DIFFUSE_LIGHT += k * ATTENUATION * LIGHT_COLOR * max(dot(NORMAL, LIGHT), 0.0) / TW_PI;
}
```

See [Custom shaders](custom-shaders.md) for everything the includes provide.

## 6. Shallow water

Out of the box the sea is deep everywhere. To get turquoise shallows, waves that flatten near the
coast and shore foam, give the ocean a `TidewaterSeabed` describing the height of the sea floor:

```gdscript
# from a height function (world x, z) -> world y
ocean.seabed = TidewaterSeabed.create_from_function(my_terrain.height_at, Vector2(-700, -700), Vector2(1400, 1400), 256)

# or baked from the physics colliders of the scene (terrain, rocks, piers)
ocean.seabed = TidewaterSeabed.bake_from_colliders(get_world_3d(), Vector2(-700, -700), Vector2(1400, 1400))
```

`examples/island` builds its terrain and its seabed from the same function.

## Next steps

- [Ocean](ocean.md): wave spectrum, appearance, the surface mesh and wave queries.
- [Sky, lighting and clouds](sky.md).
- [Underwater and caustics](underwater.md).
- [Editor tools](editor.md).
