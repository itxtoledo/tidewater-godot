#[versions]

init = "#define KERNEL_INIT";
conjugate = "#define KERNEL_CONJUGATE";
rows = "#define KERNEL_ROWS";
columns = "#define KERNEL_COLUMNS";
mips_a = "#define KERNEL_MIPS_A";
mips_b = "#define KERNEL_MIPS_B";
pack = "#define KERNEL_PACK";

#[compute]

#version 450

#VERSION_DEFINES

// Multi-cascade FFT ocean (Tessendorf) with a Horvath / JONSWAP / TMA spectrum.
// Port of Tidewater's OceanFFT.js (WGSL) to Godot RenderingDevice GLSL.
//
// Each frame runs two FFT dispatches for all cascades:
//   1. rows: time-evolves the spectrum (h0 -> h(k, t)), builds 4 packed complex fields and runs a
//      256-point radix-2 IFFT per row in workgroup memory.
//   2. columns: IFFT per column, sign correction, Jacobian based foam accumulation, and writes the
//      displacement / derivative array textures (level 0).
// followed by two mip kernels (levels 1..5 through workgroup memory, then 6..8).
//
// Packed complex fields (two real fields per complex IFFT):
//   c0 = Dx     + i Dz        c1 = Dy     + i dDx/dz
//   c2 = dDy/dx + i dDy/dz    c3 = dDx/dx + i dDz/dz

#define N 256u
#define HALF 128u
#define LOG2N 8u
#define CASCADES 4u

const float G = 9.81;
const float PI = 3.14159265358979;
const float TWO_PI = 6.28318530717959;

float sat(float x) {
	return clamp(x, 0.0, 1.0);
}

#if defined(KERNEL_INIT) || defined(KERNEL_ROWS) || defined(KERNEL_COLUMNS)
layout(set = 0, binding = 0, std140) uniform OceanParams {
	vec4 sizes[4]; // x = tile size (m)
	vec4 cuts[4]; // x = low wavenumber cut, y = high cut
	vec4 sys_a[2]; // per wave system: scale, wind angle (rad), spread blend, swell
	vec4 sys_b[2]; // per wave system: alpha, peak omega, gamma, short waves fade
	float choppiness;
	float foam_bias;
	float foam_gain;
	float foam_decay;
	float foam_add;
	float time;
	float depth;
	float seed;
	float dt;
	float pad0;
	float pad1;
	float pad2;
}
ocean;
#endif

// --------------------------------------------------------------------------------- helpers

uint pcg(uint v) {
	uint state = v * 747796405u + 2891336453u;
	uint word = ((state >> ((state >> 28u) + 4u)) ^ state) * 277803737u;
	return (word >> 22u) ^ word;
}

float to_unit(uint h) {
	return float(h >> 8u) * (1.0 / 16777216.0) + (0.5 / 16777216.0);
}

uint bit_reverse8(uint v) {
	uint r = v;
	r = ((r & 0x55u) << 1u) | ((r >> 1u) & 0x55u);
	r = ((r & 0x33u) << 2u) | ((r >> 2u) & 0x33u);
	r = ((r & 0x0Fu) << 4u) | ((r >> 4u) & 0x0Fu);
	return r;
}

// complex multiply of two packed complex numbers (v.xy, v.zw) by the complex w
vec4 cmul2(vec4 v, vec2 w) {
	return vec4(v.x * w.x - v.y * w.y, v.x * w.y + v.y * w.x, v.z * w.x - v.w * w.y, v.z * w.y + v.w * w.x);
}

// ------------------------------------------------------------------------- spectrum

#ifdef KERNEL_INIT

layout(local_size_x = 16, local_size_y = 16, local_size_z = 1) in;
layout(set = 0, binding = 1, std430) restrict writeonly buffer H0Buffer {
	vec2 h0[];
};
layout(set = 0, binding = 2, std430) restrict writeonly buffer WaveBuffer {
	vec4 wave_data[];
};

