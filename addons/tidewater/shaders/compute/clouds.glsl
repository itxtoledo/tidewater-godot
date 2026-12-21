#[versions]

noise = "#define KERNEL_NOISE";
weather = "#define KERNEL_WEATHER";
panorama = "#define KERNEL_PANORAMA";
shadow = "#define KERNEL_SHADOW";

#[compute]

#version 450

#VERSION_DEFINES

// Volumetric cumulus clouds for the Godot port of Tidewater.
//
// Tidewater traces its clouds in screen space with temporal reprojection, a distance field for
// empty space skipping and a cirrus veil (sky/Clouds.js, after Schneider's Nubis and Hillaire's
// multiple scattering approximation). This port keeps the same density model idea and lighting
// terms but renders them into one panorama of the upper hemisphere that every consumer samples
// (sky background, water reflections, environment / ambient light, Snell's window):
//
//   noise     128^3 tiling noise volume: r = Perlin-Worley (shape), g b a = Worley fBm (erosion)
//   weather   512^2 tiling weather map: r = coverage field, g = cloud height, b = cirrus streaks
//   panorama  equirectangular upper hemisphere (rows packed toward the horizon), rgb = in-scattered
//             radiance, a = transmittance. Rows are interleaved over several frames.
//   shadow    cloud layer transmittance along the key light around the camera.
//
// Units: metres, scene radiance units (sun illuminance 11).

const float PI = 3.14159265358979;
const float EARTH_R = 6360000.0;
const float TILE = 32768.0; // m, period of the weather map
const float SHAPE_SIZE = 2400.0; // m, period of the shape noise
const float DETAIL_SIZE = 1000.0; // m, period of the erosion noise
const float SHEAR = 0.12; // downwind lean of the clouds per metre of height
const float MS_GAIN = 2.6; // energy of the multiply scattered sunlight

// ------------------------------------------------------------------ hashes and tiling noise

uvec3 pcg3d(uvec3 v) {
	v = v * 1664525u + 1013904223u;
	v.x += v.y * v.z;
	v.y += v.z * v.x;
	v.z += v.x * v.y;
	v ^= v >> 16u;
	v.x += v.y * v.z;
	v.y += v.z * v.x;
	v.z += v.x * v.y;
	return v;
}

vec3 hash33(ivec3 p) {
	return vec3(pcg3d(uvec3(p) + 7919u)) * (1.0 / 4294967295.0);
}

// gradient noise, periodic with integer period `per` (in cells)
float perlin3(vec3 p, int per) {
	ivec3 i0 = ivec3(floor(p));
	vec3 f = fract(p);
	vec3 u = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);
	float res = 0.0;
	for (int z = 0; z < 2; z++) {
		for (int y = 0; y < 2; y++) {
			for (int x = 0; x < 2; x++) {
				ivec3 o = ivec3(x, y, z);
				ivec3 c = (i0 + o) % per;
				c = (c + per) % per;
				vec3 g = normalize(hash33(c) * 2.0 - 1.0 + 1e-4);
				float w = (x == 1 ? u.x : 1.0 - u.x) * (y == 1 ? u.y : 1.0 - u.y) * (z == 1 ? u.z : 1.0 - u.z);
				res += w * dot(g, f - vec3(o));
			}
		}
	}
	return res; // about [-0.9, 0.9]
}

// 1 - F1 cellular noise, periodic with integer period `per`
float worley3(vec3 p, int per) {
	ivec3 i0 = ivec3(floor(p));
	vec3 f = fract(p);
	float d = 1e9;
	for (int z = -1; z <= 1; z++) {
		for (int y = -1; y <= 1; y++) {
			for (int x = -1; x <= 1; x++) {
				ivec3 o = ivec3(x, y, z);
				ivec3 c = ((i0 + o) % per + per) % per;
				vec3 fp = vec3(o) + hash33(c) - f;
				d = min(d, dot(fp, fp));
			}
		}
	}
	return 1.0 - clamp(sqrt(d), 0.0, 1.0);
}

