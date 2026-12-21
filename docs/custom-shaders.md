# Custom shaders

Tidewater shares its state with every shader through **global shader uniforms** (all named
`tw_*`) and offers three shader includes to read them. With them your terrain, rocks, docks and
props get the same cloud shadows as the water, and caustics and absorbed sunlight under the
surface.

## Includes

| Include | Contents |
|---|---|
| `res://addons/tidewater/shaders/include/tidewater_common.gdshaderinc` | the global uniforms, constants and basic helpers |
| `res://addons/tidewater/shaders/include/tidewater_lighting.gdshaderinc` | lighting helpers for spatial materials (includes common) |
| `res://addons/tidewater/shaders/include/tidewater_sky.gdshaderinc` | atmosphere, sun, moon, stars and clouds lookups (includes common) |

### tidewater_common

| Function | Returns |
|---|---|
| `float tw_cloud_shadow_at(vec3 world_pos)` | cloud shadow transmittance: 1 in the sun, lower under the clouds |
| `vec3 tw_ocean_displacement_at(vec2 xz, float level)` | displacement of the four cascades at a rest position (`level`: texture mip) |
| `float tw_water_height_at(vec2 xz)` | water height at a world position (from coarse mips) |
| `float tw_fresnel_dielectric(float cos_i, float eta)` | exact Fresnel reflectance |
| `float tw_phase_hg(float cos_t, float g)` | Henyey-Greenstein phase function |
| `float tw_sat(float x)` | clamp to 0..1 |

Constants: `TW_PI`, `TW_INV_PI`.

### tidewater_lighting

| Function | Returns |
|---|---|
| `float tw_water_depth_at(vec3 world_pos)` | depth below the animated surface (m, 0 or less above the water) |
| `float tw_caustics_at(vec3 world_pos)` | caustics factor (1 = none) |
| `vec3 tw_underwater_transmittance(vec3 world_pos)` | sunlight transmittance through the water above the point |
| `vec3 tw_key_light_factor(vec3 world_pos, bool directional)` | all of the above for the key light: cloud shadow, caustics, absorption (1 for other lights) |

`light()` in a Godot spatial shader cannot read the vertex position, so pass it from `fragment()`
in a varying:

```glsl
shader_type spatial;
#include "res://addons/tidewater/shaders/include/tidewater_lighting.gdshaderinc"

uniform vec3 albedo : source_color = vec3(0.7, 0.6, 0.5);
varying vec3 l_world;

void fragment() {
	ALBEDO = albedo;
	l_world = (INV_VIEW_MATRIX * vec4(VERTEX, 1.0)).xyz;
}

void light() {
	vec3 k = tw_key_light_factor(l_world, LIGHT_IS_DIRECTIONAL);
	DIFFUSE_LIGHT += k * ATTENUATION * LIGHT_COLOR * max(dot(NORMAL, LIGHT), 0.0) / TW_PI;
}
```

Godot multiplies `DIFFUSE_LIGHT` by the albedo itself, and its `LIGHT_COLOR` already includes π,
hence the division. Add your own specular term in `light()` if the material needs one (see
`examples/island/terrain.gdshader` for wet sand). `examples/shared/tidewater_lit.gdshader` is a
complete general-purpose material: triplanar texture, colour variation and a wet look below the
sea level.

### tidewater_sky

`tw_sky_view_radiance(dir)` and `tw_sky_reflection_radiance(dir)` return the sky (with clouds) in a
direction, as seen and as reflected; `tw_transmittance_to_space(dir)`, `tw_sky_sun_disk(dir)`,
`tw_sky_stars(dir)`, `tw_sky_moon(dir)` and `tw_clouds_sample(dir)` give the parts. Use them for
custom reflections, glass, or a skybox of your own.

## Global uniforms

The plugin registers these in *Project Settings > Shader Globals*. They are written by
`TidewaterSky` and `TidewaterOcean` every frame; read them, do not write them.

| Uniform | Type | Content |
|---|---|---|
| `tw_sun_direction` | vec3 | direction towards the key light (sun or moon) |
| `tw_sun_color` | vec3 | key light radiance at sea level (scene units) |
| `tw_true_sun_direction` | vec3 | direction towards the sun, even at night |
| `tw_moon_direction` | vec3 | direction towards the moon |
| `tw_sky_irradiance` | vec3 | sky light on a horizontal surface |
| `tw_horizon_color` | vec3 | sky colour at the horizon |
| `tw_atmosphere` | vec4 | atmosphere scales (Rayleigh, Mie, Mie g, ozone) |
| `tw_sky_state` | vec4 | night factor, stars, cloud coverage, time |
| `tw_transmittance_lut`, `tw_sky_view_lut` | sampler2D | atmosphere tables |
| `tw_clouds_panorama` | sampler2D | cloud panorama (radiance, transmittance) |
| `tw_cloud_shadow`, `tw_cloud_shadow_params` | sampler2D, vec4 | cloud shadow map and its placement |
| `tw_sea_level` | float | mean sea level |
| `tw_wind` | vec4 | wind direction (xy), wind speed, ocean time |
| `tw_water_absorption`, `tw_water_scattering` | vec3 | water body coefficients (1/m) |
| `tw_ocean_displacement`, `tw_ocean_derivatives` | sampler2DArray | the four cascades |
| `tw_ocean_cascades` | vec4 | cascade tile sizes (m) |
| `tw_ocean_state` | vec4 | amplitude, water height at the camera, enabled, caustics strength |
| `tw_caustics`, `tw_caustics_params` | sampler2D, vec4 | caustics texture (shallow, deep) and its tiling and depths |
| `tw_wake`, `tw_wake_params` | sampler2D, vec4 | optional wake height field (see below) |

## Wake height field

The water shader can add a local height field to the waves, for wake waves, explosions, or
anything your own simulation produces. Write a texture with
`(height, dh/dx, dh/dz, foam)` per texel covering a square window of the sea, and set:

```gdscript
RenderingServer.global_shader_parameter_set(&"tw_wake", my_texture)
# xy: world X, Z of the window's corner, z: 1 / window size (m), w: 1 to enable
RenderingServer.global_shader_parameter_set(&"tw_wake_params", Vector4(corner.x, corner.y, 1.0 / size, 1.0))
```

The shader adds the height to the displacement, the slopes to the normal and the foam to the
whitecaps, fading at the edges of the window. A `Texture2DRD` written by a compute shader on
the `RenderingDevice` is the efficient way to feed it.