float dispersion(float k) {
	return sqrt(k * G * tanh(min(k * ocean.depth, 20.0)));
}

float dispersion_derivative(float k) {
	float kd = min(k * ocean.depth, 20.0);
	float th = tanh(kd);
	float ch = cosh(kd);
	return G * (ocean.depth * k / (ch * ch) + th) / dispersion(k) * 0.5;
}

// Kitaigorodskii depth attenuation (TMA spectrum)
float tma_correction(float omega) {
	float omega_h = omega * sqrt(ocean.depth / G);
	float a = omega_h * omega_h * 0.5;
	float b = 1.0 - pow(2.0 - omega_h, 2.0) * 0.5;
	return omega_h <= 1.0 ? a : (omega_h < 2.0 ? b : 1.0);
}

float jonswap(float omega, vec4 sa, vec4 sb) {
	float alpha = sb.x;
	float peak_omega = sb.y;
	float gamma = sb.z;
	float sigma = omega <= peak_omega ? 0.07 : 0.09;
	float d = omega - peak_omega;
	float r = exp(-d * d / (sigma * sigma * peak_omega * peak_omega * 2.0));
	float inv = 1.0 / omega;
	float po = peak_omega * inv;
	return sa.x * tma_correction(omega) * alpha * (G * G) * pow(inv, 5.0) * exp(pow(po, 4.0) * -1.25) * pow(abs(gamma), r);
}

float normalisation_factor(float s) {
	float s2 = s * s;
	float s3 = s2 * s;
	float s4 = s3 * s;
	float lo = s4 * -0.000564 + s3 * 0.00776 - s2 * 0.044 + s * 0.192 + 0.163;
	float hi = s4 * -4.80e-08 + s3 * 1.07e-05 - s2 * 9.53e-04 + s * 5.90e-02 + 3.93e-01;
	return s < 5.0 ? lo : hi;
}

// Hasselmann / Donelan-Banner style directional spreading, blended with cos^2
float direction_spectrum(float theta, float omega, vec4 sa, vec4 sb) {
	float peak_omega = sb.y;
	float ratio = omega / peak_omega;
	float spread_power = omega > peak_omega ? pow(abs(ratio), -2.5) * 9.77 : pow(abs(ratio), 5.0) * 6.97;
	float s = spread_power + tanh(min(ratio, 20.0)) * 16.0 * sa.w * sa.w;
	float d_theta = theta - sa.y;
	float cos2s = normalisation_factor(s) * pow(abs(cos(d_theta * 0.5)), s * 2.0);
	float cos_t = cos(d_theta);
	float base = cos_t * cos_t * (2.0 / PI) * (cos_t > 0.0 ? 1.0 : 0.0);
	return mix(base, cos2s, sa.z);
}

float short_waves_fade(float k, vec4 sb) {
	return exp(-sb.w * sb.w * k * k);
}

