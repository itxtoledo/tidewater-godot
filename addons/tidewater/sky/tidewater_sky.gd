@tool
@icon("res://addons/tidewater/icons/sky.svg")
class_name TidewaterSky
extends Node
## Physically based sky: atmosphere, sun, moon, stars, volumetric clouds and the lighting that
## goes with them (port of Tidewater's sky).
##
## The atmosphere follows Hillaire 2020: transmittance, multiple scattering and sky-view lookup
## tables are computed with compute shaders whenever the sun or the viewer's height changes. The
## sun position comes from the time of day, latitude and declination; below the horizon the moon
## becomes the key light and the stars come out. Volumetric cumulus clouds are rendered into a
## panorama used by the sky, the water reflections and the ambient light, plus a cloud shadow map.
## [br][br]
## The node drives:
## [br]- a [DirectionalLight3D] (direction, colour and energy of the sun or moon),
## [br]- a [WorldEnvironment] (sky material, ambient light, tonemapping, aerial perspective fog),
## [br]- the [code]tw_*[/code] global shader uniforms read by the water and your own materials.
## [br][br]
## Assign your own [member sun_light] and [member world_environment], or leave them empty and the
## node creates internal ones.
## [br][br]
## [tip]Sky radiance is in "scene units" where the sun's illuminance is [member sun_illuminance]
## (11). The default ACES exposure of 0.55 matches Tidewater's look; keep tonemapping enabled.[/tip]

## Emitted when the irradiance readback refreshed the light colours (about 4 times per second).
signal lighting_updated

const SkyRenderer := preload("res://addons/tidewater/sky/sky_renderer.gd")
const TidewaterGlobals := preload("res://addons/tidewater/core/tidewater_globals.gd")
const SKY_SHADER := preload("res://addons/tidewater/shaders/sky.gdshader")
const RG := 6360.0
const LOG_STEP := 0.0198026 # log(1.02)

static var _instances: Array[TidewaterSky] = []

@export_group("Time of Day")
## Local solar time in hours (12 = noon).
@export_range(0.0, 24.0, 0.01, "suffix:h") var time_of_day := 15.0:
	set(v):
		time_of_day = fposmod(v, 24.0)
## Hours of simulated time per real second (0 stops the clock). 0.05 gives an 8 minute day.
@export_range(0.0, 2.0, 0.001, "or_greater") var day_speed := 0.0
## Let the clock run in the editor too (it changes [member time_of_day] in the saved scene).
@export var animate_in_editor := false
## Latitude of the place (degrees, north positive).
@export_range(-90.0, 90.0, 0.1, "suffix:°") var latitude := 24.0
## Solar declination (degrees): -23.4 at the December solstice, +23.4 at the June solstice.
@export_range(-23.44, 23.44, 0.01, "suffix:°") var declination := 6.0
## Rotates the sun path around the vertical axis (degrees). 0: the sun rises in +X (east).
@export_range(-180.0, 180.0, 0.1, "suffix:°") var north_offset := 0.0

@export_group("Lighting")
## The light driven by the sky. Empty: an internal DirectionalLight3D is created.
@export var sun_light: DirectionalLight3D
## The environment driven by the sky. Empty: an internal WorldEnvironment is created.
@export var world_environment: WorldEnvironment
## Configure tonemapping, ambient light and fog of the environment (turn off to keep yours).
@export var manage_environment := true
## Tonemapper exposure (with ACES).
@export_range(0.05, 4.0, 0.01) var exposure := 0.55
## Aerial perspective: distance (m) over which the scene fades toward the sky colour.
@export_range(0.0, 200000.0, 10.0, "suffix:m") var haze_distance := 30000.0
## Cast shadows from the key light.
@export var shadows := true