float worley_fbm(vec3 p, int per) {
	return worley3(p, per) * 0.625 + worley3(p * 2.0, per * 2) * 0.25 + worley3(p * 4.0, per * 4) * 0.125;
}

float remap(float v, float a, float b, float c, float d) {
	return c + (v - a) / (b - a) * (d - c);
}

float sat(float x) {
	return clamp(x, 0.0, 1.0);
}

// ------------------------------------------------------------------ kernels: noise generation

#if defined(KERNEL_NOISE)
layout(set = 0, binding = 0, rgba8) uniform restrict writeonly image3D out_noise;
layout(local_size_x = 4, local_size_y = 4, local_size_z = 4) in;

void main() {
	ivec3 id = ivec3(gl_GlobalInvocationID);
	vec3 p = (vec3(id) + 0.5) / 128.0;
	// Perlin fBm (4 octaves) eroded by Worley fBm: billowy, connected shapes
	float pn = 0.0;
	float amp = 0.5;
	float tot = 0.0;
	for (int o = 0; o < 4; o++) {
		int per = 4 << o;
		pn += perlin3(p * float(per), per) * amp;
		tot += amp;
		amp *= 0.5;
	}
	pn = pn / tot * 0.5 + 0.5;
	float w4 = worley_fbm(p * 4.0, 4);
	float pw = sat(remap(pn, w4 - 1.0, 1.0, 0.0, 1.0));
	float g = worley_fbm(p * 8.0, 8);
	float b = worley_fbm(p * 16.0, 16);
	float a = worley_fbm(p * 32.0, 32);
	imageStore(out_noise, id, vec4(pw, g, b, a));
}
#endif

#if defined(KERNEL_WEATHER)
layout(set = 0, binding = 0, rgba8) uniform restrict writeonly image2D out_weather;
layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;

float perlin_fbm2(vec2 p, int per, int octaves) {
	float n = 0.0;
	float amp = 0.5;
	float tot = 0.0;
	for (int o = 0; o < octaves; o++) {
		int pp = per << o;
		n += perlin3(vec3(p * float(1 << o), 0.5), pp) * amp;
		tot += amp;
		amp *= 0.5;
	}
	return n / tot;
}

void main() {
	ivec2 id = ivec2(gl_GlobalInvocationID.xy);
	vec2 p = (vec2(id) + 0.5) / 512.0;
	// coverage: clusters of cells (trade-wind cumulus fields) over a broad modulation
	float broad = perlin_fbm2(p * 4.0, 4, 3) * 0.5 + 0.5;
	float cells = worley3(vec3(p * 24.0, 0.5), 24) * 0.65 + worley3(vec3(p * 48.0, 0.25), 48) * 0.35;
	float cov = sat(cells * 0.75 + broad * 0.55 - 0.15);
	// cloud tops: some towers among flatter cumulus
	float height = sat(perlin_fbm2(p * 8.0, 8, 3) * 0.9 + 0.55);
	// cirrus: streaks stretched along x (the upper wind), patchy coverage
	float streak = perlin_fbm2(vec2(p.x * 4.0, p.y * 64.0), 4, 4) * 0.5 + 0.5;
	float patchy = sat(perlin_fbm2(p * 3.0, 3, 3) * 1.4 + 0.5);
	imageStore(out_weather, id, vec4(cov, height, streak * patchy, 1.0));
}
#endif

// ------------------------------------------------------------------ cloud field (panorama + shadow)

#if defined(KERNEL_PANORAMA) || defined(KERNEL_SHADOW)
layout(set = 0, binding = 0, std140) uniform CloudParams {
	vec4 layer; // bottom (m), top (m), coverage, extinction of the densest cloud (1/m)
	vec4 offset; // wind offset of the cloud field xy (m), of the cirrus zw (m)
	vec4 camera; // camera position xyz (m), time (s)
	vec4 light_dir; // key light direction xyz, night factor
	vec4 light_color; // key light radiance at the cloud layer rgb, shadow strength
	vec4 ambient; // sky irradiance / PI rgb, cirrus amount
	vec4 horizon; // horizon radiance rgb, aerial perspective distance (m)
	vec4 pano; // width, height, row interleave, phase
	vec4 shadow; // centre x, centre z, size (m), resolution
	vec4 wind; // wind direction xy (unit), frame index, temporal blend (1 = no history)
} params;