void main() {
	int x = int(gl_GlobalInvocationID.x);
	int y = int(gl_GlobalInvocationID.y);
	int c = int(gl_GlobalInvocationID.z);
	int idx = c * int(N * N) + y * int(N) + x;

	float L = ocean.sizes[c].x;
	float dk = TWO_PI / L;
	float kx = float(x - int(HALF)) * dk;
	float kz = float(y - int(HALF)) * dk;
	float k_len = length(vec2(kx, kz));

	vec2 out_h = vec2(0.0);
	vec4 out_w = vec4(kx, kz, 0.0, 0.0);

	if (k_len >= ocean.cuts[c].x && k_len <= ocean.cuts[c].y) {
		float omega = dispersion(k_len);
		float d_omega = dispersion_derivative(k_len);
		float theta = atan(kz, kx);

		vec4 sa0 = ocean.sys_a[0];
		vec4 sb0 = ocean.sys_b[0];
		vec4 sa1 = ocean.sys_a[1];
		vec4 sb1 = ocean.sys_b[1];

		float S0 = jonswap(omega, sa0, sb0) * direction_spectrum(theta, omega, sa0, sb0) * short_waves_fade(k_len, sb0);
		float S1 = jonswap(omega, sa1, sb1) * direction_spectrum(theta, omega, sa1, sb1) * short_waves_fade(k_len, sb1);
		float S = max(S0 + S1, 0.0);

		// E|h0|^2 = S(k) dk^2 / 2 so that var(height) = sum S(k) dk^2 (h has both +k and -k terms)
		float amp = sqrt(S * abs(d_omega) / k_len * dk * dk) * 0.5;

		// gaussian random pair (Box-Muller)
		uint seed = uint(idx) * 4u + uint(ocean.seed) * 7919u;
		float u1 = to_unit(pcg(seed));
		float u2 = to_unit(pcg(seed + 1u));
		float r = sqrt(log(u1) * -2.0);
		out_h = vec2(r * cos(u2 * TWO_PI), r * sin(u2 * TWO_PI)) * amp;
		out_w = vec4(kx, kz, 1.0 / k_len, omega);
	}

	h0[idx] = out_h;
	wave_data[idx] = out_w;
}

#endif

// ----------------------------------------------- spectrum: h0(k) next to conj(h0(-k)), foam reset

#ifdef KERNEL_CONJUGATE

layout(local_size_x = 16, local_size_y = 16, local_size_z = 1) in;
layout(set = 0, binding = 0, std430) restrict readonly buffer H0Buffer {
	vec2 h0[];
};
layout(set = 0, binding = 1, std430) restrict writeonly buffer SpectrumBuffer {
	vec4 spectrum[];
};
layout(set = 0, binding = 2, std430) restrict writeonly buffer FoamBuffer {
	float foam[];
};

void main() {
	int x = int(gl_GlobalInvocationID.x);
	int y = int(gl_GlobalInvocationID.y);
	int c = int(gl_GlobalInvocationID.z);
	int base = c * int(N * N);
	int idx = base + y * int(N) + x;
	int xm = (int(N) - x) % int(N);
	int ym = (int(N) - y) % int(N);
	vec2 hm = h0[base + ym * int(N) + xm];
	vec2 cur = h0[idx];
	spectrum[idx] = vec4(cur.x, cur.y, hm.x, -hm.y);
	foam[idx] = 0.0;
}

#endif

// ------------------------------------------------------------------------------ IFFT

#if defined(KERNEL_ROWS) || defined(KERNEL_COLUMNS)

layout(local_size_x = 128, local_size_y = 1, local_size_z = 1) in;

shared vec4 fft_shared[N * 2u];

void fft_stages(uint t) {
	for (uint s = 0u; s < LOG2N; s++) {
		uint half_size = 1u << s;
		uint pos = t & (half_size - 1u);
		uint i = ((t >> s) << (s + 1u)) | pos;
		uint j = i + half_size;
		float ang = float(pos) * PI / float(half_size);
		vec2 w = vec2(cos(ang), sin(ang));
		uint i2 = i * 2u;
		uint j2 = j * 2u;
		vec4 a0 = fft_shared[i2];
		vec4 a1 = fft_shared[i2 + 1u];
		vec4 b0 = cmul2(fft_shared[j2], w);
		vec4 b1 = cmul2(fft_shared[j2 + 1u], w);
		fft_shared[i2] = a0 + b0;
		fft_shared[i2 + 1u] = a1 + b1;
		fft_shared[j2] = a0 - b0;
		fft_shared[j2 + 1u] = a1 - b1;
		memoryBarrierShared();
		barrier();
	}
}

#endif

#ifdef KERNEL_ROWS

layout(set = 0, binding = 1, std430) restrict readonly buffer SpectrumBuffer {
	vec4 spectrum[];
};
layout(set = 0, binding = 2, std430) restrict readonly buffer WaveBuffer {
	vec4 wave_data[];
};
layout(set = 0, binding = 3, std430) restrict writeonly buffer TmpBuffer {
	vec4 tmp[];
};