@export_group("Atmosphere")
## Sun irradiance above the atmosphere in scene units.
@export_range(0.1, 100.0, 0.1) var sun_illuminance := 11.0
## Brightness of the visible sun disk.
@export_range(0.0, 4.0, 0.01) var sun_disk_intensity := 1.0
## Air (Rayleigh) density multiplier: bluer sky, redder sunsets.
@export_range(0.0, 4.0, 0.01) var rayleigh_scale := 1.0
## Aerosol (Mie) density multiplier: haze around the sun.
@export_range(0.0, 10.0, 0.01) var mie_scale := 1.0
## Mie phase anisotropy.
@export_range(0.0, 0.99, 0.01) var mie_anisotropy := 0.8
## Ozone density multiplier (deep blue twilight).
@export_range(0.0, 4.0, 0.01) var ozone_scale := 1.0
## Average albedo of the planet below (bounce light in the atmosphere).
@export var ground_albedo := Color(0.06, 0.08, 0.1)

@export_group("Night")
## Show the moon and use it as the key light at night.
@export var moon := true
## Brightness of the stars.
@export_range(0.0, 4.0, 0.01) var stars_intensity := 1.0
## Minimum ambient light at night (keeps the scene readable).
@export_range(0.0, 0.1, 0.001) var night_ambient := 0.012
## Extra exposure at night, in stops, like the eye adapting to the dark (0 = Tidewater's look,
## a very dark night). Applied with [member exposure] when [member manage_environment] is on.
@export_range(0.0, 6.0, 0.1, "suffix:EV") var night_exposure_boost := 2.5

@export_group("Clouds", "clouds_")
## Volumetric clouds.
@export_custom(PROPERTY_HINT_GROUP_ENABLE, "") var clouds_enabled := true
## Fraction of the sky covered by cumulus.
@export_range(0.0, 1.0, 0.01) var clouds_coverage := 0.45
## Extinction of the densest cloud (1/m): higher is darker, more defined.
@export_range(0.005, 0.3, 0.001) var clouds_density := 0.07
## Cloud base altitude (m).
@export_range(100.0, 5000.0, 10.0, "suffix:m") var clouds_bottom := 750.0
## Highest cloud tops (m).
@export_range(500.0, 12000.0, 10.0, "suffix:m") var clouds_top := 2400.0
## Thin cirrus veil high above.
@export_range(0.0, 1.0, 0.01) var clouds_cirrus := 0.5
## Wind speed at cloud height (m/s).
@export_range(0.0, 60.0, 0.1, "suffix:m/s") var clouds_wind_speed := 10.0
## Wind direction (degrees from +X toward +Z). Ignored when [member clouds_follow_ocean_wind].
@export_range(-180.0, 180.0, 0.1, "suffix:°") var clouds_wind_direction := 25.0
## Use the [TidewaterOcean] wind direction.
@export var clouds_follow_ocean_wind := true
## Cloud shadows on the water and on materials using the Tidewater include.
@export var clouds_shadows := true
## Darkness of the cloud shadows.
@export_range(0.0, 1.0, 0.01) var clouds_shadow_strength := 0.85
## Size of the cloud shadow window around the camera (m).
@export_range(1000.0, 40000.0, 100.0, "suffix:m") var clouds_shadow_size := 8000.0
## Panorama resolution: 0 low (1024 x 256), 1 medium (1536 x 384), 2 high (2048 x 512).
@export_enum("Low", "Medium", "High") var clouds_quality := 1:
	set(v):
		clouds_quality = v
		if _started:
			restart.call_deferred()
## Frames over which the cloud panorama is refreshed (interleaved rows).
@export_range(1, 16) var clouds_refresh_frames := 4

## Camera used for the viewer height and the cloud shadow window. Empty: the current camera.
@export var camera: Camera3D

## Restarts the GPU resources.
@export_tool_button("Restart Sky", "Reload") var restart_action := restart

var _gpu: SkyRenderer
var _started := false
var _internal_light: DirectionalLight3D
var _internal_env: WorldEnvironment
var _sky_material: ShaderMaterial
var _last_atmo := PackedByteArray()
var _rebuild_static := true
var _irr_timer := 0.0
var _cloud_phase := 0
var _cloud_frame := 0
var _cloud_offset := Vector2.ZERO
var _cirrus_offset := Vector2.ZERO
var _time := 0.0
var _revision := 0.0
var _last_sky_dir := Vector3.ZERO
var _sky_refresh_timer := 0.0

