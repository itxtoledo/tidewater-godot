#[versions]

foam = "#define KERNEL_FOAM";
downsample = "#define KERNEL_DOWNSAMPLE";
detail_values = "#define KERNEL_DETAIL_VALUES";
detail_normalize = "#define KERNEL_DETAIL_NORMALIZE";

#[compute]

#version 450

#VERSION_DEFINES

// Procedural textures generated once on the GPU.
//   foam:   tileable sea foam pattern (port of Tidewater's FoamTexture.js)
//           R: foam density field (thresholded by coverage), G: fine bubbles,
//           B: soft large-scale mottling, A: streaks
//   detail: 4 channels of tileable smooth fbm for the large-scale sea variation (gusts, slicks,
//           windrows; port of Tidewater's SeaDetail.js, generated here instead of on the CPU),
//           normalized per channel to 0..1 by a min/max reduction
//   downsample: 2x2 box filter of one mip level into the next (rgba16f)

layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;

const float PI = 3.14159265358979;

#ifdef KERNEL_FOAM

layout(rgba16f, set = 0, binding = 0) uniform restrict writeonly image2D foam_out;
layout(push_constant, std430) uniform Push {
	uint size;
	uint pad0;
	uint pad1;
	uint pad2;
}
pc;

vec2 hash2(vec2 p) {
	return fract(sin(vec2(dot(p, vec2(127.1, 311.7)), dot(p, vec2(269.5, 183.3)))) * 43758.5453);
}

// GLSL-style mod: x - y * floor(x / y)
vec2 fmod2(vec2 x, float y) {
	return x - y * floor(x / y);
}

// periodic worley F1 with jittered cell sizes
float worley(vec2 uv, float cells) {
	vec2 p = uv * cells;
	vec2 ip = floor(p);
	vec2 fp = fract(p);
	float f1 = 8.0;
	for (int j = -1; j <= 1; j++) {
		for (int i = -1; i <= 1; i++) {
			vec2 o = vec2(float(i), float(j));
			vec2 cell = fmod2(ip + o, cells);
			vec2 h = hash2(cell);
			f1 = min(f1, length(o + h - fp));
		}
	}
	return f1;
}

float vnoise(vec2 uv, float cells) {
	vec2 p = uv * cells;
	vec2 i = floor(p);
	vec2 f = fract(p);
	vec2 u = f * f * (3.0 - f * 2.0);
	float a = hash2(fmod2(i, cells)).x;
	float b = hash2(fmod2(i + vec2(1.0, 0.0), cells)).x;
	float c = hash2(fmod2(i + vec2(0.0, 1.0), cells)).x;
	float d = hash2(fmod2(i + vec2(1.0, 1.0), cells)).x;
	return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
}

// fbm with octave weights 1/2, 1/4, ... normalized
float fbm(vec2 uv, float base, int octaves) {
	float s = 0.0;
	float a = 0.5;
	float n = 0.0;
	for (int o = 0; o < octaves; o++) {
		s += vnoise(uv, base * exp2(float(o))) * a;
		n += a;
		a *= 0.5;
	}
	return s / n;
}

void main() {
	uvec2 px = gl_GlobalInvocationID.xy;
	if (px.x >= pc.size || px.y >= pc.size) {
		return;
	}
	vec2 uv = (vec2(px) + 0.5) / float(pc.size);

	// domain warp (organic, flowing shapes)
	vec2 w1 = (vec2(fbm(uv, 3.0, 4), fbm(uv + 0.43, 3.0, 4)) - 0.5) * 0.14;
	vec2 wuv = uv + w1;

	// density: ragged rafts
	float dens = fbm(wuv, 4.0, 6);

	// holes of many sizes punched through the mat (worley, radius varied by noise)
	float hole_a = smoothstep(0.28, 0.12, worley(wuv, 7.0) + (fbm(uv, 16.0, 3) - 0.5) * 0.25);
	float hole_b = smoothstep(0.30, 0.16, worley(wuv + 0.17, 19.0) + (fbm(uv, 32.0, 2) - 0.5) * 0.3);
	float hole_c = smoothstep(0.32, 0.18, worley(wuv + 0.61, 47.0));
	float holes = clamp(hole_a * 0.9 + hole_b * 0.7 + hole_c * 0.45, 0.0, 1.0);

	// fine bubbles: small bright dots
	float bub = smoothstep(0.24, 0.08, worley(uv + 0.33, 140.0)) * 0.8 + smoothstep(0.2, 0.05, worley(uv + 0.71, 260.0)) * 0.5;

	// streaks (drawn out by flow)
	vec2 suv = uv + w1 * 2.0;
	float streak = fbm(suv, 12.0, 4);

	float foam = clamp(dens * 1.35 - holes * 0.55 + bub * 0.08, 0.0, 1.0);
	float mottle = fbm(uv, 2.0, 3);

	imageStore(foam_out, ivec2(px), vec4(foam, clamp(bub, 0.0, 1.0), mottle, streak));
}

