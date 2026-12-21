// Tidewater: sky radiance (physically based atmosphere, sun disk, moon, stars, clouds).
// Port of Tidewater's sky/Atmosphere.js (lookups) and sky/Sky.js. The LUTs are computed by
// TidewaterSky with compute shaders (Hillaire 2020); this file only samples them, so it is cheap
// enough for the sky shader, the water reflections and your own materials.
//
//   vec3 tw_atmosphere_sky_luminance(vec3 dir)    sky luminance without the sun disk
//   vec3 tw_transmittance_to_space(vec3 dir)       atmospheric transmittance toward dir
//   vec3 tw_sky_sun_disk(vec3 dir)                 sun disk radiance (transmittance included)
//   vec3 tw_sky_stars(vec3 dir), tw_sky_moon(vec3 dir), tw_sky_moon_sky(vec3 dir)
//   vec4 tw_clouds_sample(vec3 dir)                clouds: rgb in-scattered radiance, a transmittance
//   vec3 tw_sky_radiance_with_clouds(vec3 dir, bool with_sun)
//   vec3 tw_sky_reflection_radiance(vec3 dir)      for water reflections (no moon disk, few stars)
//   vec3 tw_sky_view_radiance(vec3 dir)            the main view background

#ifndef TIDEWATER_SKY_INC
#define TIDEWATER_SKY_INC

#include "res://addons/tidewater/shaders/include/tidewater_common.gdshaderinc"

const float TW_ATMO_RG = 6360.0;
const float TW_ATMO_RT = 6460.0;
const float TW_T_W = 256.0;
const float TW_T_H = 64.0;
const float TW_SV_W = 192.0;
const float TW_SV_H = 108.0;
const float TW_SUN_ANGULAR_RADIUS = 0.00537625; // 0.004675 * 1.15
const float TW_STAR_CELLS = 160.0;
const float TW_STAR_SIGMA = 0.1;
const float TW_STAR_REFLECTION = 0.08;

vec2 tw_transmittance_uv(float r, float mu) {
	float H = sqrt(TW_ATMO_RT * TW_ATMO_RT - TW_ATMO_RG * TW_ATMO_RG);
	float rho = sqrt(max(r * r - TW_ATMO_RG * TW_ATMO_RG, 0.0));
	float disc = r * r * (mu * mu - 1.0) + TW_ATMO_RT * TW_ATMO_RT;
	float d = max(0.0, -r * mu + sqrt(max(disc, 0.0)));
	float d_min = TW_ATMO_RT - r;
	float d_max = rho + H;
	float x_mu = (d - d_min) / (d_max - d_min);
	float x_r = rho / H;
	return vec2((x_mu + 0.5 / TW_T_W) * (TW_T_W / (TW_T_W + 1.0)), (x_r + 0.5 / TW_T_H) * (TW_T_H / (TW_T_H + 1.0)));
}

vec3 tw_sample_transmittance(float r, float mu) {
	return textureLod(tw_transmittance_lut, tw_transmittance_uv(r, mu), 0.0).rgb;
}

vec3 tw_transmittance_to_space(vec3 dir) {
	return tw_sample_transmittance(tw_atmosphere.x, dir.y);
}

vec3 tw_atmosphere_sky_luminance(vec3 dir) {
	float view_h = tw_atmosphere.x;
	float v_horizon = sqrt(max(view_h * view_h - TW_ATMO_RG * TW_ATMO_RG, 0.0));
	float beta = acos(v_horizon / view_h);
	float zenith_horizon = TW_PI - beta;
	float view_zenith = acos(clamp(dir.y, -1.0, 1.0));
	float v_a = (1.0 - sqrt(max(1.0 - view_zenith / zenith_horizon, 0.0))) * 0.5;
	float v_b = sqrt(max((view_zenith - zenith_horizon) / beta, 0.0)) * 0.5 + 0.5;
	float v = view_zenith < zenith_horizon ? v_a : v_b;
	// azimuth relative to the sun
	vec2 sun_h = normalize(tw_true_sun_direction.xz + vec2(1e-5, 0.0));
	vec2 dir_h = normalize(dir.xz + vec2(1e-5, 0.0));
	float u = sqrt(clamp(dot(sun_h, dir_h) * -0.5 + 0.5, 0.0, 1.0));
	vec2 suv = vec2(u * ((TW_SV_W - 1.0) / TW_SV_W) + 0.5 / TW_SV_W, v * ((TW_SV_H - 1.0) / TW_SV_H) + 0.5 / TW_SV_H);
	return textureLod(tw_sky_view_lut, suv, 0.0).rgb;
}

