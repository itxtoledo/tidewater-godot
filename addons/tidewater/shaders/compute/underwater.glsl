#[compute]

#version 450

// Underwater post effect for the Godot port of Tidewater (post/Underwater.js and
// lighting/UnderwaterLighting.js, simplified).
//
// Runs after the transparent pass. For every pixel whose near-plane point is below the animated
// water surface, the view path through the water is attenuated (absorption + scattering) and
// filled with the in-scattered light of the water body, which itself dims with depth. Pixels near
// the waterline get a thin meniscus. The water surface seen from below (Snell's window, total
// internal reflection) is drawn by the water shader itself.

layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;

layout(set = 0, binding = 0, std140) uniform Params {
	mat4 inv_projection; // inverse of the (corrected) view projection
	mat4 camera_to_world;
	vec4 absorption; // rgb (1/m), enabled
	vec4 scattering; // rgb (1/m), sea level
	vec4 sun_dir; // key light direction xyz, waterline thickness (m)
	vec4 sun_color; // key light irradiance rgb, fog distance scale
	vec4 sky_irradiance; // sky irradiance / PI rgb, camera water height
	vec4 cascades; // tile sizes (m)
	vec4 state; // screen width, height, amplitude, debug
} params;

layout(set = 0, binding = 1, rgba16f) uniform restrict image2D color_image;
layout(set = 0, binding = 2) uniform sampler2D depth_tex;
layout(set = 0, binding = 3) uniform sampler2DArray displacement_tex;

const float PI = 3.14159265358979;

vec3 displacement_at(vec2 xz) {
	vec3 d = vec3(0.0);
	for (int c = 0; c < 4; c++) {
		float size = params.cascades[c];
		d += textureLod(displacement_tex, vec3(xz / size, float(c)), 2.0).xyz;
	}
	return d * params.state.z;
}

// height of the water surface above the world position xz (solving the horizontal displacement)
float water_height_at(vec2 xz) {
	vec2 x0 = xz;
	for (int i = 0; i < 4; i++) {
		vec3 d = displacement_at(x0);
		x0 = xz - d.xz;
	}
	return params.scattering.w + displacement_at(x0).y;
}

float hg(float c, float g) {
	float g2 = g * g;
	return (1.0 - g2) / (4.0 * PI * pow(max(1.0 + g2 - 2.0 * g * c, 1e-4), 1.5));
}

void main() {
	ivec2 px = ivec2(gl_GlobalInvocationID.xy);
	ivec2 size = ivec2(params.state.xy);
	if (px.x >= size.x || px.y >= size.y) {
		return;
	}
	vec2 uv = (vec2(px) + 0.5) / vec2(size);
	float depth = texelFetch(depth_tex, px, 0).r;
	// the view projection given to compositor effects is Godot's corrected one (y flipped,
	// reverse Z in [0, 1], 1 = near)
	vec4 ndc = vec4(uv * 2.0 - 1.0, depth, 1.0);
	vec4 vpos = params.inv_projection * ndc;
	vec3 view_pos = vpos.xyz / vpos.w;
	vec4 near_h = params.inv_projection * vec4(ndc.xy, 1.0, 1.0);
	vec3 near_view = near_h.xyz / near_h.w;

	vec3 world = (params.camera_to_world * vec4(view_pos, 1.0)).xyz;
	vec3 cam = params.camera_to_world[3].xyz;
	vec3 near_world = (params.camera_to_world * vec4(near_view, 1.0)).xyz;
	vec3 ray = normalize(world - cam);
	float dist = depth <= 0.0 ? 1e5 : length(view_pos);

	if (params.state.w > 1.5) {
		// debug: raw depth, distance
		imageStore(color_image, px, vec4(depth * 50.0, length(view_pos) / 100.0, fract(-view_pos.z / 10.0), 1.0));
		return;
	}
	if (params.state.w > 0.5) {
		// debug: reconstructed world position
		imageStore(color_image, px, vec4(fract(world * 0.1), 1.0));
		return;
	}

	float h_near = water_height_at(near_world.xz);
	float under = h_near - near_world.y;
	vec4 col = imageLoad(color_image, px);
	float line_w = params.sun_dir.w;
	if (under < -line_w) {
		return;
	}

	if (under > 0.0) {
		vec3 sigma_a = params.absorption.rgb;
		vec3 sigma_s = params.scattering.rgb;
		vec3 sigma_t = sigma_a + sigma_s;
		dist *= params.sun_color.w;
		// depth of the path below the surface (camera end and far end)
		float z_cam = max(params.sky_irradiance.w - cam.y, 0.0);
		float z_far = max(params.scattering.w - (cam.y + ray.y * min(dist, 200.0)), 0.0);
		float z_mid = (z_cam + z_far) * 0.5;
		vec3 l = params.sun_dir.xyz;
		// sunlight refracted into the water travels down along a steeper direction
		vec3 lr = refract(-l, vec3(0.0, 1.0, 0.0), 1.0 / 1.333);
		float down = max(-lr.y, 0.2);
		vec3 sun_at = params.sun_color.rgb * exp(-sigma_t * z_mid / down);
		vec3 sky_at = params.sky_irradiance.rgb * PI * exp(-sigma_t * z_mid);
		float phase = mix(hg(dot(ray, -lr), 0.75), 1.0 / (4.0 * PI), 0.4);
		vec3 inscatter = sigma_s / max(sigma_t, vec3(1e-5)) * (sun_at * phase + sky_at / (4.0 * PI) * 1.5);
		vec3 T = exp(-sigma_t * dist);
		col.rgb = col.rgb * T + inscatter * (1.0 - T);
	}
	// meniscus: a thin dark, slightly blue line where the water crosses the lens
	float meniscus = 1.0 - smoothstep(0.0, line_w, abs(under));
	col.rgb = mix(col.rgb, col.rgb * vec3(0.35, 0.45, 0.5), meniscus * 0.8);
	imageStore(color_image, px, col);
}