var _sun_dir := Vector3(0.3, 0.6, -0.7).normalized()
var _key_dir := Vector3(0.3, 0.6, -0.7).normalized()
var _moon_dir := Vector3(-0.3, 0.5, 0.7).normalized()
var _night := 0.0
var _sun_color := Vector3(8, 7.6, 7)
var _sky_irradiance := Vector3(0.6, 0.75, 1.0)
var _horizon := Vector3(1.2, 1.4, 1.6)
var _sun_t := Vector3.ONE
var _sun_t_clouds := Vector3.ONE


# ------------------------------------------------------------------------------- public API

## The first sky in the scene tree, or [code]null[/code].
static func get_active() -> TidewaterSky:
	for s in _instances:
		if is_instance_valid(s) and s.is_inside_tree():
			return s
	return null


## Direction toward the real sun (may be below the horizon).
func get_sun_direction() -> Vector3:
	return _sun_dir


## Direction toward the key light: the sun by day, the moon at night.
func get_key_light_direction() -> Vector3:
	return _key_dir


## Direction toward the moon.
func get_moon_direction() -> Vector3:
	return _moon_dir


## Irradiance of the key light at sea level (scene units, linear RGB as a Vector3).
func get_key_light_irradiance() -> Vector3:
	return _sun_color


## Sky irradiance divided by PI (the ambient radiance of a horizontal surface).
func get_sky_irradiance() -> Vector3:
	return _sky_irradiance


## 0 by day, 1 at night (smooth through dusk).
func get_night_factor() -> float:
	return _night


## [code]true[/code] when the moon is the key light.
## The tonemapper exposure in use: [member exposure], raised at night by
## [member night_exposure_boost].
func get_effective_exposure() -> float:
	return exposure * pow(2.0, night_exposure_boost * _night)


func is_night() -> bool:
	return _sun_dir.y <= -0.07


## Sun direction for a time of day (hours), latitude and declination (degrees). +X east,
## -Z north, +Y up.
static func sun_direction_from_time(hours: float, latitude_deg := 24.0, declination_deg := 6.0) -> Vector3:
	var phi := deg_to_rad(latitude_deg)
	var dec := deg_to_rad(declination_deg)
	var h := deg_to_rad((hours - 12.0) * 15.0)
	var east := -cos(dec) * sin(h)
	var north := cos(phi) * sin(dec) - sin(phi) * cos(dec) * cos(h)
	var up := sin(phi) * sin(dec) + cos(phi) * cos(dec) * cos(h)
	return Vector3(east, up, -north).normalized()


## Recreates the GPU resources.
func restart() -> void:
	_stop()
	_start()


# ------------------------------------------------------------------------------- lifecycle

func _enter_tree() -> void:
	_instances.append(self)
	_start()


func _exit_tree() -> void:
	_instances.erase(self)
	_stop()


func _start() -> void:
	if _started:
		return
	TidewaterGlobals.ensure_registered()
	if not preload("res://addons/tidewater/core/tidewater_rd.gd").is_supported():
		push_warning("TidewaterSky: compute shaders are unavailable (Compatibility renderer or headless); the sky is disabled.")
		return
	_started = true
	_gpu = SkyRenderer.new()
	var sizes := [Vector2i(1024, 256), Vector2i(1536, 384), Vector2i(2048, 512)]
	_gpu.setup(sizes[clampi(clouds_quality, 0, 2)], 256)
	_rebuild_static = true
	_cloud_frame = 0
	_last_atmo = PackedByteArray()
	_irr_timer = 0.0
	_sky_material = ShaderMaterial.new()
	_sky_material.shader = SKY_SHADER
	_ensure_nodes()
	TidewaterGlobals.set_value(&"tw_transmittance_lut", _gpu.transmittance)
	TidewaterGlobals.set_value(&"tw_sky_view_lut", _gpu.sky_view)
	TidewaterGlobals.set_value(&"tw_clouds_panorama", _gpu.clouds_panorama)
	TidewaterGlobals.set_value(&"tw_cloud_shadow", _gpu.cloud_shadow)


