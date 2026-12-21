@tool
extends RefCounted
## Global shader uniforms shared by every Tidewater shader (and by your own materials).
##
## Tidewater's WebGPU original kept one "frame" uniform block bound to every shader. In Godot the
## same role is played by [i]global shader uniforms[/i]: [TidewaterOcean] and [TidewaterSky]
## write them every frame, and any spatial, sky or canvas shader can read them with
## [code]global uniform vec3 tw_sun_direction;[/code].
## [br][br]
## The plugin registers them in the project settings when it is enabled. They are also added at
## runtime by [method ensure_registered] (for projects that use the nodes without enabling the
## plugin, e.g. exported games), before any Tidewater material is created.

const PS_PREFIX := "shader_globals/"

## name -> [RenderingServer.GlobalShaderParameterType, project setting type name, default value]
const GLOBALS := {
	# key light (the sun, or the moon at night) and its irradiance in scene units
	&"tw_sun_direction": [RenderingServer.GLOBAL_VAR_TYPE_VEC3, "vec3", Vector3(0.3, 0.6, -0.7)],
	&"tw_sun_color": [RenderingServer.GLOBAL_VAR_TYPE_VEC3, "vec3", Vector3(8.0, 7.6, 7.0)],
	# the real sun (may be below the horizon: the sky is always scattered sunlight)
	&"tw_true_sun_direction": [RenderingServer.GLOBAL_VAR_TYPE_VEC3, "vec3", Vector3(0.3, 0.6, -0.7)],
	&"tw_moon_direction": [RenderingServer.GLOBAL_VAR_TYPE_VEC3, "vec3", Vector3(-0.3, 0.5, 0.8)],
	# sky irradiance / PI (a radiance) and the average horizon radiance
	&"tw_sky_irradiance": [RenderingServer.GLOBAL_VAR_TYPE_VEC3, "vec3", Vector3(0.6, 0.75, 1.0)],
	&"tw_horizon_color": [RenderingServer.GLOBAL_VAR_TYPE_VEC3, "vec3", Vector3(1.2, 1.4, 1.6)],
	# x: view height (km, from the planet centre), y: sun illuminance, z: mie g, w: sun disk intensity
	&"tw_atmosphere": [RenderingServer.GLOBAL_VAR_TYPE_VEC4, "vec4", Vector4(6360.002, 11.0, 0.8, 1.0)],
	# x: night factor (0 day .. 1 night), y: star intensity, z: cloud coverage, w: time (s)
	&"tw_sky_state": [RenderingServer.GLOBAL_VAR_TYPE_VEC4, "vec4", Vector4(0.0, 0.0, 0.0, 0.0)],
	&"tw_transmittance_lut": [RenderingServer.GLOBAL_VAR_TYPE_SAMPLER2D, "sampler2D", ""],
	&"tw_sky_view_lut": [RenderingServer.GLOBAL_VAR_TYPE_SAMPLER2D, "sampler2D", ""],
	# clouds: rgb in-scattered radiance, a transmittance (equirectangular, upper hemisphere)
	&"tw_clouds_panorama": [RenderingServer.GLOBAL_VAR_TYPE_SAMPLER2D, "sampler2D", ""],
	# cloud shadow transmittance around the camera; params: x0, z0, 1 / size, enabled
	&"tw_cloud_shadow": [RenderingServer.GLOBAL_VAR_TYPE_SAMPLER2D, "sampler2D", ""],
	&"tw_cloud_shadow_params": [RenderingServer.GLOBAL_VAR_TYPE_VEC4, "vec4", Vector4(0.0, 0.0, 0.0001, 0.0)],
	# ocean
	&"tw_sea_level": [RenderingServer.GLOBAL_VAR_TYPE_FLOAT, "float", 0.0],
	# x, y: wind direction (unit, world xz), z: wind speed (m/s), w: ocean time (s)
	&"tw_wind": [RenderingServer.GLOBAL_VAR_TYPE_VEC4, "vec4", Vector4(0.9, 0.42, 7.0, 0.0)],
	&"tw_water_absorption": [RenderingServer.GLOBAL_VAR_TYPE_VEC3, "vec3", Vector3(0.42, 0.075, 0.035)],
	&"tw_water_scattering": [RenderingServer.GLOBAL_VAR_TYPE_VEC3, "vec3", Vector3(0.012, 0.018, 0.024)],
	&"tw_ocean_displacement": [RenderingServer.GLOBAL_VAR_TYPE_SAMPLER2DARRAY, "sampler2DArray", ""],
	&"tw_ocean_derivatives": [RenderingServer.GLOBAL_VAR_TYPE_SAMPLER2DARRAY, "sampler2DArray", ""],
	# tile size (m) of each of the 4 FFT cascades
	&"tw_ocean_cascades": [RenderingServer.GLOBAL_VAR_TYPE_VEC4, "vec4", Vector4(733.0, 157.0, 33.3, 7.1)],
	# x: amplitude, y: water height at the camera, z: ocean enabled (0/1), w: caustics strength
	&"tw_ocean_state": [RenderingServer.GLOBAL_VAR_TYPE_VEC4, "vec4", Vector4(1.0, 0.0, 0.0, 1.0)],
	&"tw_caustics": [RenderingServer.GLOBAL_VAR_TYPE_SAMPLER2D, "sampler2D", ""],
	# x: tile size (m), y: shallow focal depth (m), z: deep focal depth (m), w: unused
	&"tw_caustics_params": [RenderingServer.GLOBAL_VAR_TYPE_VEC4, "vec4", Vector4(33.3, 2.5, 9.0, 0.0)],
	# boat wake simulation window: texture (h, dh/dx, dh/dz, foam) and x0, z0, 1 / size, enabled
	&"tw_wake": [RenderingServer.GLOBAL_VAR_TYPE_SAMPLER2D, "sampler2D", ""],
	&"tw_wake_params": [RenderingServer.GLOBAL_VAR_TYPE_VEC4, "vec4", Vector4(0.0, 0.0, 0.01, 0.0)],
}


static var _registered := false


## Adds the globals that the project settings do not define to the [RenderingServer]
## (runtime registration, once per run). Globals saved in [code]project.godot[/code] are
## created by the engine at startup and are left alone.
static func ensure_registered() -> void:
	if _registered:
		return
	_registered = true
	for name: StringName in GLOBALS:
		if ProjectSettings.has_setting(PS_PREFIX + String(name)):
			continue
		var g: Array = GLOBALS[name]
		var value: Variant = g[2]
		if value is String:
			value = null
		RenderingServer.global_shader_parameter_add(name, g[0], value)


## Writes every global into the project settings ([code]shader_globals/*[/code]). Used by the
## editor plugin. Returns [code]true[/code] if something was added.
static func register_project_settings() -> bool:
	var changed := false
	for name: StringName in GLOBALS:
		var key := PS_PREFIX + String(name)
		if ProjectSettings.has_setting(key):
			continue
		var g: Array = GLOBALS[name]
		ProjectSettings.set_setting(key, {"type": g[1], "value": g[2]})
		changed = true
	return changed


## Removes the Tidewater globals from the project settings.
static func unregister_project_settings() -> void:
	for name: StringName in GLOBALS:
		var key := PS_PREFIX + String(name)
		if ProjectSettings.has_setting(key):
			ProjectSettings.set_setting(key, null)


static func set_value(name: StringName, value: Variant) -> void:
	RenderingServer.global_shader_parameter_set(name, value)
