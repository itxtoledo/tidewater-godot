# Sky, lighting and clouds

`TidewaterSky` (a `Node`) renders a physically based sky and drives the lighting of the scene:

- a `DirectionalLight3D` for the sun or the moon (direction, colour, energy, shadows),
- a `WorldEnvironment` with the Tidewater sky shader, ambient and reflected light from the sky,
  ACES tonemapping and aerial perspective fog,
- the `tw_*` global shader uniforms that the water and your own materials read.

Leave `sun_light` and `world_environment` empty and the node creates internal ones, or assign
your own nodes. Turn off `manage_environment` to keep your own tonemapping and fog settings.

![Sunset](images/sunset.jpg)

## Time of day

| Property | Meaning |
|---|---|
| `time_of_day` | local solar time in hours (0 to 24) |
| `day_speed` | game hours per real second (0 stops the clock) |
| `animate_in_editor` | run the clock in the editor too |
| `latitude`, `declination` | where on Earth and when in the year (Tidewater: 24° and 6°) |
| `north_offset` | rotates the compass: by default east is +X and north is -Z |

`TidewaterSky.sun_direction_from_time(hours, latitude, declination)` is the static function behind
it. When the sun goes below the horizon the moon becomes the key light, the stars come out and
the night ambient light (`night_ambient`) keeps the scene readable.

`night_exposure_boost` (EV) raises the exposure at night like the eye adapting to the dark.
Set it to 0 for Tidewater's original, much darker nights.

## Atmosphere

The atmosphere follows Sébastien Hillaire's 2020 model. Compute shaders build:

- a transmittance table (256 × 64),
- a multiple scattering table (32 × 32),
- a sky-view table (192 × 108) for the current sun and viewer height,
- the sky irradiance and the sun transmittance, read back to light the scene.

The tables are rebuilt when the sun moves or the camera height changes enough.

| Property | Meaning |
|---|---|
| `sun_illuminance` | scene-unit illuminance of the sun (Tidewater uses 11) |
| `sun_disk_intensity` | brightness of the visible sun disk |
| `rayleigh_scale`, `mie_scale`, `mie_anisotropy`, `ozone_scale` | air molecules, haze, forward scattering of the haze, ozone |
| `ground_albedo` | colour of the ground (the sea) seen by the atmosphere |
| `exposure` | tonemapper exposure (0.55 matches Tidewater) |
| `haze_distance` | distance of the aerial perspective fog (0 disables the fog) |
| `shadows` | shadows from the directional light |

## Clouds

![Broken clouds over a storm sea](images/storm.jpg)

The cumulus layer is ray marched through a 3D noise volume (Perlin-Worley shapes and Worley
erosion) and a weather map (coverage, cloud height, cirrus). The result is written into a
panorama around the camera that the sky shader, the water reflections, the ambient light and the
fog all sample. The panorama is refreshed over `clouds_refresh_frames` frames with temporal
accumulation, so the clouds are smooth even at a low cost per frame.

| Property | Meaning |
|---|---|
| `clouds_enabled` | the checkbox on the group header turns the clouds on and off |
| `clouds_coverage` | 0 clear, 0.45 scattered cumulus, 0.6 broken, 0.8 and up overcast |
| `clouds_density` | extinction inside the clouds (1/m) |
| `clouds_bottom`, `clouds_top` | the cloud layer (m) |
| `clouds_cirrus` | high cirrus streaks at 9 km |
| `clouds_wind_speed`, `clouds_wind_direction` | cloud drift |
| `clouds_follow_ocean_wind` | take the wind direction from the ocean |
| `clouds_shadows`, `clouds_shadow_strength`, `clouds_shadow_size` | cloud shadows (a top-down map around the camera) |
| `clouds_quality` | panorama size: Low 1024 × 256, Medium 1536 × 384, High 2048 × 512 |
| `clouds_refresh_frames` | frames to refresh the whole panorama |

Cloud shadows darken the water, the foam and every material that uses the Tidewater lighting
include (see [Custom shaders](custom-shaders.md)).

## Queries

| Method | Returns |
|---|---|
| `TidewaterSky.get_active()` | the sky in the scene (static) |
| `get_sun_direction()`, `get_moon_direction()` | unit vectors towards the sun and the moon |
| `get_key_light_direction()` | the sun by day, the moon at night |
| `get_key_light_irradiance()`, `get_sky_irradiance()` | light at sea level (scene units) |
| `get_night_factor()`, `is_night()` | 0 by day, 1 at night |
| `get_effective_exposure()` | exposure with the night boost |

`lighting_updated` is emitted when the irradiance read back from the GPU refreshed the light
colours (about four times per second).

## Notes

- Keep tonemapping enabled: the sky is in high dynamic range scene units.
- The sky uses Godot's `Sky` with `PROCESS_MODE_INCREMENTAL` radiance maps; the node refreshes the
  radiance when the sun moves by more than a quarter degree, and every second while clouds drift.
- With `manage_environment` on, the node owns the fog: Godot's exponential fog with aerial
  perspective, its density from `haze_distance`.