layout(set = 0, binding = 1) uniform sampler3D noise_tex;
layout(set = 0, binding = 2) uniform sampler2D weather_tex;

// altitude above the sea of a point given relative to the camera's xz, planet curvature included
float altitude(vec3 p) {
	vec3 c = vec3(p.x, p.y + EARTH_R, p.z);
	return length(c) - EARTH_R;
}

// Positions are relative to the camera horizontally (rel.xz + camera.xz = world xz).
// Nubis style: the shape noise, shaped by the height profile, is cut by the local coverage, so
// thin coverage keeps only the puffy peaks and dense coverage merges them into fields.
// x: density without erosion, y: height fraction in the layer
vec2 cloud_base(vec3 rel, float alt) {
	float bottom = params.layer.x;
	float top = params.layer.y;
	float hf = (alt - bottom) / (top - bottom);
	if (hf < 0.0 || hf > 1.0) {
		return vec2(0.0, hf);
	}
	// lean downwind with height
	vec2 xz = rel.xz + params.camera.xz + params.offset.xy - params.wind.xy * (alt - bottom) * SHEAR;
	vec4 w = textureLod(weather_tex, xz / TILE, 0.0);
	float coverage = params.layer.z;
	float thr = 1.0 - coverage * 1.3;
	float local_cov = smoothstep(thr, thr + 0.55, w.r);
	if (local_cov <= 0.001) {
		return vec2(0.0, hf);
	}
	// flat bases, rounded tops: towers where the weather map says so and where the field is dense
	float column_top = mix(0.25, 1.0, w.g) * mix(0.55, 1.0, local_cov);
	float rise = sat(hf / 0.08);
	float fall = sat((column_top - hf) / max(column_top * 0.75, 1e-3));
	float profile = rise * sqrt(fall);
	if (profile <= 0.0) {
		return vec2(0.0, hf);
	}
	float shape = textureLod(noise_tex, vec3(xz.x, alt * 1.6, xz.y) / SHAPE_SIZE, 0.0).r;
	float d = sat(remap(shape * profile, 1.0 - local_cov, 1.0, 0.0, 1.0)) * local_cov;
	return vec2(d, hf);
}

// detail: 0 (far away, no erosion) .. 1 (full erosion)
float cloud_density(vec3 rel, float alt, float detail) {
	vec2 b = cloud_base(rel, alt);
	float d = b.x;
	if (d <= 0.0 || detail <= 0.0) {
		return d;
	}
	vec2 xz = rel.xz + params.camera.xz + params.offset.xy * 1.15; // detail drifts slightly faster: boiling edges
	vec3 dn = textureLod(noise_tex, vec3(xz.x, alt, xz.y) / DETAIL_SIZE, 0.0).gba;
	float erosion = dot(dn, vec3(0.625, 0.25, 0.125));
	// wispy undersides, cauliflower tops
	erosion = mix(1.0 - erosion, erosion, sat(b.y * 6.0));
	return sat(remap(d, erosion * 0.3 * detail, 1.0, 0.0, 1.0));
}

// optical depth from rel toward the key light (6 growing steps, no erosion)
float light_optical_depth(vec3 rel) {
	vec3 l = params.light_dir.xyz;
	float od = 0.0;
	float t = 0.0;
	float step_len = 30.0;
	for (int i = 0; i < 6; i++) {
		t += step_len;
		vec3 p = rel + l * (t - step_len * 0.5);
		od += cloud_base(p, altitude(p)).x * step_len;
		step_len *= 1.8;
	}
	return od * params.layer.w;
}

