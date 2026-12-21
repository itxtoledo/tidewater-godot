// Tidewater: the sea surface. Port of Tidewater's ocean/WaterSurface.js and ocean/WaterMaterial.js.
//
// Vertex: CDLOD grid (one MultiMesh instance per quadtree node) displaced by the four FFT cascades,
//         attenuated in shallow water.
// Fragment: per-pixel normal from the derivative cascades (+ near-field capillary ripples), sea
//         detail (gusts, slicks, windrows), foam (persistent whitecaps thresholded through a bubbly
//         foam pattern), exact dielectric Fresnel, sky + screen-space reflections, refraction along
//         the Snell path to whatever lies below, analytic single + multiple scattering in the water
//         body. Seen from below: Snell's window, total internal reflection.
// light(): the sun (or any light) with Godot's shadows: GGX glints, sunlight scattered in the water
//         volume, light through thin crests and lit foam.

shader_type spatial;
render_mode cull_disabled, depth_draw_always, ambient_light_disabled, world_vertex_coords;

#include "res://addons/tidewater/shaders/include/tidewater_sky.gdshaderinc"

// ------------------------------------------------------------------------------- uniforms

group_uniforms surface;
uniform vec4 cdlod_morph[16];
uniform vec3 lod_camera_position;
uniform float amplitude = 1.0;
uniform float slope_scale = 1.0;
group_uniforms;

group_uniforms optics;
uniform float backscatter = 0.035;
uniform float subsurface = 1.0;
uniform float water_roughness = 0.035;
uniform float reflection_strength = 1.0;
uniform bool screen_space_reflections = true;
group_uniforms;

group_uniforms foam;
uniform sampler2D foam_pattern : filter_linear_mipmap_anisotropic, repeat_enable;
uniform float foam_intensity = 1.0;
uniform float foam_coverage = 1.0;
uniform float foam_scale = 0.09;
uniform float foam_bias = 0.58;
group_uniforms;

group_uniforms sea_detail;
uniform sampler2D detail_noise : filter_linear, repeat_enable;
uniform vec2 detail_offset;
uniform float gust_amount = 1.0;
uniform float slick_amount = 1.0;
uniform float windrow_amount = 0.3;
group_uniforms;

group_uniforms shallow_water;
uniform bool use_seabed = false;
uniform sampler2D seabed_height : filter_linear, repeat_disable;
// x0, z0, 1 / size x, 1 / size z
uniform vec4 seabed_rect = vec4(0.0, 0.0, 0.001, 0.001);
uniform float shore_foam_width = 2.5;
group_uniforms;

uniform int debug_view = 0;

uniform sampler2D screen_texture : hint_screen_texture, filter_linear, repeat_disable;
uniform sampler2D depth_texture : hint_depth_texture, filter_nearest, repeat_disable;

// ------------------------------------------------------------------------------- varyings

varying vec2 v_lag_xz;
varying float v_wave_h;
varying float v_sea_depth;
varying float v_foam;
varying vec3 v_world;

// fragment -> light()
varying flat int l_mode; // 0 above water, 1 seen from below
varying float l_foam;
varying float l_fresnel;
varying float l_alpha2;
varying float l_path;
varying float l_crest;
varying vec3 l_sig_a;
varying vec3 l_sig_s;
varying vec3 l_tv; // refracted view ray (world)
varying vec3 l_n; // shading normal (world)

// ------------------------------------------------------------------------------- helpers

const float FOAM_WEIGHTS[4] = float[4](0.35, 0.45, 0.5, 0.25);
const float FLOOR_AMOUNT[4] = float[4](0.0, 0.05, 0.25, 0.5);
const float WATER_BEHIND = 0.05;

// depth of the sea floor below mean sea level at xz (m); deep water without a seabed map
float sea_depth_at(vec2 xz) {
	if (!use_seabed) {
		return 500.0;
	}
	vec2 uv = (xz - seabed_rect.xy) * seabed_rect.zw;
	if (any(lessThan(uv, vec2(0.0))) || any(greaterThan(uv, vec2(1.0)))) {
		return 500.0;
	}
	return tw_sea_level - textureLod(seabed_height, uv, 0.0).r;
}

