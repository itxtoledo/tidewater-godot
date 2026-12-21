# Ocean

`TidewaterOcean` (a `Node3D`) simulates and draws an infinite sea around the camera. Its
behaviour is split into resources so you can share and swap them:

| Property | Resource | What it holds |
|---|---|---|
| `spectrum` | `TidewaterWaveSpectrum` | the waves: wind sea and swell, choppiness, depth, whitecaps |
| `appearance` | `TidewaterWaterAppearance` | the look: water colour, reflections, foam, sea detail |
| `seabed` | `TidewaterSeabed` | the sea floor height map for shallow water (optional) |

The node's global Y position is the mean sea level.

## How the waves are made

Every frame, compute shaders:

1. build the initial spectrum when the sea state changes (two wave systems, the local wind sea and
   a swell, each a JONSWAP spectrum with the TMA depth correction and directional spreading),
2. evolve it in time and run 2D inverse FFTs of 256 × 256 for four **cascades** covering
   733 m, 157 m, 33.3 m and 7.1 m tiles (`spectrum.cascade_sizes`),
3. write the displacement (x, y, z) and the derivatives of every cascade in texture arrays, with
   a Jacobian-based foam term that persists and decays over time, and full mip chains.

The water shader displaces a CDLOD quadtree mesh with the four cascades and shades it. A coarse
copy of the displacement is read back asynchronously for the CPU queries.

## Wave spectrum

`TidewaterWaveSpectrum`:

| Property | Default | Meaning |
|---|---|---|
| `local_waves` | Breezy | `TidewaterWaveSystem` for the wind sea |
| `swell` | | `TidewaterWaveSystem` for the long swell from distant weather |
| `choppiness` | 0.9 | horizontal displacement: sharper crests, wider troughs |
| `depth` | 500 m | water depth for the TMA correction (open sea) |
| `seed` | 1337 | random phases |
| `cascade_sizes` | 733, 157, 33.3, 7.1 | tile sizes (m) of the four cascades |
| `foam_bias`, `foam_gain`, `foam_decay`, `foam_add` | | whitecap creation and persistence |

`TidewaterWaveSystem`:

| Property | Meaning |
|---|---|
| `scale` | overall amplitude multiplier |
| `wind_speed` | wind speed at 10 m (m/s) |
| `wind_direction` | direction the waves travel toward (degrees, 0 = +X, 90 = +Z) |
| `fetch` | distance over which the wind blows (km): longer fetch, longer and higher waves |
| `spread_blend` | directional spreading: 0 plain cos², 1 frequency-dependent (Donelan-Banner) |
| `swell` | narrows the spreading: 0 for a wind sea, about 1 for long parallel swell crests |
| `peak_enhancement` | JONSWAP gamma (3.3 is the standard value) |
| `short_waves_fade` | damps the shortest waves |

### Sea states

`spectrum.apply_sea_state(state, wind_direction := 25.0, whitecaps := -1.0)` sets both wave
systems and the whitecaps like Tidewater's presets:

| State | Wind | Fetch | Significant wave height |
|---|---|---|---|
| `CALM` | 3.5 m/s | 40 km | about 0.3 m |
| `BREEZY` | 7 m/s | 120 km | about 1.2 m (the default) |
| `CHOPPY` | 12 m/s | 300 km | about 3.6 m |
| `STORM` | 20 m/s | 900 km | about 10 m |

Ready-made resources are in `addons/tidewater/presets/sea_*.tres`; drag one onto `spectrum`.
`spectrum.get_significant_wave_height()` estimates Hs from the spectrum, and
`spectrum.set_whitecaps(amount)` changes the foam amount alone (0 to 1).

Changing any spectrum property rebuilds the initial spectrum on the GPU (`spectrum_rebuilt` is
emitted when done). The `TidewaterOcean.amplitude` property scales the waves without a rebuild,
and `time_scale` speeds the animation up or down.

## Appearance

`TidewaterWaterAppearance`:

