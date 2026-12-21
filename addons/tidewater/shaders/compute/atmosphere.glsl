#[versions]

transmittance = "#define KERNEL_TRANSMITTANCE";
multiscatter = "#define KERNEL_MULTISCATTER";
skyview = "#define KERNEL_SKYVIEW";
irradiance = "#define KERNEL_IRRADIANCE";

#[compute]

#version 450

#VERSION_DEFINES

// Physically based atmosphere (Hillaire 2020, "A Scalable and Production Ready Sky and Atmosphere
// Rendering Technique"). Port of Tidewater's sky/Atmosphere.js (WGSL) to Godot RenderingDevice GLSL.
//
//   transmittance  256 x 64 LUT, (r, mu) -> transmittance to the top of the atmosphere
//   multiscatter    32 x 32 LUT, (r, cos sun) -> isotropic multiple scattering (infinite orders)
//   skyview        192 x 108 LUT, sky luminance around the viewer (relative to the sun azimuth)
//   irradiance     cosine weighted sky integral, sun transmittance, horizon colour (CPU readback)
//
// Distances in km, planet centred. Outputs are in scene units: the sun illuminance outside the
// atmosphere is TidewaterSky.sun_illuminance (11 by default).

#define T_W 256.0
#define T_H 64.0
#define MS_RES 32.0
#define SV_W 192.0
#define SV_H 108.0

const float PI = 3.14159265358979;
const float ATMO_RG = 6360.0;
const float ATMO_RT = 6460.0;

layout(set = 0, binding = 0, std140) uniform AtmosphereParams {
	vec4 scales; // rayleigh scale, mie scale, mie g, ozone scale
	vec4 ground; // ground albedo rgb, view height (km from the planet centre)
	vec4 sun_illuminance; // rgb
	vec4 sun_dir; // xyz: the real sun (may be below the horizon)
} params;

struct Medium {
	vec3 ray_scat;
	float mie_scat;
	vec3 extinction;
	vec3 scattering;
};

Medium medium(float h_km) {
	float ray_density = exp(-h_km / 8.0);
	float mie_density = exp(-h_km / 1.2);
	float ozone_density = max(0.0, 1.0 - abs(h_km - 25.0) / 15.0);
	Medium m;
	m.ray_scat = vec3(5.802e-3, 13.558e-3, 33.1e-3) * ray_density * params.scales.x;
	m.mie_scat = 3.996e-3 * mie_density * params.scales.y;
	float mie_ext = 4.440e-3 * mie_density * params.scales.y;
	vec3 ozone_abs = vec3(0.650e-3, 1.881e-3, 0.085e-3) * ozone_density * params.scales.w;
	m.extinction = m.ray_scat + mie_ext + ozone_abs;
	m.scattering = m.ray_scat + m.mie_scat;
	return m;
}

vec2 transmittance_uv(float r, float mu) {
	float H = sqrt(ATMO_RT * ATMO_RT - ATMO_RG * ATMO_RG);
	float rho = sqrt(max(r * r - ATMO_RG * ATMO_RG, 0.0));
	float disc = r * r * (mu * mu - 1.0) + ATMO_RT * ATMO_RT;
	float d = max(0.0, -r * mu + sqrt(max(disc, 0.0)));
	float d_min = ATMO_RT - r;
	float d_max = rho + H;
	float x_mu = (d - d_min) / (d_max - d_min);
	float x_r = rho / H;
	return vec2((x_mu + 0.5 / T_W) * (T_W / (T_W + 1.0)), (x_r + 0.5 / T_H) * (T_H / (T_H + 1.0)));
}

// nearest positive ray / sphere intersection from ro (planet centred), -1 if none
float ray_sphere_nearest(vec3 ro, vec3 rd, float radius) {
	float b = dot(ro, rd);
	float c = dot(ro, ro) - radius * radius;
	float disc = b * b - c;
	if (disc < 0.0) {
		return -1.0;
	}
	float sq = sqrt(disc);
	float t0 = -b - sq;
	float t1 = -b + sq;
	return t0 > 0.0 ? t0 : (t1 > 0.0 ? t1 : -1.0);
}

#if !defined(KERNEL_TRANSMITTANCE)
layout(set = 0, binding = 1) uniform sampler2D transmittance_lut;

vec3 sample_transmittance(float r, float mu) {
	return textureLod(transmittance_lut, transmittance_uv(r, mu), 0.0).rgb;
}
#endif