float hg(float c, float g) {
	float g2 = g * g;
	return (1.0 - g2) / (4.0 * PI * pow(max(1.0 + g2 - 2.0 * g * c, 1e-4), 1.5));
}

// sphere far intersection from inside (camera under the shell)
float shell_far(vec3 ro, vec3 rd, float radius) {
	float b = dot(ro, rd);
	float c = dot(ro, ro) - radius * radius;
	float disc = b * b - c;
	if (disc < 0.0) {
		return -1.0;
	}
	return -b + sqrt(disc);
}
#endif

#if defined(KERNEL_PANORAMA)
layout(set = 0, binding = 3, rgba16f) uniform restrict image2D out_pano;
layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;

vec3 pano_dir(vec2 uv) {
	float az = (uv.x - 0.5) * 2.0 * PI;
	float v = uv.y;
	float e = (1.0 - v) * (1.0 - v) * 0.5 * PI;
	float ce = cos(e);
	return vec3(sin(az) * ce, sin(e), -cos(az) * ce);
}

float ign(vec2 p) {
	return fract(52.9829189 * fract(dot(p, vec2(0.06711056, 0.00583715))));
}

void main() {
	int interleave = int(params.pano.z);
	ivec2 id = ivec2(gl_GlobalInvocationID.xy);
	ivec2 px = ivec2(id.x, id.y * interleave + int(params.pano.w));
	ivec2 size = ivec2(params.pano.xy);
	if (px.x >= size.x || px.y >= size.y) {
		return;
	}
	vec2 uv = (vec2(px) + 0.5) / vec2(size);
	vec3 rd = pano_dir(uv);
	rd.y = max(rd.y, 0.002);
	rd = normalize(rd);

	float cam_alt = max(params.camera.y, 0.0);
	vec3 ro = vec3(0.0, EARTH_R + cam_alt, 0.0);
	float bottom = params.layer.x;
	float top = params.layer.y;
	float t0 = cam_alt < bottom ? shell_far(ro, rd, EARTH_R + bottom) : 0.0;
	float t1 = shell_far(ro, rd, EARTH_R + top);
	const float MAX_MARCH = 60000.0;
	t1 = min(t1, t0 + MAX_MARCH);

	vec3 L = vec3(0.0);
	float T = 1.0;
	float ap = params.horizon.w;
	float cos_l = dot(rd, params.light_dir.xyz);
	// dual-lobe phase (forward silver lining, soft back scattering)
	float phase0 = mix(hg(cos_l, 0.8), hg(cos_l, -0.25), 0.35);
	vec3 sun = params.light_color.rgb;
	vec3 amb = params.ambient.rgb;
	float sigma_max = params.layer.w;
	float hit_t = 0.0;
	float hit_w = 0.0;

	if (t1 > t0 && t0 >= 0.0 && params.layer.z > 0.0) {
		const int STEPS = 72;
		float dt = (t1 - t0) / float(STEPS);
		// jittered start, accumulated over frames (smooth slices without grain)
		float jitter = fract(ign(vec2(px)) + params.wind.z * 0.61803398);
		for (int i = 0; i < STEPS; i++) {
			float t = t0 + (float(i) + jitter) * dt;
			vec3 p = rd * t; // relative to the camera (xz), height above the sea via altitude()
			p.y += cam_alt;
			float alt = altitude(p);
			// erosion detail fades with distance (the panorama texels grow): no grain far away
			float d = cloud_density(p, alt, 1.0 - smoothstep(2500.0, 9000.0, t));
			if (d <= 0.001) {
				continue;
			}
			float sigma = d * sigma_max;
			float od = light_optical_depth(p);
			// three scattering orders (Wrenninge / Hillaire): a = b = c = 0.5
			float ms = 0.0;
			float a = 1.0;
			float b = 1.0;
			float c = 1.0;
			for (int o = 0; o < 3; o++) {
				ms += b * mix(hg(cos_l, 0.8 * c), hg(cos_l, -0.25 * c), 0.35) * exp(-od * a);
				a *= 0.5;
				b *= 0.5;
				c *= 0.5;
			}
			// powder: dark edges facing away from the light (in-cloud scattering build-up)
			float powder = 1.0 - exp(-sigma * 120.0);
			float hf = sat((alt - bottom) / (top - bottom));
			vec3 S = sun * (ms * MS_GAIN * mix(1.0, powder, 0.55)) + amb * mix(0.45, 1.05, hf) * mix(0.6, 1.0, powder);
			float st = exp(-sigma * dt);
			L += T * S * (1.0 - st);
			hit_t += t * T * (1.0 - st);
			hit_w += T * (1.0 - st);
			T *= st;
			if (T < 0.01) {
				T = 0.0;
				break;
			}
		}
	}

	// cirrus veil (a thin sheet at 9 km lit by the sun)
	float cirrus = params.ambient.w;
	if (cirrus > 0.0) {
		float tc = shell_far(ro, rd, EARTH_R + 9000.0);
		vec2 cxz = rd.xz * tc + params.camera.xz + params.offset.zw;
		vec2 along = params.wind.xy;
		vec2 q = vec2(dot(cxz, along), dot(cxz, vec2(-along.y, along.x)));
		float s = textureLod(weather_tex, q / (TILE * 2.0), 0.0).b;
		float amt = sat((s - 0.45) * 2.5) * cirrus * (params.layer.z * 0.5 + 0.6);
		float alpha = amt * 0.35 * smoothstep(0.0, 0.08, rd.y);
		vec3 cl = sun * mix(hg(cos_l, 0.6), hg(cos_l, -0.1), 0.4) * 1.6 + amb * 0.8;
		L = L + T * cl * alpha;
		hit_t += tc * T * alpha;
		hit_w += T * alpha;
		T *= 1.0 - alpha;
	}

	// aerial perspective: distant clouds dissolve into the horizon haze
	if (hit_w > 0.0) {
		float dist = hit_t / hit_w;
		float fade = exp(-dist / ap);
		L = L * fade + params.horizon.rgb * (1.0 - T) * (1.0 - fade);
	}
	vec4 result = vec4(L, T);
	float blend = params.wind.w;
	if (blend < 1.0) {
		result = mix(imageLoad(out_pano, px), result, blend);
	}
	imageStore(out_pano, px, result);
}
#endif