func _stop() -> void:
	if not _started:
		return
	_started = false
	for g in [&"tw_transmittance_lut", &"tw_sky_view_lut", &"tw_clouds_panorama", &"tw_cloud_shadow"]:
		TidewaterGlobals.set_value(g, null)
	TidewaterGlobals.set_value(&"tw_cloud_shadow_params", Vector4(0, 0, 0.0001, 0))
	var sky_state: Vector4 = TidewaterGlobals.GLOBALS[&"tw_sky_state"][2]
	TidewaterGlobals.set_value(&"tw_sky_state", sky_state)
	if _gpu:
		_gpu.release()
		_gpu = null
	if _internal_light:
		_internal_light.queue_free()
		_internal_light = null
	if _internal_env:
		_internal_env.queue_free()
		_internal_env = null


func _ensure_nodes() -> void:
	if sun_light == null and _internal_light == null:
		_internal_light = DirectionalLight3D.new()
		_internal_light.name = "SkyLight"
		add_child(_internal_light, false, Node.INTERNAL_MODE_FRONT)
	if world_environment == null and _internal_env == null:
		_internal_env = WorldEnvironment.new()
		_internal_env.name = "SkyEnvironment"
		_internal_env.environment = Environment.new()
		add_child(_internal_env, false, Node.INTERNAL_MODE_FRONT)
	var env := _get_environment()
	if env == null:
		return
	if env.sky == null:
		env.sky = Sky.new()
	env.sky.sky_material = _sky_material
	env.sky.process_mode = Sky.PROCESS_MODE_INCREMENTAL
	env.sky.radiance_size = Sky.RADIANCE_SIZE_256
	env.background_mode = Environment.BG_SKY
	if manage_environment:
		env.ambient_light_source = Environment.AMBIENT_SOURCE_SKY
		env.reflected_light_source = Environment.REFLECTION_SOURCE_SKY
		env.ambient_light_sky_contribution = 1.0
		env.tonemap_mode = Environment.TONE_MAPPER_ACES
		env.tonemap_exposure = exposure


func _get_light() -> DirectionalLight3D:
	return sun_light if sun_light else _internal_light


func _get_environment() -> Environment:
	var we := world_environment if world_environment else _internal_env
	return we.environment if we else null


func _get_camera() -> Camera3D:
	if camera and camera.is_inside_tree():
		return camera
	if Engine.is_editor_hint():
		var ei := Engine.get_singleton(&"EditorInterface")
		if ei:
			var vp: SubViewport = ei.get_editor_viewport_3d(0)
			if vp:
				return vp.get_camera_3d()
		return null
	var vp := get_viewport()
	return vp.get_camera_3d() if vp else null


# ------------------------------------------------------------------------------- per frame

