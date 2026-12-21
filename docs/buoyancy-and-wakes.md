# Buoyancy and wakes

![A boat with a foam wake](images/wake.jpg)

## TidewaterBuoyancy

Add a `TidewaterBuoyancy` node as a child of a `RigidBody3D` and the body floats on the waves.

```text
Boat (RigidBody3D, mass 1100)
├── CollisionShape3D
├── MeshInstance3D
├── TidewaterBuoyancy
└── TidewaterWake
```

The body is sampled at a few **probes**, points in the buoyancy node's local space, usually spread
over the bottom of the hull. Every physics frame, for each probe:

1. the water height above the probe comes from `TidewaterOcean.get_wave_height()` (CPU, no GPU
   stall),
2. the submerged fraction goes from 0 to 1 over `probe_height`, centred on the probe (half
   submerged when the probe is exactly at the surface),
3. an Archimedes force `water_density × g × volume / probe_count × fraction` pushes up at the
   probe,
4. the probe's velocity (from `RigidBody3D.get_velocity_at_position()`) is dragged towards the
   velocity of the water particles, so objects drift with the waves instead of sliding on them.

| Property | Meaning |
|---|---|
| `probes` | probe positions (local space) |
| `volume` | total displaced volume when fully submerged (m³) |
| `probe_height` | height over which a probe goes from dry to fully submerged (m) |
| `water_density` | 1025 kg/m³ for sea water |
| `linear_drag`, `angular_drag` | water resistance |
| `follow_waves` | 0: drag towards still water, 1: towards the moving water |
| `ocean` | the ocean to float on (empty: `TidewaterOcean.get_active()`) |
| `debug_draw` | draw the probes at runtime |

Signals: `entered_water`, `exited_water`. Read `submerged_fraction` for the current fraction of the
body under the water (0 to 1).

### Tuning

- **Generate Probes** (inspector button, or `generate_probes()` from code) puts eight probes on the
  bounding box of the parent's collision shapes, and sets `volume` to 60 % of the box and
  `probe_height` to half its height.
- A body floats when `mass < volume × water_density`. The waterline sits where
  `mass = submerged volume × water_density`.
- More probes give smoother motion. Four to eight are enough for a small boat; long ships want
  more along the keel.
- Lower the parent's centre of mass (`center_of_mass_mode = CUSTOM`) to keep boats upright.
- Probes are drawn in the 3D viewport when the node is selected and can be dragged with the
  handles (with undo).

## TidewaterWake

`TidewaterWake` draws a foam wake behind a moving boat with Godot 4.8's `Trail3D`. Add it as a
child of the boat at the stern, at the waterline.

- Two trails start at the stern corners, `stern_width` apart, and a wider one in the middle (the
  propeller wash).
- The trails are kept level whatever the boat's roll and pitch, and their shader drapes them on
  the animated sea and textures them with the ocean's foam pattern: dense foam at the stern that
  breaks up into streaks and bubbles as it ages and spreads.
- A spray of droplets (`GPUParticles3D`) is emitted at the bow, `bow_distance` ahead, above
  `spray_speed`.

| Property | Meaning |
|---|---|
| `stern_width` | distance between the two stern trails (m) |
| `bow_distance` | bow position along -Z from the node (m) |
| `foam_lifetime` | how long the foam stays (s) |
| `trail_width` | width of the side trails (m); they spread as they age |
| `full_speed` | speed at which the wake reaches full intensity (m/s) |
| `min_speed` | no foam under this speed (m/s) |
| `spray_speed` | bow spray above this speed (m/s); 0 disables it |
| `ocean` | the ocean whose foam pattern is used |

The wake measures the node's own horizontal speed, so it works for any moving object, not only
rigid bodies.

> Tidewater also simulates the Kelvin wake waves (the V-shaped ripples) with a wave solver. The
> port draws the foam only. The water shader has a hook for a wake height field
> (`tw_wake`, see [Custom shaders](custom-shaders.md#wake-height-field)) if you want to add your
> own simulation.

## Example

`examples/shared/boat.gd` builds a complete boat in code: a procedural hull mesh, a box collider,
a lowered centre of mass, eight buoyancy probes, a wake, a propeller force that only pushes while
the propeller is in the water, a speed-dependent rudder and a keel force against sideways drift.