#endif

#ifdef KERNEL_DOWNSAMPLE

layout(rgba16f, set = 0, binding = 0) uniform restrict readonly image2D src_level;
layout(rgba16f, set = 0, binding = 1) uniform restrict writeonly image2D dst_level;
layout(push_constant, std430) uniform Push {
	uint dst_size;
	uint pad0;
	uint pad1;
	uint pad2;
}
pc;

void main() {
	uvec2 p = gl_GlobalInvocationID.xy;
	if (p.x >= pc.dst_size || p.y >= pc.dst_size) {
		return;
	}
	ivec2 s = ivec2(p) * 2;
	vec4 v = imageLoad(src_level, s) + imageLoad(src_level, s + ivec2(1, 0)) + imageLoad(src_level, s + ivec2(0, 1)) + imageLoad(src_level, s + ivec2(1, 1));
	imageStore(dst_level, ivec2(p), v * 0.25);
}

#endif

#if defined(KERNEL_DETAIL_VALUES) || defined(KERNEL_DETAIL_NORMALIZE)

layout(set = 0, binding = 0, std430) restrict buffer ValueBuffer {
	vec4 values[];
};
// per channel: [0..3] encoded min, [4..7] encoded max
layout(set = 0, binding = 1, std430) restrict buffer MinMaxBuffer {
	uint minmax[];
};
layout(push_constant, std430) uniform Push {
	uint size;
	uint pad0;
	uint pad1;
	uint pad2;
}
pc;

#endif

#ifdef KERNEL_DETAIL_VALUES

uint hash_u(uvec3 v) {
	uint h = v.x * 1597334677u ^ v.y * 3812015801u ^ v.z * 2798796415u;
	h ^= h >> 16u;
	h *= 2246822519u;
	h ^= h >> 13u;
	h *= 3266489917u;
	h ^= h >> 16u;
	return h;
}

// periodic gradient noise on an n x n lattice (a random unit gradient per cell, per octave and seed)
float grad_noise(vec2 p, int n, uint seed) {
	vec2 i = floor(p);
	vec2 f = p - i;
	ivec2 ii = ivec2(i);
	float result[4];
	for (int k = 0; k < 4; k++) {
		ivec2 o = ivec2(k & 1, k >> 1);
		ivec2 c = ((ii + o) % n + n) % n;
		float a = float(hash_u(uvec3(uint(c.x), uint(c.y), seed)) & 0xFFFFFFu) / 16777216.0 * 2.0 * PI;
		result[k] = dot(vec2(cos(a), sin(a)), f - vec2(o));
	}
	vec2 u = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);
	float x0 = mix(result[0], result[1], u.x);
	float x1 = mix(result[2], result[3], u.x);
	return mix(x0, x1, u.y);
}

float channel(vec2 uv, uint seed, int freq, int octaves) {
	float v = 0.0;
	float amp = 1.0;
	float norm = 0.0;
	for (int o = 0; o < octaves; o++) {
		int n = freq << o;
		v += grad_noise(uv * float(n), n, seed * 131u + uint(o) * 7919u) * amp;
		norm += amp;
		amp *= 0.5;
	}
	return v / norm;
}

uint encode(float v) {
	// shifted to positive values, whose IEEE bits sort like unsigned integers
	return floatBitsToUint(v + 8.0);
}

void main() {
	uvec2 px = gl_GlobalInvocationID.xy;
	if (px.x >= pc.size || px.y >= pc.size) {
		return;
	}
	vec2 uv = vec2(px) / float(pc.size);
	vec4 v = vec4(channel(uv, 11u, 4, 4), channel(uv, 23u, 5, 4), channel(uv, 37u, 4, 3), channel(uv, 53u, 6, 3));
	values[px.y * pc.size + px.x] = v;
	for (int c = 0; c < 4; c++) {
		atomicMin(minmax[c], encode(v[c]));
		atomicMax(minmax[c + 4], encode(v[c]));
	}
}

#endif

#ifdef KERNEL_DETAIL_NORMALIZE

layout(rgba16f, set = 0, binding = 2) uniform restrict writeonly image2D detail_out;

void main() {
	uvec2 px = gl_GlobalInvocationID.xy;
	if (px.x >= pc.size || px.y >= pc.size) {
		return;
	}
	vec4 v = values[px.y * pc.size + px.x];
	vec4 mn = vec4(uintBitsToFloat(minmax[0]), uintBitsToFloat(minmax[1]), uintBitsToFloat(minmax[2]), uintBitsToFloat(minmax[3])) - 8.0;
	vec4 mx = vec4(uintBitsToFloat(minmax[4]), uintBitsToFloat(minmax[5]), uintBitsToFloat(minmax[6]), uintBitsToFloat(minmax[7])) - 8.0;
	imageStore(detail_out, ivec2(px), clamp((v - mn) / max(mx - mn, vec4(1e-5)), 0.0, 1.0));
}

#endif
