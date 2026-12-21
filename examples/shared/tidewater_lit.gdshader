// A simple PBR-ish material lit like the Tidewater water: cloud shadows, and under the water,
// refraction caustics and the sunlight absorbed by the water above. Used by the examples for sand,
// rock and hulls. Copy it as a starting point for your own materials.
shader_type spatial;

#include "res://addons/tidewater/shaders/include/tidewater_lighting.gdshaderinc"

uniform vec3 albedo : source_color = vec3(0.76, 0.69, 0.55);
uniform sampler2D albedo_texture : source_color, filter_linear_mipmap_anisotropic, repeat_enable, hint_default_white;
uniform float uv_scale = 0.25;
uniform float roughness : hint_range(0.0, 1.0) = 0.9;
// procedural variation (sand ripples, rock blotches)
uniform float variation : hint_range(0.0, 1.0) = 0.35;
uniform bool triplanar = true;

varying vec3 v_world;
varying vec3 v_world_normal;
// fragment -> light (light() has no access to the position)
varying vec3 l_world;

void vertex() {
	v_world = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	v_world_normal = normalize((MODEL_MATRIX * vec4(NORMAL, 0.0)).xyz);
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

void fragment() {
	vec3 tex;
	if (triplanar) {
		vec3 w = pow(abs(v_world_normal), vec3(4.0));
		w /= dot(w, vec3(1.0));
		tex = texture(albedo_texture, v_world.zy * uv_scale).rgb * w.x
			+ texture(albedo_texture, v_world.xz * uv_scale).rgb * w.y
			+ texture(albedo_texture, v_world.xy * uv_scale).rgb * w.z;
	} else {
		tex = texture(albedo_texture, UV).rgb;
	}
	float n = vnoise(v_world.xz * 0.15) * 0.6 + vnoise(v_world.xz * 1.3) * 0.4;
	float ripples = sin(dot(v_world.xz, vec2(1.7, 0.6)) + vnoise(v_world.xz * 0.4) * 6.0) * 0.5 + 0.5;
	ALBEDO = albedo * tex * mix(1.0, 0.75 + 0.35 * n + 0.08 * ripples, variation);
	ROUGHNESS = roughness;
	// wet look in the swash zone and below the water
	float depth = tw_sea_level + 0.4 - v_world.y;
	float wet = smoothstep(-0.2, 0.6, depth);
	ALBEDO *= mix(1.0, 0.6, wet);
	ROUGHNESS = mix(roughness, 0.35, wet * step(-0.2, -depth + 0.6));
	l_world = v_world;
}

void light() {
	vec3 k = tw_key_light_factor(l_world, LIGHT_IS_DIRECTIONAL);
	float ndl = max(dot(NORMAL, LIGHT), 0.0);
	DIFFUSE_LIGHT += k * ATTENUATION * LIGHT_COLOR * ndl * TW_INV_PI;
}