func _process(delta: float) -> void:
	if not _started or _gpu == null:
		return
	_time += delta
	if day_speed > 0.0 and (animate_in_editor or not Engine.is_editor_hint()):
		time_of_day += day_speed * delta
	_ensure_nodes()
	_update_sun()
	var cam := _get_camera()
	var cam_pos := cam.global_position if cam else Vector3(0, 2, 0)

	# --- atmosphere parameters: viewer height quantized (2 m near the sea, 2 % higher up) so the
	# sky view LUT is rebuilt only when something changes, not every frame the camera bobs
	var y := maxf(0.5, cam_pos.y + 0.5)
	var yq := roundf(y / 2.0) * 2.0 if y < 100.0 else exp(roundf(log(y) / LOG_STEP) * LOG_STEP)
	var view_h := RG + maxf(0.001, yq / 1000.0)
	var atmo := PackedFloat32Array([
		rayleigh_scale, mie_scale, mie_anisotropy, ozone_scale,
		ground_albedo.r, ground_albedo.g, ground_albedo.b, view_h,
		sun_illuminance, sun_illuminance, sun_illuminance, 0.0,
		_sun_dir.x, _sun_dir.y, _sun_dir.z, 0.0,
	]).to_byte_array()
	var rebuild_view := atmo != _last_atmo
	_last_atmo = atmo
	_irr_timer -= delta
	var request_irr := _irr_timer <= 0.0 or rebuild_view and _irr_timer < 0.2
	if request_irr:
		_irr_timer = 0.25

	# --- clouds
	var wind_dir := Vector2.from_angle(deg_to_rad(clouds_wind_direction))
	if clouds_follow_ocean_wind:
		var ocean := TidewaterOcean.get_active()
		if ocean and ocean.spectrum:
			wind_dir = ocean.spectrum.get_wind_vector()
	_cloud_offset += wind_dir * clouds_wind_speed * delta
	_cirrus_offset += wind_dir * clouds_wind_speed * 2.5 * delta
	# keep the offsets small (the weather map tiles every 32768 m)
	_cloud_offset = Vector2(fposmod(_cloud_offset.x, 32768.0), fposmod(_cloud_offset.y, 32768.0))
	_cirrus_offset = Vector2(fposmod(_cirrus_offset.x, 65536.0), fposmod(_cirrus_offset.y, 65536.0))
	var interleave := clampi(clouds_refresh_frames, 1, 16)
	_cloud_phase = (_cloud_phase + 1) % interleave
	if _cloud_phase == 0:
		_cloud_frame += 1
	var coverage := clouds_coverage if clouds_enabled else 0.0
	var light_cloud := _key_light_at_clouds()
	var shadow_center := Vector2(snappedf(cam_pos.x, 32.0), snappedf(cam_pos.z, 32.0))
	var clouds := PackedFloat32Array([
		clouds_bottom, maxf(clouds_top, clouds_bottom + 100.0), coverage, clouds_density,
		_cloud_offset.x, _cloud_offset.y, _cirrus_offset.x, _cirrus_offset.y,
		cam_pos.x, cam_pos.y, cam_pos.z, _time,
		_key_dir.x, _key_dir.y, _key_dir.z, _night,
		light_cloud.x, light_cloud.y, light_cloud.z, clouds_shadow_strength,
		_sky_irradiance.x, _sky_irradiance.y, _sky_irradiance.z, clouds_cirrus if clouds_enabled else 0.0,
		_horizon.x, _horizon.y, _horizon.z, maxf(haze_distance, 1.0),
		_gpu.pano_size.x, _gpu.pano_size.y, interleave, _cloud_phase,
		shadow_center.x, shadow_center.y, clouds_shadow_size, _gpu.shadow_res,
		wind_dir.x, wind_dir.y, float(_cloud_frame % 4096), 1.0 if _cloud_frame < interleave * 2 else 0.3,
	]).to_byte_array()
	var do_shadow := clouds_enabled and clouds_shadows
	_gpu.update(atmo, _rebuild_static, rebuild_view, request_irr, clouds, _cloud_phase, interleave,
			clouds_enabled, do_shadow)
	_rebuild_static = false

	var irr := _gpu.take_irradiance()
	if irr.size() == 4:
		_apply_irradiance(irr)

	# --- globals
	TidewaterGlobals.set_value(&"tw_sun_direction", _key_dir)
	TidewaterGlobals.set_value(&"tw_true_sun_direction", _sun_dir)
	TidewaterGlobals.set_value(&"tw_moon_direction", _moon_dir)
	TidewaterGlobals.set_value(&"tw_sun_color", _sun_color)
	TidewaterGlobals.set_value(&"tw_sky_irradiance", _sky_irradiance)
	TidewaterGlobals.set_value(&"tw_horizon_color", _horizon)
	TidewaterGlobals.set_value(&"tw_atmosphere", Vector4(view_h, sun_illuminance, mie_anisotropy, sun_disk_intensity))
	TidewaterGlobals.set_value(&"tw_sky_state", Vector4(_night, _night * stars_intensity, coverage, _time))
	TidewaterGlobals.set_value(&"tw_cloud_shadow_params", Vector4(
			shadow_center.x - clouds_shadow_size * 0.5, shadow_center.y - clouds_shadow_size * 0.5,
			1.0 / clouds_shadow_size, 1.0 if do_shadow else 0.0))

	_update_light()
	_update_environment(delta)


