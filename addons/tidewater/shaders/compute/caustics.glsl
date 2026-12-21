#[versions]

splat = "#define KERNEL_SPLAT";
resolve = "#define KERNEL_RESOLVE";

#[compute]

#version 450

#VERSION_DEFINES

// Refraction caustics for the Godot port of Tidewater (ocean/Caustics.js).
//
// Like the original, light is traced as photons: every texel of the surface tile (cascade 2,
// 33.3 m by default) refracts the key light through the displaced, sloped water surface and lands
// on two receiver planes (a shallow and a deep focal depth). Photons are splatted bilinearly with
// atomics into a toroidal grid (Tidewater rasterizes the refracted grid instead), then resolved
// into an rg16f texture whose mean is 1: r = shallow, g = deep.

#define RES 512u

layout(set = 0, binding = 0, std140) uniform Params {
	vec4 light; // refracted light direction xyz (pointing down), unused
	vec4 tile; // tile size (m), shallow depth (m), deep depth (m), cascade index
	vec4 misc; // choppiness / amplitude, photons per texel, unused, unused
} params;

layout(set = 0, binding = 1, std430) restrict buffer Accum {
	uint values[];
} accum;

#if defined(KERNEL_SPLAT)
layout(set = 0, binding = 2) uniform sampler2DArray displacement_tex;
layout(set = 0, binding = 3) uniform sampler2DArray derivatives_tex;
layout(local_size_x = 16, local_size_y = 16, local_size_z = 1) in;

void splat(uint layer, vec2 cell, float energy) {
	vec2 g = cell - 0.5;
	ivec2 i0 = ivec2(floor(g));
	vec2 f = g - vec2(i0);
	float w[4] = float[4]((1.0 - f.x) * (1.0 - f.y), f.x * (1.0 - f.y), (1.0 - f.x) * f.y, f.x * f.y);
	ivec2 o[4] = ivec2[4](ivec2(0, 0), ivec2(1, 0), ivec2(0, 1), ivec2(1, 1));
	for (int k = 0; k < 4; k++) {
		ivec2 c = (i0 + o[k]) & int(RES - 1u);
		uint idx = layer * RES * RES + uint(c.y) * RES + uint(c.x);
		atomicAdd(accum.values[idx], uint(w[k] * energy * 256.0 + 0.5));
	}
}

void main() {
	uvec2 id = gl_GlobalInvocationID.xy;
	if (id.x >= RES || id.y >= RES) {
		return;
	}
	float tile = params.tile.x;
	float layer = params.tile.w;
	vec2 uv = (vec2(id) + 0.5) / float(RES);
	vec2 x = uv * tile;
	vec4 d = textureLod(displacement_tex, vec3(uv, layer), 0.0) * params.misc.x;
	vec4 der = textureLod(derivatives_tex, vec3(uv, layer), 0.0) * params.misc.x;
	// slope of the displaced surface (Lagrangian derivatives)
	vec2 slope = vec2(der.x / max(1.0 + der.z, 0.1), der.y / max(1.0 + der.w, 0.1));
	vec3 n = normalize(vec3(-slope.x, 1.0, -slope.y));
	vec3 r = refract(params.light.xyz, n, 1.0 / 1.333);
	if (r.y >= -0.05) {
		return;
	}
	vec2 surface = x + d.xz;
	// the flat surface reference: rays through a flat surface land shifted by the same amount
	vec3 r0 = refract(params.light.xyz, vec3(0.0, 1.0, 0.0), 1.0 / 1.333);
	for (uint k = 0u; k < 2u; k++) {
		float depth = k == 0u ? params.tile.y : params.tile.z;
		vec2 hit = surface + r.xz / -r.y * depth - r0.xz / -r0.y * depth;
		splat(k, hit / tile * float(RES), 1.0);
	}
}
#endif

#if defined(KERNEL_RESOLVE)
layout(set = 0, binding = 2, rg16f) uniform restrict writeonly image2D out_caustics;
layout(local_size_x = 16, local_size_y = 16, local_size_z = 1) in;

void main() {
	uvec2 id = gl_GlobalInvocationID.xy;
	if (id.x >= RES || id.y >= RES) {
		return;
	}
	vec2 v = vec2(0.0);
	// light blur (3x3 tent) to hide photon noise, and clear for the next frame
	for (int y = -1; y <= 1; y++) {
		for (int x = -1; x <= 1; x++) {
			uvec2 c = (id + uvec2(ivec2(x, y) + int(RES))) & (RES - 1u);
			float w = (x == 0 ? 2.0 : 1.0) * (y == 0 ? 2.0 : 1.0) / 16.0;
			v.x += float(accum.values[c.y * RES + c.x]) * w;
			v.y += float(accum.values[RES * RES + c.y * RES + c.x]) * w;
		}
	}
	v /= 256.0;
	imageStore(out_caustics, ivec2(id), vec4(v, 0.0, 0.0));
}
#endif
