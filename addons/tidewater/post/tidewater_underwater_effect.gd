@tool
@icon("res://addons/tidewater/icons/underwater.svg")
class_name TidewaterUnderwaterEffect
extends CompositorEffect
## Underwater fog, light absorption and waterline meniscus (a [CompositorEffect]).
##
## Add it to the [Compositor] of your [Camera3D] or [WorldEnvironment]. [TidewaterOcean] does it
## for the current camera automatically when [member TidewaterOcean.underwater_effect] is on.
## [br][br]
## For every pixel whose near-plane point is under the animated surface, the path through the water
## is attenuated by [member TidewaterWaterAppearance.absorption] and
## [member TidewaterWaterAppearance.scattering] and filled with the in-scattered light of the water
## body, which dims with depth (sun refracted through the surface, sky light). The waterline
## crossing the lens gets a thin meniscus.
## [br][br]
## [note]The water surface seen from below (Snell's window and total internal reflection) is drawn
## by the water shader; this effect only handles the water volume.[/note]

const TidewaterRD := preload("res://addons/tidewater/core/tidewater_rd.gd")
const FILE := "underwater.glsl"

## Multiplies the distances in the water (larger is murkier).
@export_range(0.1, 10.0, 0.01) var fog_scale := 1.0
## Thickness of the waterline meniscus (m).
@export_range(0.0, 0.2, 0.001, "suffix:m") var waterline_thickness := 0.012
## Debug output: 0 off, 1 reconstructed world position, 2 raw depth / distance.
@export_range(0, 2) var debug_mode := 0

# Frame state published by TidewaterOcean on the main thread, read on the render thread.
static var _shared_mutex := Mutex.new()
static var _shared := {
	"enabled": false,
	"displacement": RID(),
	"absorption": Vector3(0.42, 0.075, 0.035),
	"scattering": Vector3(0.012, 0.018, 0.024),
	"sea_level": 0.0,
	"camera_water_height": 0.0,
	"amplitude": 1.0,
	"cascades": Vector4(733.0, 157.0, 33.3, 7.1),
	"sun_dir": Vector3(0.3, 0.6, -0.7),
	"sun_color": Vector3(8.0, 7.6, 7.0),
	"sky_irradiance": Vector3(0.6, 0.75, 1.0),
}

var _r: TidewaterRD
var _ubo: RID
var _sampler: RID
var _sampler_linear: RID


func _init() -> void:
	effect_callback_type = EFFECT_CALLBACK_TYPE_POST_TRANSPARENT
	access_resolved_color = true
	access_resolved_depth = true
	RenderingServer.call_on_render_thread(_rt_init)


func _notification(what: int) -> void:
	if what == NOTIFICATION_PREDELETE and _r:
		var r := _r
		_r = null
		RenderingServer.call_on_render_thread(func() -> void: r.free_all())


## Publishes the state used by every underwater effect (called by [TidewaterOcean]).
static func publish(state: Dictionary) -> void:
	_shared_mutex.lock()
	_shared.merge(state, true)
	_shared_mutex.unlock()


func _rt_init() -> void:
	_r = TidewaterRD.new()
	if _r.rd == null:
		return
	_ubo = _r.uniform_buffer(256)
	_sampler = _r.sampler(false, false)
	var ss := RDSamplerState.new()
	ss.min_filter = RenderingDevice.SAMPLER_FILTER_LINEAR
	ss.mag_filter = RenderingDevice.SAMPLER_FILTER_LINEAR
	ss.mip_filter = RenderingDevice.SAMPLER_FILTER_LINEAR
	ss.repeat_u = RenderingDevice.SAMPLER_REPEAT_MODE_REPEAT
	ss.repeat_v = RenderingDevice.SAMPLER_REPEAT_MODE_REPEAT
	_sampler_linear = _r.rd.sampler_create(ss)
	_r._owned.append(_sampler_linear)


func _render_callback(_type: int, render_data: RenderData) -> void:
	if _r == null or _r.rd == null:
		return
	_shared_mutex.lock()
	var s := _shared.duplicate()
	_shared_mutex.unlock()
	var disp: RID = s.displacement
	if not s.enabled or not disp.is_valid() or not _r.rd.texture_is_valid(disp):
		return
	var buffers := render_data.get_render_scene_buffers() as RenderSceneBuffersRD
	var scene_data := render_data.get_render_scene_data()
	if buffers == null or scene_data == null:
		return
	var size := buffers.get_internal_size()
	if size.x == 0 or size.y == 0:
		return
	var cam_xf := scene_data.get_cam_transform()
	var pipeline := _r.pipeline(FILE)
	var shader := _r.shader(FILE)
	if not pipeline.is_valid():
		return
	var rd := _r.rd
	for view in buffers.get_view_count():
		var proj := scene_data.get_view_projection(view)
		var eye := scene_data.get_view_eye_offset(view)
		var xf := cam_xf * Transform3D(Basis.IDENTITY, eye)
		var f := PackedFloat32Array()
		_append_projection(f, proj.inverse())
		_append_transform(f, xf)
		var a: Vector3 = s.absorption
		var sc: Vector3 = s.scattering
		var sd: Vector3 = s.sun_dir
		var sun: Vector3 = s.sun_color
		var sky: Vector3 = s.sky_irradiance
		var cas: Vector4 = s.cascades
		f.append_array([a.x, a.y, a.z, 1.0])
		f.append_array([sc.x, sc.y, sc.z, s.sea_level])
		f.append_array([sd.x, sd.y, sd.z, waterline_thickness])
		f.append_array([sun.x, sun.y, sun.z, fog_scale])
		f.append_array([sky.x, sky.y, sky.z, s.camera_water_height])
		f.append_array([cas.x, cas.y, cas.z, cas.w])
		f.append_array([size.x, size.y, s.amplitude, float(debug_mode)])
		var bytes := f.to_byte_array()
		rd.buffer_update(_ubo, 0, bytes.size(), bytes)
		var color := buffers.get_color_layer(view)
		var depth := buffers.get_depth_layer(view)
		var uniforms: Array[RDUniform] = [
			TidewaterRD.u_ubo(0, _ubo),
			TidewaterRD.u_image(1, color),
			TidewaterRD.u_texture(2, _sampler, depth),
			TidewaterRD.u_texture(3, _sampler_linear, disp),
		]
		var uset := UniformSetCacheRD.get_cache(shader, 0, uniforms)
		var list := rd.compute_list_begin()
		rd.compute_list_bind_compute_pipeline(list, pipeline)
		rd.compute_list_bind_uniform_set(list, uset, 0)
		rd.compute_list_dispatch(list, ceili(size.x / 8.0), ceili(size.y / 8.0), 1)
		rd.compute_list_end()


static func _append_projection(f: PackedFloat32Array, p: Projection) -> void:
	for c in 4:
		var col: Vector4 = p[c]
		f.append_array([col.x, col.y, col.z, col.w])


static func _append_transform(f: PackedFloat32Array, t: Transform3D) -> void:
	f.append_array([t.basis.x.x, t.basis.x.y, t.basis.x.z, 0.0])
	f.append_array([t.basis.y.x, t.basis.y.y, t.basis.y.z, 0.0])
	f.append_array([t.basis.z.x, t.basis.z.y, t.basis.z.z, 0.0])
	f.append_array([t.origin.x, t.origin.y, t.origin.z, 1.0])