// long cascades vanish in shallow water, short ones persist until very shallow
float cascade_attenuation(int c, float depth) {
	float d0 = min(40.0, tw_ocean_cascades[c] * 0.08);
	float a = smoothstep(0.0, d0, depth);
	return mix(FLOOR_AMOUNT[c] * smoothstep(0.0, 0.6, depth), 1.0, a);
}

struct SeaDetail {
	float rough;
	float gust;
	float slick;
	float streak;
};

// Large-scale variation of the sea surface in world space (never repeats with the FFT tiles).
SeaDetail sea_detail_sample(vec2 xz) {
	vec2 p = xz - detail_offset;
	float g1 = textureLod(detail_noise, p / 620.0, 0.0).x;
	float g2 = textureLod(detail_noise, p / 230.0 + vec2(tw_wind.w * 0.0009, 0.37), 0.0).y;
	float gust_raw = g1 * 0.62 + g2 * 0.38;
	float gust = tw_sat((gust_raw - 0.5) * 2.4 * gust_amount + 0.5);
	vec2 w = tw_wind.xy;
	float along = dot(xz, w);
	float across = dot(xz, vec2(-w.y, w.x)) + (g2 - 0.5) * 26.0;
	float sl = textureLod(detail_noise, vec2(along / 1100.0, across / 70.0), 0.0).z;
	float calm_wind = smoothstep(13.0, 4.0, tw_wind.z);
	float slick = smoothstep(0.64, 0.76, sl) * (1.0 - gust * 0.8) * calm_wind * slick_amount;
	float st = textureLod(detail_noise, vec2(along / 380.0, across / 11.0) + vec2(0.13, 0.71), 0.0).w;
	float break_up = textureLod(detail_noise, vec2(along / 140.0, across / 40.0) + vec2(0.51, 0.29), 0.0).x;
	float fresh_wind = smoothstep(6.0, 12.0, tw_wind.z);
	float streak = smoothstep(0.68, 0.82, st) * smoothstep(0.4, 0.62, break_up) * fresh_wind * windrow_amount;
	float rough = mix(0.5, 1.5, gust) * (1.0 - slick * 0.8) * (1.0 - streak / max(windrow_amount, 1e-3) * 0.45);
	SeaDetail o;
	o.rough = rough;
	o.gust = gust;
	o.slick = slick;
	o.streak = streak;
	return o;
}

vec2 rot2(vec2 v, float a) {
	float c = cos(a);
	float s = sin(a);
	return vec2(v.x * c - v.y * s, v.x * s + v.y * c);
}

// optional wake height field (h, dh/dx, dh/dz, foam) over a window of the sea, written by your
// own simulation into tw_wake: see docs/custom-shaders.md ("Wake height field")
vec4 wake_sample(vec2 xz) {
	if (tw_wake_params.w < 0.5) {
		return vec4(0.0);
	}
	vec2 uv = (xz - tw_wake_params.xy) * tw_wake_params.z;
	if (any(lessThan(uv, vec2(0.0))) || any(greaterThan(uv, vec2(1.0)))) {
		return vec4(0.0);
	}
	vec2 edge = smoothstep(vec2(0.0), vec2(0.08), uv) * smoothstep(vec2(1.0), vec2(0.92), uv);
	return textureLod(tw_wake, uv, 0.0) * edge.x * edge.y;
}

float d_ggx(float n_dot_h, float a2) {
	float d = n_dot_h * n_dot_h * (a2 - 1.0) + 1.0;
	return a2 / (d * d * TW_PI);
}

float v_smith_ggx(float n_dot_l, float n_dot_v, float a2) {
	float gv = n_dot_l * sqrt(n_dot_v * n_dot_v * (1.0 - a2) + a2);
	float gl = n_dot_v * sqrt(n_dot_l * n_dot_l * (1.0 - a2) + a2);
	return 0.5 / max(gv + gl, 1e-5);
}