// hash without sine (D. Hoskins): keeps full precision for large integer coordinates
float tw_hash13(vec3 p) {
	vec3 p3 = fract(p * vec3(0.1031, 0.1030, 0.0973));
	p3 += dot(p3, p3.yzx + 33.33);
	return fract((p3.x + p3.y) * p3.z);
}

vec3 tw_sky_sun_disk(vec3 dir) {
	float cos_a = dot(dir, tw_true_sun_direction);
	float ang = acos(clamp(cos_a, -1.0, 1.0));
	float r = ang / TW_SUN_ANGULAR_RADIUS;
	float mask = smoothstep(1.0, 0.9, r);
	float mu = sqrt(max(1.0 - r * r, 0.0));
	float limb = 1.0 - 0.6 * (1.0 - mu);
	vec3 T = tw_transmittance_to_space(dir);
	// physically the disk radiance is E / solid angle (~1.6e5); kept in half-float range
	return T * mask * limb * 2500.0 * tw_atmosphere.w * smoothstep(-0.02, 0.0, dir.y);
}

// Stars: one candidate per cell of a cube-face grid with a power law magnitude distribution, denser
// along the Milky Way. They come out after civil twilight, the brightest first.
vec3 tw_sky_stars(vec3 dir) {
	vec3 a = abs(dir);
	bool on_x = a.x > a.y && a.x > a.z;
	bool on_y = a.y > a.z;
	float face = on_x ? sign(dir.x) + 2.0 : (on_y ? sign(dir.y) + 5.0 : sign(dir.z) + 8.0);
	vec2 uv = (on_x ? dir.yz / a.x : (on_y ? dir.xz / a.y : dir.xy / a.z)) * TW_STAR_CELLS;
	vec3 cell = vec3(floor(uv), face);
	float h = tw_hash13(cell);
	float bx = dot(dir, normalize(vec3(0.3, 0.2, 1.0))) * 4.0;
	float band = exp(-bx * bx);
	bool has = h < band * 0.035 + 0.025;
	float uc = max(tw_hash13(cell + 7.7), 2e-4);
	float m = log2(uc) * 0.602 + 6.5;
	float dark = 1.0 - smoothstep(-0.28, -0.1, tw_true_sun_direction.y);
	float vis = smoothstep(m - 0.6, m + 0.6, dark * 7.5 - 1.0) * (has ? 1.0 : 0.0);
	vec2 sp = (floor(uv) + vec2(tw_hash13(cell + 3.1), tw_hash13(cell + 5.7)) * 0.4 + 0.3) / TW_STAR_CELLS;
	vec3 sdir = normalize(on_x ? vec3(sign(dir.x), sp) : (on_y ? vec3(sp.x, sign(dir.y), sp.y) : vec3(sp, sign(dir.z))));
	float d = length(dir - sdir) * TW_STAR_CELLS;
	float flux = pow(uc, -0.8);
	float size = log2(flux) * 0.08 + 1.0;
	float psf = exp(d * d / (size * size) * (-0.5 / (TW_STAR_SIGMA * TW_STAR_SIGMA))) / (size * size);
	float tw = sin(tw_sky_state.w * (tw_hash13(cell + 13.3) * 9.0 + 5.0) + h * 60.0) * mix(0.18, 0.06, tw_sat(dir.y * 2.0)) + 1.0;
	vec3 col = mix(vec3(1.0, 0.8, 0.6), vec3(0.75, 0.85, 1.0), tw_hash13(cell + 17.0)) * 0.5 + 0.5;
	vec3 star = col * (psf * flux * vis * tw * 0.0075);
	vec3 glow = vec3(0.55, 0.6, 0.75) * (band * dark * 0.0035);
	return (star + glow) * tw_sky_state.y * smoothstep(0.0, 0.2, dir.y);
}