void main() {
	uint t = gl_LocalInvocationID.x;
	uint row = gl_WorkGroupID.x;
	uint c = gl_WorkGroupID.y;
	uint base = c * N * N + row * N;
	float time = ocean.time;

	for (uint e = 0u; e < 2u; e++) {
		uint x = t + e * HALF;
		uint idx = base + x;
		vec4 w = wave_data[idx];
		vec4 hv = spectrum[idx];
		float ph = w.w * time;
		float cs = cos(ph);
		float sn = sin(ph);

		// h = h0 * e^{i w t} + conj(h0(-k)) * e^{-i w t}
		float hr = hv.x * cs - hv.y * sn + hv.z * cs + hv.w * sn;
		float hi = hv.x * sn + hv.y * cs - hv.z * sn + hv.w * cs;

		float kx = w.x;
		float kz = w.y;
		float ik = w.z;
		float fx = kx * ik;
		float fz = kz * ik;

		// Dx_hat = i kx/k h, Dz_hat = i kz/k h  ->  c0 = Dx + i Dz
		vec2 c0 = vec2(-(fx * hi + fz * hr), fx * hr - fz * hi);
		// c1 = Dy + i dDx/dz,  dDx/dz_hat = -kx kz / k h
		float q = -(kx * kz * ik);
		vec2 c1 = vec2(hr - q * hi, hi + q * hr);
		// c2 = dDy/dx + i dDy/dz
		vec2 c2 = vec2(-(kx * hi + kz * hr), kx * hr - kz * hi);
		// c3 = dDx/dx + i dDz/dz
		float a = -(kx * kx * ik);
		float b = -(kz * kz * ik);
		vec2 c3 = vec2(a * hr - b * hi, a * hi + b * hr);

		uint r = bit_reverse8(x) * 2u;
		fft_shared[r] = vec4(c0, c1);
		fft_shared[r + 1u] = vec4(c2, c3);
	}

	memoryBarrierShared();
	barrier();
	fft_stages(t);

	for (uint e = 0u; e < 2u; e++) {
		uint x = t + e * HALF;
		uint o = (base + x) * 2u;
		tmp[o] = fft_shared[x * 2u];
		tmp[o + 1u] = fft_shared[x * 2u + 1u];
	}
}

#endif

#ifdef KERNEL_COLUMNS

layout(set = 0, binding = 1, std430) restrict readonly buffer TmpBuffer {
	vec4 tmp[];
};
layout(set = 0, binding = 2, std430) restrict buffer FoamBuffer {
	float foam[];
};
layout(set = 0, binding = 3, std430) restrict writeonly buffer MipSourceBuffer {
	vec4 mip_src[];
};
layout(rgba16f, set = 0, binding = 4) uniform restrict writeonly image2DArray disp_out;
layout(rgba16f, set = 0, binding = 5) uniform restrict writeonly image2DArray deriv_out;