float scene_depth_raw(vec2 uv) {
	return textureLod(depth_texture, clamp(uv, vec2(0.0), vec2(0.9999)), 0.0).r;
}

vec3 view_from_depth(vec2 uv, float depth, mat4 inv_proj) {
	vec4 v = inv_proj * vec4(uv * 2.0 - 1.0, depth, 1.0);
	return v.xyz / v.w;
}

vec2 project_to_uv(vec3 p_view, mat4 proj) {
	vec4 clip = proj * vec4(p_view, 1.0);
	return (clip.xy / max(clip.w, 1e-4)) * 0.5 + 0.5;
}

// March the reflected ray through the opaque depth (view space, geometric steps, then a short
// bisection). Returns (color, weight).
vec4 water_ssr(vec3 pos_v, vec3 rv, float y0, float ry, mat4 proj, mat4 inv_proj, mat4 inv_view) {
	bool hit = false;
	float step_scale = max(-pos_v.z / 60.0, 1.0);
	float t = 0.15 * step_scale;
	float dt = 0.25 * step_scale;
	float prev_t = 0.0;
	for (int i = 0; i < 11; i++) {
		prev_t = t;
		if (prev_t >= 260.0 || (ry <= 0.0 && y0 + ry * prev_t < tw_sea_level - 0.2)) {
			break;
		}
		t += dt;
		dt *= 1.7;
		vec3 p = pos_v + rv * t;
		vec2 uv = project_to_uv(p, proj);
		if (uv.x < 0.0 || uv.x > 1.0 || uv.y < 0.0 || uv.y > 1.0 || p.z > -0.1) {
			break;
		}
		float sz = view_from_depth(uv, scene_depth_raw(uv), inv_proj).z;
		if (p.z < sz && sz - p.z < max(dt * 1.3, max(t * 0.08, 0.3))) {
			hit = true;
			break;
		}
	}
	vec3 color = vec3(0.0);
	float weight = 0.0;
	if (hit) {
		float a = prev_t;
		float b = t;
		for (int k = 0; k < 3; k++) {
			float m = (a + b) * 0.5;
			vec3 p = pos_v + rv * m;
			vec2 uv = project_to_uv(p, proj);
			bool behind = p.z < view_from_depth(uv, scene_depth_raw(uv), inv_proj).z;
			b = behind ? m : b;
			a = behind ? a : m;
		}
		vec3 hit_v = pos_v + rv * b;
		vec2 uv = project_to_uv(hit_v, proj);
		float gap = abs(view_from_depth(uv, scene_depth_raw(uv), inv_proj).z - hit_v.z);
		float touch = smoothstep(max(b * 0.04, 0.4), max(b * 0.02, 0.2), gap);
		float hit_y = (inv_view * vec4(hit_v, 1.0)).y;
		color = textureLod(screen_texture, uv, 0.0).rgb;
		float edge = smoothstep(0.0, 0.06, uv.x) * smoothstep(1.0, 0.94, uv.x) * smoothstep(0.0, 0.06, uv.y) * smoothstep(1.0, 0.94, uv.y);
		float facing = smoothstep(0.5, 0.1, rv.z);
		weight = edge * facing * touch * smoothstep(260.0, 120.0, b) * smoothstep(tw_sea_level - 0.15, tw_sea_level + 0.35, hit_y);
	}
	return vec4(color, weight);
}

// ------------------------------------------------------------------------------- vertex

