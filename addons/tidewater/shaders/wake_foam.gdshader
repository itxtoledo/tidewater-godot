// Foam ribbon for TidewaterWake (drawn by a Trail3D). The ribbon is draped on the animated water
// surface in the vertex shader and textured with the ocean's foam pattern: fresh, dense foam at
// the boat, breaking up into streaks and bubbles as it ages.
shader_type spatial;
render_mode blend_mix, depth_draw_never, cull_disabled, world_vertex_coords;

#include "res://addons/tidewater/shaders/include/tidewater_common.gdshaderinc"

uniform sampler2D foam_pattern : filter_linear_mipmap, repeat_enable;
uniform float foam_scale = 0.18;
uniform float opacity : hint_range(0.0, 1.0) = 0.9;
uniform float lift = 0.06;
// 0..1: how much the trail still emits (speed of the boat)
uniform float intensity : hint_range(0.0, 1.0) = 1.0;
// debug: show the ribbon UVs
uniform bool debug_uv = false;

varying vec3 v_world;

// water height with the fine mips (the coarse CPU-grade lookup would cut through the crests)
float water_height_fine(vec2 xz) {
	if (tw_ocean_state.z < 0.5) {
		return tw_sea_level;
	}
	vec2 x0 = xz;
	for (int i = 0; i < 3; i++) {
		x0 = xz - tw_ocean_displacement_at(x0, 0.5).xz;
	}
	return tw_sea_level + tw_ocean_displacement_at(x0, 0.0).y;
}

void vertex() {
	// drape the ribbon on the waves
	VERTEX.y = water_height_fine(VERTEX.xz) + lift;
	v_world = VERTEX;
}

void fragment() {
	if (debug_uv) {
		ALBEDO = vec3(UV, 0.0);
		ALPHA = 1.0;
	} else {
		// UV.x: along the trail (0 = newest), UV.y: across
		float age = clamp(UV.x, 0.0, 1.0);
		float across = abs(UV.y * 2.0 - 1.0);
		// same thresholding as the water's whitecaps: coverage drops as the foam ages and spreads
		vec2 fuv = v_world.xz * foam_scale;
		vec4 p1 = texture(foam_pattern, fuv);
		vec2 r2 = vec2(fuv.x * 0.8 - fuv.y * 0.6, fuv.x * 0.6 + fuv.y * 0.8);
		vec4 p2 = texture(foam_pattern, r2 * 2.37 + vec2(0.31, 0.77));
		float pattern = p1.x * 0.62 + p2.x * 0.38;
		float coverage = pow(1.0 - age, 1.6) * (1.0 - across * across) * 1.05;
		float thresh = 1.05 - coverage * 1.1;
		float a = smoothstep(thresh - 0.07, thresh + 0.07, pattern) * (p1.y * 0.25 + 0.8);
		a *= 1.0 - smoothstep(0.8, 1.0, across);
		ALBEDO = vec3(0.92, 0.95, 0.96);
		ALPHA = a * opacity * intensity;
	}
	// the ribbon lies flat on the water: light it as an upward surface from both sides
	NORMAL = normalize((VIEW_MATRIX * vec4(0.0, 1.0, 0.0, 0.0)).xyz);
	ROUGHNESS = 0.9;
	SPECULAR = 0.2;
}
