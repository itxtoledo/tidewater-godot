// Tidewater: lighting helpers for your own spatial materials (terrain, rocks, boats, props).
//
// Include it in a spatial shader and call the helpers from light() so surfaces under the water
// get refraction caustics and the light absorbed by the water above them, and every surface gets
// the cloud shadows:
//
//   #include "res://addons/tidewater/shaders/include/tidewater_lighting.gdshaderinc"
//
//   varying vec3 l_world; // light() cannot read the position: pass it from fragment()
//   void fragment() { l_world = (INV_VIEW_MATRIX * vec4(VERTEX, 1.0)).xyz; ... }
//   void light() {
//       vec3 k = tw_key_light_factor(l_world, LIGHT_IS_DIRECTIONAL);
//       DIFFUSE_LIGHT += k * ATTENUATION * LIGHT_COLOR * max(dot(NORMAL, LIGHT), 0.0) / TW_PI;
//   }
//
// (Godot's LIGHT_COLOR already includes PI: the Lambert term is LIGHT_COLOR * cos / PI.)
//
//   float tw_water_depth_at(vec3 world_pos)           depth below the animated surface (m, <= 0 above)
//   float tw_caustics_at(vec3 world_pos)              caustics factor (1 = no caustics)
//   vec3  tw_underwater_transmittance(vec3 world_pos) sunlight transmittance through the water above
//   vec3  tw_key_light_factor(vec3 world_pos, bool directional)
//                                                     all of it for the key light (1 above the water)

#ifndef TIDEWATER_LIGHTING_INC
#define TIDEWATER_LIGHTING_INC

#include "res://addons/tidewater/shaders/include/tidewater_common.gdshaderinc"

float tw_water_depth_at(vec3 world_pos) {
	if (tw_ocean_state.z < 0.5) {
		return tw_sea_level - world_pos.y;
	}
	return tw_water_height_at(world_pos.xz) - world_pos.y;
}

float tw_caustics_at(vec3 world_pos) {
	float strength = tw_ocean_state.w;
	if (strength <= 0.0) {
		return 1.0;
	}
	float depth = tw_water_depth_at(world_pos);
	if (depth <= 0.0) {
		return 1.0;
	}
	vec2 uv = world_pos.xz / tw_caustics_params.x;
	vec2 c = texture(tw_caustics, uv).rg;
	float k = tw_sat((depth - tw_caustics_params.y) / max(tw_caustics_params.z - tw_caustics_params.y, 0.01));
	float pattern = mix(c.r, c.g, k);
	// fade in just below the surface, and out with depth (the pattern blurs)
	float fade = smoothstep(0.0, 0.35, depth) * exp(-depth / 40.0);
	return max(mix(1.0, pattern, strength * fade), 0.0);
}

vec3 tw_underwater_transmittance(vec3 world_pos) {
	float depth = tw_water_depth_at(world_pos);
	if (depth <= 0.0) {
		return vec3(1.0);
	}
	vec3 sigma_t = tw_water_absorption + tw_water_scattering;
	// the refracted sun travels a little more than the depth (Snell)
	vec3 lr = refract(-tw_sun_direction, vec3(0.0, 1.0, 0.0), 1.0 / TW_IOR);
	float down = max(-lr.y, 0.2);
	return exp(-sigma_t * depth / down);
}

vec3 tw_key_light_factor(vec3 world_pos, bool directional) {
	if (!directional) {
		return vec3(1.0);
	}
	return tw_underwater_transmittance(world_pos) * tw_caustics_at(world_pos) * tw_cloud_shadow_at(world_pos);
}

#endif