void vertex() {
	vec4 node = INSTANCE_CUSTOM;
	vec2 grid = VERTEX.xz;
	int lod = int(node.w + 0.5);
	vec4 m = cdlod_morph[lod];
	float h = m.z;
	vec2 p = node.xy + grid * node.z;
	vec2 idx = floor(p / h + 1e-3);
	vec2 snapped = idx * h;
	float dist = length(lod_camera_position - vec3(snapped.x, tw_sea_level, snapped.y));
	float morph_k = clamp((dist - m.x) * m.y, 0.0, 1.0);
	vec2 odd = fract(idx * 0.5) * 2.0;
	vec2 world_xz = snapped - odd * h * morph_k;
	float spacing = h * (morph_k + 1.0);
	float depth = sea_depth_at(world_xz);

	vec3 disp = vec3(0.0);
	float foam = 0.0;
	for (int c = 0; c < 4; c++) {
		float texel = tw_ocean_cascades[c] / 256.0;
		// band-limit to the mesh spacing to avoid aliasing / swimming
		float level = max(log2(spacing / texel) + 0.7, 0.0);
		float att = cascade_attenuation(c, depth);
		vec3 uvw = vec3(world_xz / tw_ocean_cascades[c], float(c));
		vec4 s = textureLod(tw_ocean_displacement, uvw, level);
		disp += s.xyz * att;
		float fv = s.w;
		if (level < 1.5) {
			fv = textureLod(tw_ocean_displacement, uvw, 1.5).w;
		}
		foam += fv * FOAM_WEIGHTS[c] * att;
	}
	disp *= amplitude;
	disp.y += wake_sample(world_xz).x;

	float y = tw_sea_level + disp.y;
	if (use_seabed) {
		// hide the water sheet below dry land
		float ground = tw_sea_level - depth;
		float below = depth < -3.0 ? min(ground - 2.0, tw_sea_level - 1.0) : ground - 0.06;
		y = y < ground ? min(y, below) : y;
	}

	VERTEX = vec3(world_xz.x + disp.x, y, world_xz.y + disp.z);
	NORMAL = vec3(0.0, 1.0, 0.0);
	v_lag_xz = world_xz;
	v_wave_h = disp.y;
	v_sea_depth = depth;
	v_foam = foam;
	v_world = VERTEX;
}

// ------------------------------------------------------------------------------- fragment