#if defined(KERNEL_SKYVIEW)
layout(set = 0, binding = 2) uniform sampler2D multiscatter_lut;

vec3 sample_multiscatter(float r, float cos_sun) {
	vec2 uv = vec2(cos_sun * 0.5 + 0.5, (r - ATMO_RG) / (ATMO_RT - ATMO_RG));
	vec2 suv = uv * ((MS_RES - 1.0) / MS_RES) + 0.5 / MS_RES;
	return textureLod(multiscatter_lut, suv, 0.0).rgb;
}
#endif

#if defined(KERNEL_IRRADIANCE)
layout(set = 0, binding = 2) uniform sampler2D sky_view_lut;
layout(set = 0, binding = 3, std430) restrict writeonly buffer Irradiance {
	vec4 values[4];
} irr;

vec3 sky_luminance(vec3 dir) {
	float view_h = params.ground.w;
	float v_horizon = sqrt(max(view_h * view_h - ATMO_RG * ATMO_RG, 0.0));
	float beta = acos(v_horizon / view_h);
	float zenith_horizon = PI - beta;
	float view_zenith = acos(clamp(dir.y, -1.0, 1.0));
	float v_a = (1.0 - sqrt(max(1.0 - view_zenith / zenith_horizon, 0.0))) * 0.5;
	float v_b = sqrt(max((view_zenith - zenith_horizon) / beta, 0.0)) * 0.5 + 0.5;
	float v = view_zenith < zenith_horizon ? v_a : v_b;
	vec2 sun_h = normalize(params.sun_dir.xz + vec2(1e-5, 0.0));
	vec2 dir_h = normalize(dir.xz + vec2(1e-5, 0.0));
	float u = sqrt(clamp(dot(sun_h, dir_h) * -0.5 + 0.5, 0.0, 1.0));
	vec2 suv = vec2(u * ((SV_W - 1.0) / SV_W) + 0.5 / SV_W, v * ((SV_H - 1.0) / SV_H) + 0.5 / SV_H);
	return textureLod(sky_view_lut, suv, 0.0).rgb;
}
#endif

#if defined(KERNEL_TRANSMITTANCE) || defined(KERNEL_MULTISCATTER) || defined(KERNEL_SKYVIEW)
layout(set = 0, binding = 4, rgba16f) uniform restrict writeonly image2D out_lut;
#endif

#if defined(KERNEL_IRRADIANCE)
layout(local_size_x = 1, local_size_y = 1, local_size_z = 1) in;
#else
layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;
#endif

