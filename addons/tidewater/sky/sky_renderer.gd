@tool
extends RefCounted
## GPU side of [TidewaterSky]: atmosphere LUTs, sky irradiance readback, cloud panorama and
## cloud shadow map.
##
## All [RenderingDevice] work runs on the render thread. Results are exposed as [Texture2DRD]
## resources that [TidewaterSky] publishes as global shader uniforms.

const TidewaterRD := preload("res://addons/tidewater/core/tidewater_rd.gd")
const ATMO := "atmosphere.glsl"
const CLOUDS := "clouds.glsl"

const T_W := 256
const T_H := 64
const MS_RES := 32
const SV_W := 192
const SV_H := 108
const NOISE_RES := 128
const WEATHER_RES := 512

var transmittance := Texture2DRD.new()
var sky_view := Texture2DRD.new()
var clouds_panorama := Texture2DRD.new()
var cloud_shadow := Texture2DRD.new()
var ready := false

## Latest irradiance readback: [sky irradiance / PI, sun transmittance (sea level),
## horizon radiance, sun transmittance (cloud layer)] as Vector3.
var irradiance: Array[Vector3] = []

var pano_size := Vector2i(1536, 384)
var shadow_res := 256

var _r: TidewaterRD
var _atmo_ubo: RID
var _cloud_ubo: RID
var _irr_buf: RID
var _trans_tex: RID
var _ms_tex: RID
var _sv_tex: RID
var _noise_tex: RID
var _weather_tex: RID
var _pano_tex: RID
var _shadow_tex: RID
var _sets := {}
var _irr_pending := false
var _mutex := Mutex.new()
var _alive := true


func setup(panorama_size: Vector2i, shadow_resolution: int) -> void:
	pano_size = panorama_size
	shadow_res = shadow_resolution
	RenderingServer.call_on_render_thread(_rt_setup)


func release() -> void:
	_alive = false
	ready = false
	RenderingServer.call_on_render_thread(_rt_free)


## Queues this frame's sky work. [param atmo] / [param clouds] are the packed parameter blocks.
func update(atmo: PackedByteArray, rebuild_static: bool, rebuild_view: bool, request_irradiance: bool,
		clouds: PackedByteArray, cloud_phase: int, cloud_interleave: int, do_clouds: bool, do_shadow: bool) -> void:
	if not _alive:
		return
	RenderingServer.call_on_render_thread(_rt_update.bind(atmo, rebuild_static, rebuild_view,
			request_irradiance, clouds, cloud_phase, cloud_interleave, do_clouds, do_shadow))


## Returns and clears the latest irradiance readback (empty if none arrived since last call).
func take_irradiance() -> Array[Vector3]:
	_mutex.lock()
	var r := irradiance
	irradiance = []
	_mutex.unlock()
	return r


# ---------------------------------------------------------------------------- render thread