void fragment() {
	vec3 pos = v_world;
	vec3 pos_v = VERTEX;
	vec2 screen_uv = SCREEN_UV;
	vec2 lag = v_lag_xz;
	float depth = v_sea_depth;
	// footprint of this pixel on the surface (m), uniform control flow
	float footprint = max(length(fwidth(lag)), 1e-4);

	SeaDetail det = sea_detail_sample(lag);
	float rough = det.rough;

	vec4 d = vec4(0.0);
	for (int c = 0; c < 4; c++) {
		float att = cascade_attenuation(c, depth);
		if (c >= 2) {
			att *= rough;
		} else if (c == 1) {
			att *= mix(1.0, rough, 0.4);
		}
		d += texture(tw_ocean_derivatives, vec3(lag / tw_ocean_cascades[c], float(c))) * att;
	}
	d *= amplitude;
	vec2 slopes = vec2(d.x / max(d.z + 1.0, 0.2), d.y / max(d.w + 1.0, 0.2));

	// near-field capillary ripples: within a few metres of the camera a pixel covers less than the
	// finest cascade's texel, re-sample it at ~1 m and ~2.3 m tiles (rotated) where the footprint is
	// small, damped in slicks with the short wind waves
	float lf = tw_ocean_cascades[3];
	float near = smoothstep(0.04, 0.01, footprint) * rough;
	if (near > 0.002) {
		float k1 = 7.3;
		float k2 = 3.1;
		vec4 c1 = textureLod(tw_ocean_derivatives, vec3(rot2(lag, 0.63) * (k1 / lf), 3.0), max(log2(footprint / (lf / k1 / 256.0)), 0.0));
		vec4 c2 = textureLod(tw_ocean_derivatives, vec3(rot2(lag, 2.14) * (k2 / lf), 3.0), max(log2(footprint / (lf / k2 / 256.0)), 0.0));
		vec2 g = rot2(c1.xy, -0.63) * 0.55 + rot2(c2.xy, -2.14) * 0.35;
		slopes += g * near;
	}
	float jac = (d.z + 1.0) * (d.w + 1.0);

	float foam_sum = 0.0;
	float aeration = 0.0;
	vec4 wk = wake_sample(lag);
	slopes += wk.yz;
	foam_sum += wk.w;
	aeration += wk.w * 0.5;

	// shoreline foam lines where the waves meet the sand (needs a seabed map)
	if (use_seabed) {
		float band = smoothstep(shore_foam_width, 0.0, depth) * smoothstep(-0.4, 0.15, depth);
		float lines = 0.55 + 0.45 * sin(depth * 2.3 - tw_wind.w * 1.4 + textureLod(detail_noise, lag / 37.0, 0.0).x * 6.0);
		foam_sum += band * lines * 1.4;
		aeration += band * 0.6;
	}

	vec3 normal = normalize(vec3(-slopes.x, 1.0, -slopes.y));

	// whitecaps: persistent (per vertex) + fresh where the surface is compressed right now
	float fresh = tw_sat((foam_bias - 0.15 - jac) * 2.0);
	float whitecaps = (v_foam + fresh) * mix(0.5, 1.5, det.gust) + det.streak * 0.5;
	float coverage = tw_sat((foam_sum + whitecaps) * foam_coverage);

	// foam pattern: an irregular bubbly mat thresholded by coverage
	vec2 fuv = lag * foam_scale;
	vec4 p1 = texture(foam_pattern, fuv);
	vec2 r2 = vec2(fuv.x * 0.8 - fuv.y * 0.6, fuv.x * 0.6 + fuv.y * 0.8);
	vec4 p2 = texture(foam_pattern, r2 * 2.37 + vec2(0.31, 0.77));
	float pattern = p1.x * 0.62 + p2.x * 0.38;
	float thresh = 1.05 - coverage * 1.1;
	float soft = 0.06 + footprint * 0.1;
	float detail = smoothstep(thresh - soft, thresh + soft, pattern) * (p1.y * 0.25 + 0.8);
	float far = smoothstep(0.15, 1.2, footprint);
	float foam = mix(detail, coverage * 0.85, far);

	// ---- which medium is the view ray in before it reaches this fragment?
	vec3 cam = CAMERA_POSITION_WORLD;
	vec3 to_cam = cam - pos;
	float dist = length(to_cam);
	vec3 V = to_cam / dist;
	float cam_h = cam.y - tw_ocean_state.y;
	bool folded = jac < 0.1;
	bool near_surface = abs(cam_h) < 1.5;
	bool view_from_below = (near_surface && !folded) ? !FRONT_FACING : cam_h < 0.0;

	vec3 n_up = normal;
	vec3 n_side = view_from_below ? -n_up : n_up;
	// facets that face away are bent to grazing instead of flipped
	vec3 n_view = normalize(n_side + V * max(-dot(n_side, V) + 0.03, 0.0));

	// roughness from unresolved slope variance (Cox-Munk: mss = 0.003 + 0.00512 U)
	float mss = (0.003 + tw_wind.z * 0.00512) * slope_scale;
	float kpx = TW_PI / footprint;
	float unresolved = tw_sat(log2(110.0 / kpx) / 9.0);
	float rough_var = rough * rough;
	float alpha2 = water_roughness * water_roughness + mss * 2.0 * unresolved * rough_var + foam * 0.2 + aeration * 0.03;
	float sigma_unres = sqrt(mss * unresolved * rough_var);

	vec3 emission = vec3(0.0);
	float f = tw_sat(foam);
	float path_len = 0.0;
	float fresnel = 0.0;
	vec3 sig_a = tw_water_absorption;
	vec3 sig_s = tw_water_scattering + aeration * 1.6;
	vec3 tv = vec3(0.0, -1.0, 0.0);
	float ssr_w = 0.0;
	vec3 dbg_scene = vec3(0.0);

	if (!view_from_below) {
		// ================= ABOVE WATER =================
		vec3 N = n_view;
		float n_dot_v = max(dot(N, V), 1e-4);
		fresnel = tw_fresnel_dielectric(n_dot_v, TW_IOR);

		// ---- reflection: unresolved facets tilt the average reflection toward the higher, darker sky
		vec3 r_raw = reflect(-V, N);
		float r_up = max(r_raw.y, 0.004) + sigma_unres * 1.3 * (1.0 - max(r_raw.y, 0.0));
		vec3 R = normalize(vec3(r_raw.x, r_up, r_raw.z));
		float horizon_occ = smoothstep(-0.12, 0.08, r_raw.y);
		vec3 sky_refl = horizon_occ > 0.0 ? tw_sky_reflection_radiance(R) : vec3(0.0);
		vec3 refl_col = mix(tw_horizon_color * 0.35, sky_refl, horizon_occ);
		if (screen_space_reflections && r_raw.y < 0.45 && fresnel > 0.05) {
			vec3 rv = normalize((VIEW_MATRIX * vec4(r_raw, 0.0)).xyz);
			if (rv.z < 0.5) {
				vec4 r = water_ssr(pos_v, rv, pos.y, r_raw.y, PROJECTION_MATRIX, INV_PROJECTION_MATRIX, INV_VIEW_MATRIX);
				refl_col = mix(refl_col, r.rgb, r.a);
				ssr_w = r.a;
			}
		}
		refl_col *= reflection_strength;

		// ---- refraction: trace the refracted view ray to whatever lies below the surface
		vec3 tr = refract(-V, N, 1.0 / TW_IOR);
		tv = normalize(vec3(tr.x, min(tr.y, -0.08), tr.z));
		float t_down = max(-tv.y, 0.04);
		// the scene straight behind this pixel gives the water depth to aim for
		float d0 = scene_depth_raw(screen_uv);
		vec3 q0 = view_from_depth(screen_uv, d0, INV_PROJECTION_MATRIX);
		float q0_y = (INV_VIEW_MATRIX * vec4(q0, 1.0)).y;
		bool has_floor = d0 > 1e-6 && q0.z < pos_v.z - WATER_BEHIND;
		float lt = has_floor ? max(pos.y - q0_y, 0.0) / t_down : 400.0;
		float l_ter = clamp(lt, 0.0, 400.0);
		vec3 p_end = pos + tv * min(l_ter, 80.0);
		vec2 uv_r = project_to_uv((VIEW_MATRIX * vec4(p_end, 1.0)).xyz, PROJECTION_MATRIX);
		bool on_screen = all(greaterThan(uv_r, vec2(0.0))) && all(lessThan(uv_r, vec2(1.0)));
		float d_r = scene_depth_raw(uv_r);
		vec3 q_r = view_from_depth(uv_r, d_r, INV_PROJECTION_MATRIX);
		bool valid = on_screen && q_r.z < pos_v.z - WATER_BEHIND;
		vec2 uv_f = valid ? uv_r : screen_uv;
		vec3 q_f = valid ? q_r : q0;
		vec3 scene_col = textureLod(screen_texture, uv_f, 0.0).rgb;
		float q_dist = (valid || has_floor) ? length(q_f - pos_v) : 1e4;
		path_len = clamp(min(l_ter, q_dist), 0.0, 400.0);
		dbg_scene = scene_col;

		vec3 sig_t = sig_a + sig_s;
		vec3 t_view = exp(-sig_t * path_len);
		float mu_v = max(-tv.y, 0.15);
		vec3 bb = sig_s * mix(backscatter, 0.06, tw_sat(aeration * 2.0));
		vec3 albedo_ms = bb * (0.33 * 4.0) / (sig_a + bb);
		vec3 k_amb = sig_t * (1.0 + mu_v / 0.75);
		vec3 in_amb = tw_sky_irradiance * (sig_s * 0.25 + albedo_ms * sig_t) * (1.0 - exp(-k_amb * path_len)) / k_amb;
		vec3 transmitted = scene_col * t_view + in_amb;

		// foam: bright diffuse scatterer (albedo ~0.85), sky part here, the sun in light()
		vec3 foam_amb = tw_sky_irradiance * 0.95 * 0.85 * foam_intensity;

		vec3 water = mix(transmitted, refl_col, fresnel);
		emission = mix(water, foam_amb, f);

		// soft edge where the water thins out on the shore
		if (has_floor) {
			float thickness = max(pos.y - q0_y, 0.0);
			float edge_aa = smoothstep(0.0, max(fwidth(thickness) * 1.5, 0.02), thickness);
			emission = mix(textureLod(screen_texture, screen_uv, 0.0).rgb, emission, edge_aa);
			f *= edge_aa;
			fresnel *= edge_aa;
		}
	} else {
		// ================= BELOW WATER (looking up at the surface) =================
		vec3 N = n_view;
		float n_dot_v = max(dot(N, V), 1e-4);
		fresnel = tw_fresnel_dielectric(n_dot_v, 1.0 / TW_IOR);
		vec3 tt = refract(-V, N, TW_IOR);
		bool t_valid = dot(tt, tt) > 0.5;
		vec3 td = normalize(t_valid ? tt : vec3(0.0, 1.0, 0.0));
		// sky through Snell's window; the sun disk is bounded so grazing refractions can't bloom
		vec3 sky_t = min(tw_sky_radiance_with_clouds(td, true), vec3(60.0));

		// total internal reflection mirrors the lit water body below
		vec3 sig_t = sig_a + tw_water_scattering;
		vec3 bb = tw_water_scattering * backscatter;
		vec3 albedo_ms = bb * (0.33 * 4.0) / (sig_a + bb);
		vec3 rr = reflect(-V, N);
		vec3 l_dir = tw_sun_direction;
		vec3 ls_u = -refract(-l_dir, vec3(0.0, 1.0, 0.0), 1.0 / TW_IOR);
		float mu_u = max(ls_u.y, 0.15);
		float ph_r = tw_phase_hg(dot(rr, ls_u), 0.86) * 0.7 + 0.3 / (4.0 * TW_PI);
		vec3 k_s = sig_t * (1.0 - min(rr.y, 0.0) / mu_u);
		vec3 k_a = sig_t * (1.0 - min(rr.y, 0.0) / 0.8);
		vec3 e_sun_u = tw_sun_color * tw_cloud_shadow_at(pos) * (1.0 - tw_fresnel_dielectric(max(l_dir.y, 0.02), TW_IOR));
		vec3 deep_col = e_sun_u * (tw_water_scattering * ph_r + albedo_ms * sig_t * TW_INV_PI) / k_s
				+ tw_sky_irradiance * TW_PI * (tw_water_scattering * (1.0 / (4.0 * TW_PI)) + albedo_ms * sig_t * TW_INV_PI) / k_a;

		// objects above the water seen through Snell's window
		float dc = scene_depth_raw(screen_uv);
		vec3 qc = view_from_depth(screen_uv, dc, INV_PROJECTION_MATRIX);
		bool has_obj = dc > 1e-6 && qc.z < pos_v.z;
		vec3 obj_col = textureLod(screen_texture, screen_uv, 0.0).rgb;
		vec3 transmitted_u = has_obj ? obj_col : sky_t;
		vec3 foam_under = (tw_sky_irradiance + tw_sun_color * 0.5) * 0.25;
		emission = mix(transmitted_u * (1.0 - fresnel) + deep_col * fresnel, foam_under, f * 0.7);
	}

	// crest translucency weight (sun through thin wave tips), finished in light()
	float crest = tw_sat(v_wave_h * 0.9 + 0.1) * (tw_sat((1.0 - n_view.y) * 4.0) + 0.25);

	l_mode = view_from_below ? 1 : 0;
	l_foam = f;
	l_fresnel = fresnel;
	l_alpha2 = alpha2;
	l_path = path_len;
	l_crest = crest;
	l_sig_a = sig_a;
	l_sig_s = sig_s;
	l_tv = tv;
	l_n = n_view;

	if (debug_view == 1) {
		emission = FRONT_FACING ? emission : vec3(50.0, 0.0, 0.0);
	} else if (debug_view == 2) {
		emission = n_view * 0.5 + 0.5;
	} else if (debug_view == 3) {
		emission = vec3(foam);
	} else if (debug_view == 4) {
		emission = vec3(path_len * 0.02, ssr_w, 0.0);
	} else if (debug_view == 5) {
		emission = vec3(fract(lag.x * 0.1), fract(v_wave_h), fract(lag.y * 0.1));
	} else if (debug_view == 6) {
		emission = dbg_scene;
	}
	if (debug_view != 0) {
		l_mode = 2;
	}

	ALBEDO = vec3(1.0);
	METALLIC = 0.0;
	ROUGHNESS = sqrt(sqrt(alpha2));
	SPECULAR = 0.0;
	NORMAL = normalize((VIEW_MATRIX * vec4(n_view, 0.0)).xyz);
	EMISSION = min(emission, vec3(16000.0));
}