| Property | Meaning |
|---|---|
| `absorption`, `scattering` | per-channel coefficients (1/m) of the water body; they also drive the underwater fog |
| `backscatter`, `subsurface` | light scattered back out of the water and glow through thin crests |
| `roughness` | micro roughness of the surface (sun glint width) |
| `reflection_strength`, `screen_space_reflections` | sky and screen-space reflections |
| `foam_intensity`, `foam_coverage`, `foam_scale` | foam brightness, amount and pattern size |
| `gust_amount`, `slick_amount`, `windrow_amount` | wind gust patches, calm slicks and wind streaks |
| `shore_foam_width` | width of the foam band along the coast (needs a seabed) |

`set_clarity(clarity)` scales absorption and scattering together: 1 is Tidewater's tropical sea,
higher is clearer, lower is murkier. `addons/tidewater/presets/water_*.tres` has two examples.

## Seabed and shallow water

`TidewaterSeabed` is a height map of the sea floor in world space:

| Property | Meaning |
|---|---|
| `height_texture` | world heights (m) in the red channel of a float texture |
| `world_origin` | world X and Z of the texture's corner |
| `world_size` | world size covered by the texture (m) |

Inside the rectangle the ocean knows the depth: each cascade fades where the water is shallower
than its wavelength allows, the water turns turquoise over sand, a foam band follows the
shoreline and the water surface is hidden under dry land. Outside the rectangle the sea is deep.

Build one with:

- `TidewaterSeabed.create_from_function(height_func, origin, size, resolution := 256)`,
  where `height_func` is a `Callable(x: float, z: float) -> float`,
- `TidewaterSeabed.create_from_image(image, origin, size)` for an `Image.FORMAT_RF` or `FORMAT_RH`
  height map,
- `TidewaterSeabed.bake_from_colliders(world, origin, size, resolution, ceiling, floor_height, collision_mask)`,
  which casts rays straight down against the physics colliders.

`get_height_at(xz)` reads a height back on the CPU. Save a seabed as a `.tres` to avoid rebuilding
it at runtime.

## Surface mesh

The surface is a CDLOD quadtree: square patches of `grid_resolution` quads, the smallest
`leaf_size` metres wide, doubling over `lod_levels` levels, with vertex morphing between levels.
All patches are instances of one `MultiMeshInstance3D`, culled against the camera frustum on
the CPU. `lod_range_factor` sets how far each level reaches: higher values give more detail in the
distance for more vertices.

| Setting | Lower | Higher |
|---|---|---|
| `grid_resolution` (16, 32, 48, 64) | faster, coarser waves | finer waves near the camera |
| `leaf_size` | finer close-up mesh | fewer vertices |
| `lod_levels` | the sea ends closer (fog hides it) | reaches farther |

## Wave queries

All queries are synchronous and run on the CPU from the read-back displacement (one or two frames
behind the GPU), so they are cheap enough to call hundreds of times per frame.

| Method | Returns |
|---|---|
| `TidewaterOcean.get_active()` | the ocean in the scene (static) |
| `is_ready()` | `true` once the first read-back arrived |
| `get_sea_level()` | the node's global Y |
| `get_wave_height(world_pos)` | height of the surface above `world_pos.xz` |
| `get_surface_normal(world_pos, epsilon := 0.35)` | surface normal there |
| `get_depth_below_surface(world_pos)` | how deep `world_pos` is (negative above the water) |
| `is_underwater(world_pos)` | `get_depth_below_surface(world_pos) > 0` |
| `get_displacement_at_rest(rest_xz)` | displacement of the water particle whose rest position is `rest_xz` |
| `get_camera_water_height()` | water height under the camera |

The surface moves horizontally as well as vertically (the crests lean), so
`get_wave_height()` solves for the water particle that ends up above `world_pos` with a few
fixed-point iterations.

The GPU textures are available too, for your own shaders or compute passes:
`get_displacement_texture()` and `get_derivatives_texture()` (`TextureLayered`, one layer per
cascade), `get_foam_texture()` (the foam pattern) and `get_water_material()`.

## Debug views

`debug_view` replaces the water shading with: back faces, normals, foam, refracted path length and
screen-space reflection weight, the undisplaced grid, or the refracted scene. It is also in the
Tidewater dock.

## In the editor

The ocean animates in the editor around the editor camera (`animate_in_editor`), which is handy to
judge a sea state, but it costs GPU time while you work. **Restart Simulation** in the inspector
rebuilds all GPU resources.