void main() {
	uint t = gl_LocalInvocationID.x;
	uint col = gl_WorkGroupID.x;
	uint c = gl_WorkGroupID.y;
	uint base = c * N * N;

	for (uint e = 0u; e < 2u; e++) {
		uint y = t + e * HALF;
		uint idx = base + y * N + col;
		uint r = bit_reverse8(y) * 2u;
		fft_shared[r] = tmp[idx * 2u];
		fft_shared[r + 1u] = tmp[idx * 2u + 1u];
	}

	memoryBarrierShared();
	barrier();
	fft_stages(t);

	float lambda = ocean.choppiness;
	for (uint e = 0u; e < 2u; e++) {
		uint y = t + e * HALF;
		uint idx = base + y * N + col;
		float sgn = ((col + y) & 1u) == 0u ? 1.0 : -1.0;
		vec4 A = fft_shared[y * 2u] * sgn;
		vec4 B = fft_shared[y * 2u + 1u] * sgn;

		float Dx = A.x;
		float Dz = A.y;
		float Dy = A.z;
		float Dxz = A.w;
		float Dyx = B.x;
		float Dyz = B.y;
		float Dxx = B.z;
		float Dzz = B.w;

		float jxx = lambda * Dxx + 1.0;
		float jzz = lambda * Dzz + 1.0;
		float jxz = lambda * Dxz;
		float J = jxx * jzz - jxz * jxz;

		// Persistent foam: generated where the surface compresses (J < bias),
		// then slowly decays so whitecaps leave trailing foam patches.
		float prev = foam[idx];
		float gen = sat((ocean.foam_bias - J) * ocean.foam_gain);
		float f = prev * exp(-ocean.foam_decay * ocean.dt) + gen * ocean.foam_add * ocean.dt;
		float f_new = clamp(max(f, gen * 0.5), 0.0, 1.5);
		foam[idx] = f_new;

		ivec3 p = ivec3(int(col), int(y), int(c));
		vec4 v_disp = vec4(lambda * Dx, Dy, lambda * Dz, f_new);
		vec4 v_deriv = vec4(Dyx, Dyz, lambda * Dxx, lambda * Dzz);
		imageStore(disp_out, p, v_disp);
		imageStore(deriv_out, p, v_deriv);
		mip_src[idx * 2u] = v_disp;
		mip_src[idx * 2u + 1u] = v_deriv;
	}
}

#endif

// ------------------------------------------------------------------------------ mips
// A: 16x16 threads per 32x32 texel tile of level 0 -> levels 1..5 through workgroup memory
// B: one 8x8 workgroup per layer -> levels 6..8
// push constant `field` selects the texture: 0 = displacement, 1 = derivatives

#if defined(KERNEL_MIPS_A) || defined(KERNEL_MIPS_B)
layout(push_constant, std430) uniform MipPush {
	uint field;
	uint pad0;
	uint pad1;
	uint pad2;
}
pc;

// threads (lx, ly) < W reduce a 2x2 block of FROM (row length 2 W) into level IMG, then TO
#define REDUCE_STEP(FROM, TO, W, IMG)                                                                  \
	if (lx < W && ly < W) {                                                                            \
		uint i = ly * 4u * W + lx * 2u;                                                                \
		vec4 v = (FROM[i] + FROM[i + 1u] + FROM[i + 2u * W] + FROM[i + 2u * W + 1u]) * 0.25;           \
		imageStore(IMG, ivec3(int(gx * W + lx), int(gy * W + ly), int(c)), v);                         \
		TO[ly * W + lx] = v;                                                                           \
	}
#endif

#ifdef KERNEL_MIPS_A

layout(local_size_x = 16, local_size_y = 16, local_size_z = 1) in;
layout(set = 0, binding = 0, std430) restrict readonly buffer MipSourceBuffer {
	vec4 mip_src[];
};
layout(set = 0, binding = 1, std430) restrict writeonly buffer MipMidBuffer {
	vec4 mip_mid[];
};
layout(rgba16f, set = 0, binding = 2) uniform restrict writeonly image2DArray out1;
layout(rgba16f, set = 0, binding = 3) uniform restrict writeonly image2DArray out2;
layout(rgba16f, set = 0, binding = 4) uniform restrict writeonly image2DArray out3;
layout(rgba16f, set = 0, binding = 5) uniform restrict writeonly image2DArray out4;
layout(rgba16f, set = 0, binding = 6) uniform restrict writeonly image2DArray out5;

shared vec4 s1[256];
shared vec4 s2[64];
shared vec4 s3[16];
shared vec4 s4[4];

vec4 src(uint c, uint x, uint y) {
	return mip_src[(c * N * N + y * N + x) * 2u + pc.field];
}