func _rt_setup() -> void:
	_r = TidewaterRD.new()
	if _r.rd == null:
		return
	var U := TidewaterRD
	var f16 := RenderingDevice.DATA_FORMAT_R16G16B16A16_SFLOAT
	_atmo_ubo = _r.uniform_buffer(64)
	_cloud_ubo = _r.uniform_buffer(160)
	_irr_buf = _r.storage_buffer(64)
	_trans_tex = _r.texture(T_W, T_H, f16)
	_ms_tex = _r.texture(MS_RES, MS_RES, f16)
	_sv_tex = _r.texture(SV_W, SV_H, f16)
	_noise_tex = _r.texture_3d(NOISE_RES, NOISE_RES, NOISE_RES, RenderingDevice.DATA_FORMAT_R8G8B8A8_UNORM)
	_weather_tex = _r.texture(WEATHER_RES, WEATHER_RES, RenderingDevice.DATA_FORMAT_R8G8B8A8_UNORM)
	_pano_tex = _r.texture(pano_size.x, pano_size.y, f16)
	_shadow_tex = _r.texture(shadow_res, shadow_res, RenderingDevice.DATA_FORMAT_R16_SFLOAT)
	# clear the panorama to "no clouds" (transmittance 1) and the shadow to "lit"
	_r.rd.texture_clear(_pano_tex, Color(0, 0, 0, 1), 0, 1, 0, 1)
	_r.rd.texture_clear(_shadow_tex, Color(1, 1, 1, 1), 0, 1, 0, 1)

	var clamp_smp := _r.sampler(false, false)
	var repeat_smp := _r.sampler(false, true)

	_sets.transmittance = _r.uniform_set([U.u_ubo(0, _atmo_ubo), U.u_image(4, _trans_tex)], _r.shader(ATMO, &"transmittance"))
	_sets.multiscatter = _r.uniform_set([U.u_ubo(0, _atmo_ubo), U.u_texture(1, clamp_smp, _trans_tex), U.u_image(4, _ms_tex)], _r.shader(ATMO, &"multiscatter"))
	_sets.skyview = _r.uniform_set([U.u_ubo(0, _atmo_ubo), U.u_texture(1, clamp_smp, _trans_tex),
		U.u_texture(2, clamp_smp, _ms_tex), U.u_image(4, _sv_tex)], _r.shader(ATMO, &"skyview"))
	_sets.irradiance = _r.uniform_set([U.u_ubo(0, _atmo_ubo), U.u_texture(1, clamp_smp, _trans_tex),
		U.u_texture(2, clamp_smp, _sv_tex), U.u_storage(3, _irr_buf)], _r.shader(ATMO, &"irradiance"))

	_sets.noise = _r.uniform_set([U.u_image(0, _noise_tex)], _r.shader(CLOUDS, &"noise"))
	_sets.weather = _r.uniform_set([U.u_image(0, _weather_tex)], _r.shader(CLOUDS, &"weather"))
	_sets.panorama = _r.uniform_set([U.u_ubo(0, _cloud_ubo), U.u_texture(1, repeat_smp, _noise_tex),
		U.u_texture(2, repeat_smp, _weather_tex), U.u_image(3, _pano_tex)], _r.shader(CLOUDS, &"panorama"))
	_sets.shadow = _r.uniform_set([U.u_ubo(0, _cloud_ubo), U.u_texture(1, repeat_smp, _noise_tex),
		U.u_texture(2, repeat_smp, _weather_tex), U.u_image(3, _shadow_tex)], _r.shader(CLOUDS, &"shadow"))

	# static cloud noise
	_r.dispatch(_r.pipeline(CLOUDS, &"noise"), _sets.noise, Vector3i(NOISE_RES / 4, NOISE_RES / 4, NOISE_RES / 4))
	_r.dispatch(_r.pipeline(CLOUDS, &"weather"), _sets.weather, Vector3i(WEATHER_RES / 8, WEATHER_RES / 8, 1))
	_publish.call_deferred(_trans_tex, _sv_tex, _pano_tex, _shadow_tex)


func _publish(t: RID, sv: RID, pano: RID, shadow: RID) -> void:
	if not _alive:
		return
	transmittance.texture_rd_rid = t
	sky_view.texture_rd_rid = sv
	clouds_panorama.texture_rd_rid = pano
	cloud_shadow.texture_rd_rid = shadow
	ready = true


func _rt_update(atmo: PackedByteArray, rebuild_static: bool, rebuild_view: bool, request_irradiance: bool,
		clouds: PackedByteArray, cloud_phase: int, cloud_interleave: int, do_clouds: bool, do_shadow: bool) -> void:
	if _r == null or _r.rd == null or not _atmo_ubo.is_valid():
		return
	var rd := _r.rd
	rd.buffer_update(_atmo_ubo, 0, atmo.size(), atmo)
	if rebuild_static:
		_r.dispatch(_r.pipeline(ATMO, &"transmittance"), _sets.transmittance, Vector3i(T_W / 8, T_H / 8, 1))
		_r.dispatch(_r.pipeline(ATMO, &"multiscatter"), _sets.multiscatter, Vector3i(MS_RES / 8, MS_RES / 8, 1))
	if rebuild_static or rebuild_view:
		_r.dispatch(_r.pipeline(ATMO, &"skyview"), _sets.skyview, Vector3i(SV_W / 8, ceili(SV_H / 8.0), 1))
	if request_irradiance and not _irr_pending:
		_r.dispatch(_r.pipeline(ATMO, &"irradiance"), _sets.irradiance, Vector3i(1, 1, 1))
		_irr_pending = true
		rd.buffer_get_data_async(_irr_buf, _rt_on_irradiance, 0, 64)
	if do_clouds or do_shadow:
		rd.buffer_update(_cloud_ubo, 0, clouds.size(), clouds)
	if do_clouds:
		var rows := ceili(float(pano_size.y) / cloud_interleave)
		_r.dispatch(_r.pipeline(CLOUDS, &"panorama"), _sets.panorama, Vector3i(ceili(pano_size.x / 8.0), ceili(rows / 8.0), 1))
	if do_shadow:
		_r.dispatch(_r.pipeline(CLOUDS, &"shadow"), _sets.shadow, Vector3i(ceili(shadow_res / 8.0), ceili(shadow_res / 8.0), 1))


func _rt_on_irradiance(data: PackedByteArray) -> void:
	_irr_pending = false
	if not _alive:
		return
	var f := data.to_float32_array()
	var out: Array[Vector3] = []
	for i in 4:
		out.append(Vector3(f[i * 4], f[i * 4 + 1], f[i * 4 + 2]))
	_mutex.lock()
	irradiance = out
	_mutex.unlock()


func _rt_free() -> void:
	if _r:
		_r.free_all()
	_r = null
