// Tidewater: global shader uniforms and helpers shared by every Tidewater shader.
// Include it in your own spatial / sky shaders to read the sun, the sky irradiance, the sea level,
// the wind or the ocean textures:
//
//     #include "res://addons/tidewater/shaders/include/tidewater_common.gdshaderinc"
//
// The globals are written every frame by TidewaterOcean and TidewaterSky (see
// addons/tidewater/core/tidewater_globals.gd for their meaning).

#ifndef TIDEWATER_COMMON_INC
#define TIDEWATER_COMMON_INC

global uniform vec3 tw_sun_direction;
global uniform vec3 tw_sun_color;
global uniform vec3 tw_true_sun_direction;
global uniform vec3 tw_moon_direction;
global uniform vec3 tw_sky_irradiance;
global uniform vec3 tw_horizon_color;
global uniform vec4 tw_atmosphere;
global uniform vec4 tw_sky_state;
global uniform sampler2D tw_transmittance_lut : filter_linear, repeat_disable;
global uniform sampler2D tw_sky_view_lut : filter_linear, repeat_disable;
global uniform sampler2D tw_clouds_panorama : filter_linear, repeat_enable;
global uniform sampler2D tw_cloud_shadow : filter_linear, repeat_disable;
global uniform vec4 tw_cloud_shadow_params;
global uniform float tw_sea_level;
global uniform vec4 tw_wind;
global uniform vec3 tw_water_absorption;
global uniform vec3 tw_water_scattering;
global uniform sampler2DArray tw_ocean_displacement : filter_linear_mipmap, repeat_enable;
global uniform sampler2DArray tw_ocean_derivatives : filter_linear_mipmap_anisotropic, repeat_enable;
global uniform vec4 tw_ocean_cascades;
global uniform vec4 tw_ocean_state;
global uniform sampler2D tw_caustics : filter_linear, repeat_enable;
global uniform vec4 tw_caustics_params;
global uniform sampler2D tw_wake : filter_linear, repeat_disable;
global uniform vec4 tw_wake_params;

const float TW_PI = 3.14159265358979;
const float TW_INV_PI = 0.318309886183791;
const float TW_IOR = 1.333;

float tw_sat(float x) {
	return clamp(x, 0.0, 1.0);
}

// Exact unpolarized dielectric Fresnel, cos_i > 0, eta = n2 / n1.
float tw_fresnel_dielectric(float cos_i, float eta) {
	float c = clamp(cos_i, 0.0, 1.0);
	float g2 = eta * eta - 1.0 + c * c;
	bool tir = g2 < 0.0;
	float g = sqrt(max(g2, 0.0));
	float a = (g - c) / (g + c);
	float b = (c * (g + c) - 1.0) / (c * (g - c) + 1.0);
	return tir ? 1.0 : 0.5 * (a * a) * (b * b + 1.0);
}

// Henyey-Greenstein phase function.
float tw_phase_hg(float cos_t, float g) {
	float g2 = g * g;
	return ((1.0 - g2) / (4.0 * TW_PI)) / pow(max(1.0 + g2 - cos_t * 2.0 * g, 1e-4), 1.5);
}

// Cloud shadow transmittance (1 = clear) at a world position.
float tw_cloud_shadow_at(vec3 world_pos) {
	if (tw_cloud_shadow_params.w < 0.5) {
		return 1.0;
	}
	vec2 uv = (world_pos.xz - tw_cloud_shadow_params.xy) * tw_cloud_shadow_params.z;
	if (any(lessThan(uv, vec2(0.0))) || any(greaterThan(uv, vec2(1.0)))) {
		return 1.0;
	}
	return textureLod(tw_cloud_shadow, uv, 0.0).r;
}

// Summed FFT displacement at the Lagrangian point xz (explicit mip level, all cascades).
vec3 tw_ocean_displacement_at(vec2 xz, float level) {
	vec3 sum = vec3(0.0);
	for (int c = 0; c < 4; c++) {
		sum += textureLod(tw_ocean_displacement, vec3(xz / tw_ocean_cascades[c], float(c)), level).xyz;
	}
	return sum * tw_ocean_state.x;
}

// Eulerian water height at world xz: solves x0 + D(x0) = xz by fixed-point iteration.
float tw_water_height_at(vec2 xz) {
	if (tw_ocean_state.z < 0.5) {
		return tw_sea_level;
	}
	vec2 x0 = xz;
	for (int i = 0; i < 4; i++) {
		vec3 d = tw_ocean_displacement_at(x0, 2.0);
		x0 = xz - d.xz;
	}
	return tw_sea_level + tw_ocean_displacement_at(x0, 2.0).y;
}

#endif