void main() {
	uint lx = gl_LocalInvocationID.x;
	uint ly = gl_LocalInvocationID.y;
	uint gx = gl_WorkGroupID.x;
	uint gy = gl_WorkGroupID.y;
	uint c = gl_WorkGroupID.z;
	uint x1 = gx * 16u + lx;
	uint y1 = gy * 16u + ly;
	uint x0 = x1 * 2u;
	uint y0 = y1 * 2u;
	vec4 v1 = (src(c, x0, y0) + src(c, x0 + 1u, y0) + src(c, x0, y0 + 1u) + src(c, x0 + 1u, y0 + 1u)) * 0.25;
	imageStore(out1, ivec3(int(x1), int(y1), int(c)), v1);
	s1[ly * 16u + lx] = v1;
	memoryBarrierShared();
	barrier();
	REDUCE_STEP(s1, s2, 8u, out2)
	memoryBarrierShared();
	barrier();
	REDUCE_STEP(s2, s3, 4u, out3)
	memoryBarrierShared();
	barrier();
	REDUCE_STEP(s3, s4, 2u, out4)
	memoryBarrierShared();
	barrier();
	if (lx == 0u && ly == 0u) {
		vec4 v = (s4[0] + s4[1] + s4[2] + s4[3]) * 0.25;
		imageStore(out5, ivec3(int(gx), int(gy), int(c)), v);
		mip_mid[(c * 64u + gy * 8u + gx) * 2u + pc.field] = v;
	}
}

#endif

#ifdef KERNEL_MIPS_B

layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;
layout(set = 0, binding = 0, std430) restrict readonly buffer MipMidBuffer {
	vec4 mip_mid[];
};
layout(rgba16f, set = 0, binding = 1) uniform restrict writeonly image2DArray out6;
layout(rgba16f, set = 0, binding = 2) uniform restrict writeonly image2DArray out7;
layout(rgba16f, set = 0, binding = 3) uniform restrict writeonly image2DArray out8;

shared vec4 s5[64];
shared vec4 s6[16];
shared vec4 s7[4];

void main() {
	uint lx = gl_LocalInvocationID.x;
	uint ly = gl_LocalInvocationID.y;
	uint c = gl_WorkGroupID.z;
	uint gx = 0u;
	uint gy = 0u;
	s5[ly * 8u + lx] = mip_mid[(c * 64u + ly * 8u + lx) * 2u + pc.field];
	memoryBarrierShared();
	barrier();
	REDUCE_STEP(s5, s6, 4u, out6)
	memoryBarrierShared();
	barrier();
	REDUCE_STEP(s6, s7, 2u, out7)
	memoryBarrierShared();
	barrier();
	if (lx == 0u && ly == 0u) {
		vec4 v = (s7[0] + s7[1] + s7[2] + s7[3]) * 0.25;
		imageStore(out8, ivec3(0, 0, int(c)), v);
	}
}

#endif

// --------------------------------------------------------------- CPU readback pack
// Copies a coarse level (64 x 64 per cascade, from the level-2 averages kept in mip_src order)
// of the displacement into a tightly packed float buffer: xyz per texel, cascades one after the
// other. Read back asynchronously for CPU wave queries (buoyancy, gameplay).

#ifdef KERNEL_PACK

layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;
layout(set = 0, binding = 0) uniform sampler2DArray disp_tex;
layout(set = 0, binding = 1, std430) restrict writeonly buffer PackBuffer {
	float packed[];
};
layout(push_constant, std430) uniform PackPush {
	uint res;
	uint level;
	uint pad0;
	uint pad1;
}
pp;

void main() {
	uvec3 id = gl_GlobalInvocationID;
	if (id.x >= pp.res || id.y >= pp.res) {
		return;
	}
	vec4 v = texelFetch(disp_tex, ivec3(int(id.x), int(id.y), int(id.z)), int(pp.level));
	uint o = ((id.z * pp.res + id.y) * pp.res + id.x) * 4u;
	packed[o] = v.x;
	packed[o + 1u] = v.y;
	packed[o + 2u] = v.z;
	packed[o + 3u] = v.w;
}

#endif
