// Tidewater sky: physically based atmosphere (Hillaire LUTs), sun disk, moon, stars and
// volumetric clouds. Used by TidewaterSky as the Environment's sky material. Every input is a
// Tidewater global uniform (tw_*), written by TidewaterSky each frame.
//
// The radiance pass (reflections and ambient light of every PBR material) leaves the sun disk out
// (its light comes from the DirectionalLight3D) and keeps the stars faint.
shader_type sky;
render_mode use_debanding;

#include "res://addons/tidewater/shaders/include/tidewater_sky.gdshaderinc"

// Bumped by TidewaterSky when the sky changed, so the radiance map is rebuilt.
uniform float revision = 0.0;
// Overall brightness multiplier (keep 1 for physically consistent lighting).
uniform float intensity = 1.0;
// Colour of the "ground" below the horizon (seen only without an ocean), as a fraction of the
// horizon radiance.
uniform float ground_darkening = 0.35;

void sky() {
	vec3 dir = normalize(EYEDIR);
	vec3 L;
	if (AT_CUBEMAP_PASS) {
		L = tw_sky_reflection_radiance(dir);
	} else {
		L = tw_sky_view_radiance(dir);
	}
	// below the horizon: fade toward a dim ground / sea colour lit by the sky
	if (dir.y < 0.0) {
		vec3 ground = tw_horizon_color * ground_darkening + tw_sky_irradiance * 0.05;
		L = mix(L, ground, smoothstep(0.0, -0.08, dir.y));
	}
	COLOR = L * intensity + revision * 0.0;
}