func _update_sun() -> void:
	var dir := sun_direction_from_time(time_of_day, latitude, declination)
	dir = dir.rotated(Vector3.UP, deg_to_rad(north_offset))
	_sun_dir = dir
	_night = smoothstep(0.02, 0.18, -dir.y)
	_moon_dir = Vector3(-dir.x, absf(dir.y) * 0.8 + 0.25, -dir.z).normalized()
	# key light: the sun until it is well below the horizon, then the moon
	_key_dir = dir if (dir.y > -0.07 or not moon) else _moon_dir


func _apply_irradiance(irr: Array[Vector3]) -> void:
	_sun_t = irr[1]
	_sun_t_clouds = irr[3]
	var horizon_fade := smoothstep(-0.03, 0.02, _sun_dir.y)
	if _sun_dir.y > -0.07 or not moon:
		_sun_color = _sun_t * sun_illuminance * horizon_fade
	else:
		_sun_color = Vector3(0.6, 0.7, 1.0) * 0.12 * _night
	var night_amb := night_ambient * _night
	_sky_irradiance = irr[0] + Vector3(0.6, 0.7, 1.0) * night_amb
	_horizon = irr[2]
	lighting_updated.emit()


func _key_light_at_clouds() -> Vector3:
	if _sun_dir.y > -0.07 or not moon:
		var fade := smoothstep(-0.05, 0.02, _sun_dir.y)
		return _sun_t_clouds * sun_illuminance * fade
	return Vector3(0.6, 0.7, 1.0) * 0.12 * _night


func _update_light() -> void:
	var light := _get_light()
	if light == null:
		return
	var d := _key_dir
	var up := Vector3.UP if absf(d.y) < 0.999 else Vector3.FORWARD
	# a DirectionalLight3D shines along its -Z axis
	light.global_basis = Basis.looking_at(-d, up)
	var m := maxf(maxf(_sun_color.x, _sun_color.y), maxf(_sun_color.z, 1e-6))
	var lin := Color(_sun_color.x / m, _sun_color.y / m, _sun_color.z / m)
	light.light_color = lin.linear_to_srgb()
	# Godot multiplies the light colour by PI in the BRDF; Tidewater's sun colour is an irradiance
	light.light_energy = m / PI
	light.shadow_enabled = shadows
	light.visible = m > 1e-4


func _update_environment(delta: float) -> void:
	var env := _get_environment()
	if env == null:
		return
	if manage_environment:
		env.tonemap_mode = Environment.TONE_MAPPER_ACES
		env.tonemap_exposure = get_effective_exposure()
		var fog := haze_distance > 0.0
		env.fog_enabled = fog
		if fog:
			env.fog_mode = Environment.FOG_MODE_EXPONENTIAL
			env.fog_density = 1.0 / haze_distance
			env.fog_aerial_perspective = 1.0
			env.fog_sky_affect = 0.0
			var h := _horizon
			var hm := maxf(maxf(h.x, h.y), maxf(h.z, 1e-6))
			env.fog_light_color = Color(h.x / hm, h.y / hm, h.z / hm).linear_to_srgb()
			env.fog_light_energy = hm
			env.fog_sun_scatter = 0.0
	# refresh the radiance map (ambient + reflections) when the sky changed enough
	_sky_refresh_timer -= delta
	var moved := _last_sky_dir.dot(_sun_dir) < cos(deg_to_rad(0.25))
	if moved or (_sky_refresh_timer <= 0.0 and clouds_enabled):
		_sky_refresh_timer = 1.0
		_last_sky_dir = _sun_dir
		_revision += 1.0
		_sky_material.set_shader_parameter(&"revision", fmod(_revision, 1000.0))


func _get_configuration_warnings() -> PackedStringArray:
	var w := PackedStringArray()
	if not preload("res://addons/tidewater/core/tidewater_rd.gd").is_supported():
		w.append("Compute shaders are unavailable: switch the project to the Forward+ or Mobile renderer.")
	return w