void main() {
#if defined(KERNEL_TRANSMITTANCE)
	ivec2 px = ivec2(gl_GlobalInvocationID.xy);
	vec2 uv = (vec2(px) + 0.5) / vec2(T_W, T_H);
	float x_mu = (uv.x - 0.5 / T_W) * (T_W / (T_W - 1.0));
	float x_r = (uv.y - 0.5 / T_H) * (T_H / (T_H - 1.0));
	float H = sqrt(ATMO_RT * ATMO_RT - ATMO_RG * ATMO_RG);
	float rho = x_r * H;
	float r = sqrt(rho * rho + ATMO_RG * ATMO_RG);
	float d_min = ATMO_RT - r;
	float d_max = rho + H;
	float d = d_min + x_mu * (d_max - d_min);
	float mu = d == 0.0 ? 1.0 : (H * H - rho * rho - d * d) / (2.0 * r * d);
	mu = clamp(mu, -1.0, 1.0);

	vec3 ro = vec3(0.0, r, 0.0);
	vec3 rd = vec3(sqrt(max(1.0 - mu * mu, 0.0)), mu, 0.0);
	float t_max = ray_sphere_nearest(ro, rd, ATMO_RT);
	const int STEPS = 40;
	float dt = t_max / float(STEPS);
	vec3 od = vec3(0.0);
	for (int i = 0; i < STEPS; i++) {
		float t = (float(i) + 0.5) * dt;
		vec3 p = ro + rd * t;
		od += medium(length(p) - ATMO_RG).extinction * dt;
	}
	imageStore(out_lut, px, vec4(exp(-od), 1.0));

#elif defined(KERNEL_MULTISCATTER)
	ivec2 px = ivec2(gl_GlobalInvocationID.xy);
	vec2 uv = ((vec2(px) + 0.5) / MS_RES - 0.5 / MS_RES) * (MS_RES / (MS_RES - 1.0));
	float cos_sun = uv.x * 2.0 - 1.0;
	float r = ATMO_RG + clamp(uv.y, 0.001, 0.999) * (ATMO_RT - ATMO_RG);
	vec3 sun_dir = normalize(vec3(0.0, cos_sun, -sqrt(max(1.0 - cos_sun * cos_sun, 0.0))));
	vec3 ro = vec3(0.0, r, 0.0);

	vec3 l_sum = vec3(0.0);
	vec3 fms_sum = vec3(0.0);
	const int SQ = 8;
	const float ISO_PHASE = 1.0 / (4.0 * PI);
	for (int i = 0; i < SQ * SQ; i++) {
		float ii = (float(i % SQ) + 0.5) / float(SQ);
		float jj = (float(i / SQ) + 0.5) / float(SQ);
		float theta = ii * 2.0 * PI;
		float phi = acos(1.0 - jj * 2.0);
		vec3 rd = vec3(cos(theta) * sin(phi), cos(phi), sin(theta) * sin(phi));
		float t_bottom = ray_sphere_nearest(ro, rd, ATMO_RG);
		float t_top = ray_sphere_nearest(ro, rd, ATMO_RT);
		bool hit_ground = t_bottom > 0.0;
		float t_max = hit_ground ? t_bottom : t_top;
		const int STEPS = 20;
		float dt = t_max / float(STEPS);
		vec3 throughput = vec3(1.0);
		vec3 L = vec3(0.0);
		vec3 fms = vec3(0.0);
		for (int s = 0; s < STEPS; s++) {
			float t = (float(s) + 0.3) * dt;
			vec3 p = ro + rd * t;
			float pr = length(p);
			Medium m = medium(pr - ATMO_RG);
			vec3 up = p / pr;
			float cos_sun_p = dot(up, sun_dir);
			vec3 t_sun = sample_transmittance(pr, cos_sun_p);
			float earth_shadow = ray_sphere_nearest(p, sun_dir, ATMO_RG) > 0.0 ? 0.0 : 1.0;
			vec3 S = t_sun * earth_shadow * m.scattering * ISO_PHASE;
			vec3 t_step = exp(-m.extinction * dt);
			vec3 ext = max(m.extinction, vec3(1e-6));
			L += throughput * (S - S * t_step) / ext;
			fms += throughput * (m.scattering - m.scattering * t_step) / ext;
			throughput *= t_step;
		}
		if (hit_ground) {
			vec3 p = ro + rd * t_max;
			vec3 up = normalize(p);
			float cos_s = dot(up, sun_dir);
			vec3 t_sun = sample_transmittance(ATMO_RG, cos_s);
			L += t_sun * throughput * max(cos_s, 0.0) * params.ground.rgb / PI;
		}
		l_sum += L * (4.0 * PI / float(SQ * SQ));
		fms_sum += fms * (4.0 * PI / float(SQ * SQ));
	}
	vec3 l_in = l_sum * ISO_PHASE;
	vec3 fms_avg = fms_sum * ISO_PHASE;
	vec3 l_ms = l_in / (vec3(1.0) - fms_avg);
	imageStore(out_lut, px, vec4(l_ms, 1.0));

#elif defined(KERNEL_SKYVIEW)
	ivec2 px = ivec2(gl_GlobalInvocationID.xy);
	if (px.x >= int(SV_W) || px.y >= int(SV_H)) {
		return;
	}
	vec2 uv = (vec2(px) + 0.5) / vec2(SV_W, SV_H);
	float u = (uv.x - 0.5 / SV_W) * (SV_W / (SV_W - 1.0));
	float v = (uv.y - 0.5 / SV_H) * (SV_H / (SV_H - 1.0));

	float view_h = params.ground.w;
	float v_horizon = sqrt(max(view_h * view_h - ATMO_RG * ATMO_RG, 0.0));
	float beta = acos(v_horizon / view_h);
	float zenith_horizon = PI - beta;
	float vza;
	if (v < 0.5) {
		float c = 1.0 - v * 2.0;
		c = 1.0 - c * c;
		vza = zenith_horizon * c;
	} else {
		float c = v * 2.0 - 1.0;
		vza = zenith_horizon + beta * c * c;
	}
	float cos_vz = cos(vza);
	float sin_vz = sin(vza);
	float light_view_cos = -(u * u * 2.0 - 1.0);
	float light_view_sin = sqrt(max(1.0 - light_view_cos * light_view_cos, 0.0));

	// local frame: up = +y, sun azimuth along +x
	float sun_cos_z = params.sun_dir.y;
	float sun_sin_z = sqrt(max(1.0 - sun_cos_z * sun_cos_z, 0.0));
	vec3 sun_dir = vec3(sun_sin_z, sun_cos_z, 0.0);
	vec3 rd = vec3(sin_vz * light_view_cos, cos_vz, sin_vz * light_view_sin);
	vec3 ro = vec3(0.0, view_h, 0.0);

	float t_bottom = ray_sphere_nearest(ro, rd, ATMO_RG);
	float t_top = ray_sphere_nearest(ro, rd, ATMO_RT);
	float t_max = t_bottom > 0.0 ? t_bottom : t_top;
	const int STEPS = 32;
	float cos_theta = dot(rd, sun_dir);
	float ray_phase = 3.0 / (16.0 * PI) * (cos_theta * cos_theta + 1.0);
	float g = params.scales.z;
	float g2 = g * g;
	// Cornette-Shanks
	float mie_phase = 3.0 / (8.0 * PI) * ((1.0 - g2) * (cos_theta * cos_theta + 1.0))
			/ ((g2 + 2.0) * pow(max(g2 + 1.0 - g * cos_theta * 2.0, 1e-4), 1.5));

	vec3 throughput = vec3(1.0);
	vec3 L = vec3(0.0);
	for (int i = 0; i < STEPS; i++) {
		// quadratic step distribution
		float t0 = float(i) / float(STEPS);
		float t1 = (float(i) + 1.0) / float(STEPS);
		float ta = t0 * t0 * t_max;
		float tb = t1 * t1 * t_max;
		float t = mix(ta, tb, 0.3);
		float dt = tb - ta;
		vec3 p = ro + rd * t;
		float pr = length(p);
		Medium m = medium(pr - ATMO_RG);
		vec3 up = p / pr;
		float cos_sun_p = dot(up, sun_dir);
		vec3 t_sun = sample_transmittance(pr, cos_sun_p);
		float earth_shadow = ray_sphere_nearest(p, sun_dir, ATMO_RG) > 0.0 ? 0.0 : 1.0;
		vec3 ms = sample_multiscatter(pr, cos_sun_p);
		vec3 phase_scat = m.ray_scat * ray_phase + vec3(m.mie_scat * mie_phase);
		vec3 S = t_sun * earth_shadow * phase_scat + ms * m.scattering;
		vec3 t_step = exp(-m.extinction * dt);
		vec3 ext = max(m.extinction, vec3(1e-6));
		L += throughput * (S - S * t_step) / ext;
		throughput *= t_step;
	}
	imageStore(out_lut, px, vec4(L * params.sun_illuminance.rgb, 1.0));

#elif defined(KERNEL_IRRADIANCE)
	vec3 sum = vec3(0.0);
	const int N = 16;
	for (int i = 0; i < N * N; i++) {
		float a = (float(i % N) + 0.5) / float(N);
		float b = (float(i / N) + 0.5) / float(N);
		// cosine-weighted hemisphere
		float r = sqrt(b);
		float phi = a * 2.0 * PI;
		vec3 dir = vec3(r * cos(phi), sqrt(max(1.0 - b, 0.0)), r * sin(phi));
		sum += sky_luminance(dir);
	}
	// E = PI * mean(L) for cosine weighted samples; stored as E / PI (a radiance)
	irr.values[0] = vec4(sum / float(N * N), 1.0);
	// sun transmittance at sea level for the current sun direction
	irr.values[1] = vec4(sample_transmittance(ATMO_RG + 0.001, params.sun_dir.y), 1.0);
	// horizon colour (average around the horizon)
	vec3 hs = vec3(0.0);
	for (int i = 0; i < 16; i++) {
		float phi = float(i) * (2.0 * PI / 16.0);
		hs += sky_luminance(normalize(vec3(cos(phi), 0.03, sin(phi))));
	}
	irr.values[2] = vec4(hs / 16.0, 1.0);
	// sun transmittance at the cloud layer (~1.5 km), for cloud lighting
	irr.values[3] = vec4(sample_transmittance(ATMO_RG + 1.5, params.sun_dir.y), 1.0);
#endif
}