vec3 tw_sky_moon(vec3 dir) {
	float ang = acos(clamp(dot(dir, tw_moon_direction), -1.0, 1.0));
	float mask = smoothstep(1.0, 0.92, ang / 0.0048);
	return vec3(0.9, 0.92, 1.0) * mask * 3.0 * tw_sky_state.y * smoothstep(-0.02, 0.02, dir.y);
}

// Faint blue-grey moonlit sky and the moon's aureole.
vec3 tw_sky_moon_sky(vec3 dir) {
	float ang = acos(clamp(dot(dir, tw_moon_direction), -1.0, 1.0));
	float aureole = exp(ang * -14.0) * 2.4 + exp(ang * -2.5) * 0.9;
	float grad = mix(1.7, 1.0, tw_sat(dir.y * 3.0));
	float up = smoothstep(-0.05, 0.15, tw_moon_direction.y);
	return vec3(0.005, 0.0068, 0.0105) * (grad + aureole) * tw_sky_state.x * up;
}

vec3 tw_sky_background(vec3 dir, float star_k) {
	vec3 L = tw_atmosphere_sky_luminance(dir);
	if (tw_sky_state.y > 0.001) {
		L += tw_sky_moon_sky(dir) + tw_sky_stars(dir) * star_k;
	}
	return L;
}

// Cloud panorama lookup: equirectangular over the upper hemisphere, rows packed toward the horizon.
vec2 tw_clouds_uv(vec3 dir) {
	float u = atan(dir.x, -dir.z) / (2.0 * TW_PI) + 0.5;
	float e = asin(clamp(dir.y, 0.0, 1.0)) / (0.5 * TW_PI);
	float v = 1.0 - sqrt(e);
	return vec2(u, clamp(v, 0.002, 0.998));
}

vec4 tw_clouds_sample(vec3 dir) {
	if (tw_sky_state.z <= 0.0) {
		return vec4(0.0, 0.0, 0.0, 1.0);
	}
	vec4 c = textureLod(tw_clouds_panorama, tw_clouds_uv(dir), 0.0);
	// below the horizon the cloud layer fades out (seen from near the sea surface)
	float k = smoothstep(-0.03, 0.01, dir.y);
	return vec4(c.rgb * k, mix(1.0, c.a, k));
}

vec3 tw_sky_radiance_with_clouds(vec3 dir, bool with_sun) {
	vec3 base;
	if (with_sun) {
		base = tw_sky_background(dir, 1.0) + tw_sky_moon(dir) + tw_sky_sun_disk(dir);
	} else {
		base = tw_sky_background(dir, TW_STAR_REFLECTION);
	}
	vec4 c = tw_clouds_sample(dir);
	return base * c.a + c.rgb;
}

vec3 tw_sky_reflection_radiance(vec3 dir) {
	vec3 base = tw_sky_background(dir, TW_STAR_REFLECTION);
	vec4 c = tw_clouds_sample(dir);
	return base * c.a + c.rgb;
}

vec3 tw_sky_view_radiance(vec3 dir) {
	vec3 base = tw_sky_background(dir, 1.0) + tw_sky_moon(dir);
	vec3 sun = tw_sky_sun_disk(dir);
	vec4 c = tw_clouds_sample(dir);
	// no sun through the cut-off remainder of thick cloud
	return base * c.a + sun * c.a * smoothstep(0.004, 0.04, c.a) + c.rgb;
}

#endif