#if defined(KERNEL_SHADOW)
layout(set = 0, binding = 3, r16f) uniform restrict writeonly image2D out_shadow;
layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;

void main() {
	ivec2 px = ivec2(gl_GlobalInvocationID.xy);
	int res = int(params.shadow.w);
	if (px.x >= res || px.y >= res) {
		return;
	}
	vec2 uv = (vec2(px) + 0.5) / float(res);
	vec2 xz = params.shadow.xy + (uv - 0.5) * params.shadow.z;
	vec3 l = params.light_dir.xyz;
	l.y = max(l.y, 0.08);
	l = normalize(l);
	float bottom = params.layer.x;
	float top = params.layer.y;
	// march the layer along the light from the ground point (flat earth over the shadow window)
	float t0 = bottom / l.y;
	float t1 = top / l.y;
	const int STEPS = 16;
	float dt = (t1 - t0) / float(STEPS);
	float od = 0.0;
	for (int i = 0; i < STEPS; i++) {
		float t = t0 + (float(i) + 0.5) * dt;
		vec3 rel = vec3(xz.x - params.camera.x, 0.0, xz.y - params.camera.z) + l * t;
		od += cloud_density(rel, rel.y, 0.0) * dt;
	}
	float T = exp(-od * params.layer.w * 0.5); // the shadow softens through multiple scattering
	float v = mix(1.0, T, params.light_color.w * (params.layer.z > 0.0 ? 1.0 : 0.0));
	imageStore(out_shadow, px, vec4(v, 0.0, 0.0, 0.0));
}
#endif
