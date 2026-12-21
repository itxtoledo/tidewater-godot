// Island terrain for the Tidewater example: sand, grass and rock by height and slope, wet sand in
// the swash zone, and the Tidewater lighting (cloud shadows; caustics and absorbed sunlight under
// the water) for the key light.
shader_type spatial;

#include "res://addons/tidewater/shaders/include/tidewater_lighting.gdshaderinc"

uniform vec3 sand_color : source_color = vec3(0.82, 0.74, 0.58);
uniform vec3 wet_sand_color : source_color = vec3(0.55, 0.48, 0.36);
uniform vec3 seabed_color : source_color = vec3(0.78, 0.72, 0.6);
uniform vec3 grass_color : source_color = vec3(0.32, 0.42, 0.16);
uniform vec3 dry_grass_color : source_color = vec3(0.55, 0.52, 0.28);
uniform vec3 rock_color : source_color = vec3(0.38, 0.35, 0.32);
uniform float beach_height = 2.2;

varying vec3 v_world;
varying vec3 v_normal;
varying vec3 l_world;

void vertex() {
	v_world = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	v_normal = normalize((MODEL_MATRIX * vec4(NORMAL, 0.0)).xyz);
}

float hash12(vec2 p) {
	vec3 p3 = fract(vec3(p.xyx) * 0.1031);
	p3 += dot(p3, p3.yzx + 33.33);
	return fract((p3.x + p3.y) * p3.z);
}

float vnoise(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	vec2 u = f * f * (3.0 - 2.0 * f);
	return mix(mix(hash12(i), hash12(i + vec2(1, 0)), u.x), mix(hash12(i + vec2(0, 1)), hash12(i + vec2(1, 1)), u.x), u.y);
}

float fbm(vec2 p) {
	return vnoise(p) * 0.5 + vnoise(p * 2.1) * 0.25 + vnoise(p * 4.3) * 0.125 + vnoise(p * 8.7) * 0.0625;
}

void fragment() {
	float h = v_world.y - tw_sea_level;
	float slope = 1.0 - v_normal.y;
	float n = fbm(v_world.xz * 0.08);
	float fine = fbm(v_world.xz * 1.7);
	// sand ripples under the water
	float ripples = sin(dot(v_world.xz, vec2(1.9, 0.7)) + n * 9.0) * 0.5 + 0.5;
	vec3 sand = mix(seabed_color * (0.85 + 0.15 * ripples), sand_color, smoothstep(-1.5, 0.5, h));
	sand *= 0.88 + 0.24 * fine;
	vec3 grass = mix(grass_color, dry_grass_color, smoothstep(0.35, 0.75, n)) * (0.8 + 0.4 * fine);
	vec3 col = mix(sand, grass, smoothstep(beach_height, beach_height + 1.6 + n * 2.0, h));
	col = mix(col, rock_color * (0.75 + 0.5 * fine), smoothstep(0.32, 0.5, slope + n * 0.1));
	// wet sand: a band above the mean water line, darker and glossy
	float wet = smoothstep(1.4, 0.0, h) * (1.0 - smoothstep(0.32, 0.5, slope));
	col = mix(col, wet_sand_color * (0.9 + 0.2 * fine), wet * smoothstep(-0.8, 0.0, h));
	ALBEDO = col;
	ROUGHNESS = mix(0.92, 0.35, wet * smoothstep(-0.8, 0.0, h));
	SPECULAR = 0.35;
	l_world = v_world;
}

void light() {
	vec3 k = tw_key_light_factor(l_world, LIGHT_IS_DIRECTIONAL);
	float ndl = max(dot(NORMAL, LIGHT), 0.0);
	DIFFUSE_LIGHT += k * ATTENUATION * LIGHT_COLOR * ndl * TW_INV_PI;
	// a soft specular sheen for the wet sand
	vec3 H = normalize(LIGHT + VIEW);
	float a = ROUGHNESS * ROUGHNESS;
	float a2 = a * a;
	float ndh = max(dot(NORMAL, H), 0.0);
	float d = a2 / (TW_PI * pow(ndh * ndh * (a2 - 1.0) + 1.0, 2.0));
	SPECULAR_LIGHT += k * ATTENUATION * LIGHT_COLOR * ndl * d * 0.04 * 0.25;
}