// ------------------------------------------------------------------------------- light

void light() {
	if (l_mode == 0) {
		vec3 N = l_n;
		vec3 V = normalize((INV_VIEW_MATRIX * vec4(VIEW, 0.0)).xyz);
		vec3 L = normalize((INV_VIEW_MATRIX * vec4(LIGHT, 0.0)).xyz);
		// light reaching the surface: colour x energy x shadow maps (x clouds for the sun)
		vec3 light_col = LIGHT_COLOR * ATTENUATION;
		if (LIGHT_IS_DIRECTIONAL) {
			light_col *= tw_cloud_shadow_at(v_world);
		}
		float n_dot_v = max(dot(N, V), 1e-4);
		float n_dot_l = max(dot(N, L), 0.0);
		vec3 H = normalize(L + V);
		float n_dot_h = max(dot(N, H), 0.0);
		float v_dot_h = max(dot(V, H), 0.0);
		float fs = tw_fresnel_dielectric(v_dot_h, TW_IOR);
		float spec = d_ggx(n_dot_h, l_alpha2) * v_smith_ggx(n_dot_l, n_dot_v, l_alpha2) * fs * n_dot_l;
		// physically the glint is ~1e5x brighter than the sky; clamp to stay in half-float range
		vec3 sun_spec = light_col * min(spec, 400.0);

		// sunlight scattered in the water volume along the refracted view ray (single scattering
		// + multiple-scattering boosted backscatter), analytic
		vec3 ls = -refract(-L, vec3(0.0, 1.0, 0.0), 1.0 / TW_IOR);
		float mu_s = max(ls.y, 0.1);
		float mu_v = max(-l_tv.y, 0.15);
		vec3 sig_t = l_sig_a + l_sig_s;
		vec3 sun_in = light_col * (1.0 - tw_fresnel_dielectric(max(L.y, 0.02), TW_IOR));
		vec3 k_sun = sig_t * (1.0 + mu_v / mu_s);
		float phase = tw_phase_hg(dot(l_tv, ls), 0.86) * 0.7 + 0.3 / (4.0 * TW_PI);
		vec3 bb = l_sig_s * backscatter;
		vec3 albedo_ms = bb * (0.33 * 4.0) / (l_sig_a + bb);
		vec3 in_sun = sun_in * (l_sig_s * phase + albedo_ms * sig_t * TW_INV_PI) * (1.0 - exp(-k_sun * l_path)) / k_sun;

		// crest translucency (light entering the back of a thin crest scatters out of the face)
		vec2 vh = normalize(V.xz + 1e-5);
		vec2 lh = normalize(L.xz + 1e-5);
		float back = pow(tw_sat(dot(vh, -lh) * 0.6 + 0.4), 2.5);
		vec3 sss = light_col * vec3(0.12, 0.55, 0.45) * 0.06 * back * l_crest * subsurface * smoothstep(0.0, 0.25, L.y);

		// lit foam: wrapped diffuse
		vec3 foam_sun = light_col * (n_dot_l * 0.75 + 0.25) * TW_INV_PI * 0.85 * foam_intensity;

		float w = 1.0 - l_foam;
		DIFFUSE_LIGHT += w * (1.0 - l_fresnel) * (in_sun + sss) + l_foam * foam_sun;
		SPECULAR_LIGHT += sun_spec * (w + l_foam * 0.05);
	}
}
