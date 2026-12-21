@tool
extends RefCounted
## Small helpers around the main [RenderingDevice] used by the Tidewater compute passes.
##
## Every method that touches the device must run on the render thread (see
## [method RenderingServer.call_on_render_thread]). Resources created through this helper are
## tracked and released together by [method free_all].

const RD_SHADER_DIR := "res://addons/tidewater/shaders/compute/"

var rd: RenderingDevice
var _owned: Array[RID] = []
var _views: Array[RID] = []
var _sets: Array[RID] = []
var _shader_cache := {}
var _pipeline_cache := {}


func _init() -> void:
	rd = RenderingServer.get_rendering_device()


## Returns [code]true[/code] when the current renderer exposes a [RenderingDevice]
## (Forward+ and Mobile). The Compatibility renderer does not.
static func is_supported() -> bool:
	return RenderingServer.get_rendering_device() != null


## Loads (once) the compute shader [param file] (relative to the addon's compute folder) and
## returns its compute pipeline for [param version].
func pipeline(file: String, version: StringName = &"") -> RID:
	var key := file + ":" + String(version)
	if _pipeline_cache.has(key):
		return _pipeline_cache[key]
	var shader := shader(file, version)
	var p := rd.compute_pipeline_create(shader) if shader.is_valid() else RID()
	_pipeline_cache[key] = p
	return p


## Returns the shader RID of [param file] / [param version] (needed for uniform sets).
func shader(file: String, version: StringName = &"") -> RID:
	var key := file + ":" + String(version)
	if _shader_cache.has(key):
		return _shader_cache[key]
	var shader_file: RDShaderFile = load(RD_SHADER_DIR + file)
	var spirv := shader_file.get_spirv(version)
	if spirv.compile_error_compute != "":
		push_error("Tidewater: compute shader %s (%s) failed to compile:\n%s" % [file, version, spirv.compile_error_compute])
		_shader_cache[key] = RID()
		return RID()
	var s := rd.shader_create_from_spirv(spirv, "tidewater_" + file.get_basename() + "_" + String(version))
	_shader_cache[key] = s
	return s


func storage_buffer(size_bytes: int, data := PackedByteArray()) -> RID:
	var b := rd.storage_buffer_create(size_bytes, data)
	_owned.append(b)
	return b


func uniform_buffer(size_bytes: int, data := PackedByteArray()) -> RID:
	var b := rd.uniform_buffer_create(size_bytes, data)
	_owned.append(b)
	return b


## Creates a sampled + storage texture. [param layers] > 1 makes a 2D array.
func texture(width: int, height: int, format: int, mipmaps := 1, layers := 1, extra_usage := 0) -> RID:
	var tf := RDTextureFormat.new()
	tf.format = format
	tf.width = width
	tf.height = height
	tf.depth = 1
	tf.array_layers = layers
	tf.mipmaps = mipmaps
	tf.texture_type = RenderingDevice.TEXTURE_TYPE_2D_ARRAY if layers > 1 else RenderingDevice.TEXTURE_TYPE_2D
	tf.usage_bits = (RenderingDevice.TEXTURE_USAGE_SAMPLING_BIT
		| RenderingDevice.TEXTURE_USAGE_STORAGE_BIT
		| RenderingDevice.TEXTURE_USAGE_CAN_UPDATE_BIT
		| RenderingDevice.TEXTURE_USAGE_CAN_COPY_FROM_BIT
		| RenderingDevice.TEXTURE_USAGE_CAN_COPY_TO_BIT
		| extra_usage)
	var t := rd.texture_create(tf, RDTextureView.new())
	_owned.append(t)
	return t


## Creates a sampled + storage 3D texture.
func texture_3d(width: int, height: int, depth: int, format: int) -> RID:
	var tf := RDTextureFormat.new()
	tf.format = format
	tf.width = width
	tf.height = height
	tf.depth = depth
	tf.texture_type = RenderingDevice.TEXTURE_TYPE_3D
	tf.usage_bits = (RenderingDevice.TEXTURE_USAGE_SAMPLING_BIT
		| RenderingDevice.TEXTURE_USAGE_STORAGE_BIT
		| RenderingDevice.TEXTURE_USAGE_CAN_UPDATE_BIT)
	var t := rd.texture_create(tf, RDTextureView.new())
	_owned.append(t)
	return t


## A view of one mip level of [param tex] (all layers), for storage image writes.
func mip_view(tex: RID, mip: int, layers := 1) -> RID:
	var slice_type := RenderingDevice.TEXTURE_SLICE_2D_ARRAY if layers > 1 else RenderingDevice.TEXTURE_SLICE_2D
	var v := rd.texture_create_shared_from_slice(RDTextureView.new(), tex, 0, mip, 1, slice_type, layers)
	_views.append(v)
	return v


func sampler(filter_mip := true, repeat := true, anisotropy := 1.0) -> RID:
	var ss := RDSamplerState.new()
	ss.min_filter = RenderingDevice.SAMPLER_FILTER_LINEAR
	ss.mag_filter = RenderingDevice.SAMPLER_FILTER_LINEAR
	ss.mip_filter = RenderingDevice.SAMPLER_FILTER_LINEAR if filter_mip else RenderingDevice.SAMPLER_FILTER_NEAREST
	var mode := RenderingDevice.SAMPLER_REPEAT_MODE_REPEAT if repeat else RenderingDevice.SAMPLER_REPEAT_MODE_CLAMP_TO_EDGE
	ss.repeat_u = mode
	ss.repeat_v = mode
	ss.repeat_w = mode
	if anisotropy > 1.0:
		ss.use_anisotropy = true
		ss.anisotropy_max = anisotropy
	var s := rd.sampler_create(ss)
	_owned.append(s)
	return s


# ----------------------------------------------------------------------------- uniforms

static func u_storage(binding: int, buffer: RID) -> RDUniform:
	var u := RDUniform.new()
	u.uniform_type = RenderingDevice.UNIFORM_TYPE_STORAGE_BUFFER
	u.binding = binding
	u.add_id(buffer)
	return u


static func u_ubo(binding: int, buffer: RID) -> RDUniform:
	var u := RDUniform.new()
	u.uniform_type = RenderingDevice.UNIFORM_TYPE_UNIFORM_BUFFER
	u.binding = binding
	u.add_id(buffer)
	return u


static func u_image(binding: int, tex: RID) -> RDUniform:
	var u := RDUniform.new()
	u.uniform_type = RenderingDevice.UNIFORM_TYPE_IMAGE
	u.binding = binding
	u.add_id(tex)
	return u


static func u_texture(binding: int, sampler_rid: RID, tex: RID) -> RDUniform:
	var u := RDUniform.new()
	u.uniform_type = RenderingDevice.UNIFORM_TYPE_SAMPLER_WITH_TEXTURE
	u.binding = binding
	u.add_id(sampler_rid)
	u.add_id(tex)
	return u


## Creates a uniform set that is released by [method free_all].
func uniform_set(uniforms: Array[RDUniform], shader_rid: RID, set_index := 0) -> RID:
	var s := rd.uniform_set_create(uniforms, shader_rid, set_index)
	_sets.append(s)
	return s


# ----------------------------------------------------------------------------- dispatch

## Records one dispatch in its own compute list (the render graph inserts the barriers).
func dispatch(pipeline_rid: RID, uniform_set_rid: RID, groups: Vector3i, push := PackedByteArray()) -> void:
	var list := rd.compute_list_begin()
	rd.compute_list_bind_compute_pipeline(list, pipeline_rid)
	rd.compute_list_bind_uniform_set(list, uniform_set_rid, 0)
	if not push.is_empty():
		rd.compute_list_set_push_constant(list, push, push.size())
	rd.compute_list_dispatch(list, groups.x, groups.y, groups.z)
	rd.compute_list_end()


## Packs unsigned integers into a 16-byte aligned push constant block.
static func push_u32(values: Array) -> PackedByteArray:
	var count := maxi(4, int(ceil(values.size() / 4.0)) * 4)
	var b := PackedByteArray()
	b.resize(count * 4)
	for i in values.size():
		b.encode_u32(i * 4, int(values[i]))
	return b


## Packs floats into a 16-byte aligned block (std140 / std430 scalars and vec4s).
static func pack_floats(values: PackedFloat32Array) -> PackedByteArray:
	var f := values.duplicate()
	while f.size() % 4 != 0:
		f.append(0.0)
	return f.to_byte_array()


## Releases every resource created through this helper (render thread).
func free_all() -> void:
	if rd == null:
		return
	# uniform sets depend on views, views on their textures: free dependents first
	for r in _sets:
		if rd.uniform_set_is_valid(r):
			rd.free_rid(r)
	_sets.clear()
	for r in _views:
		if rd.texture_is_valid(r):
			rd.free_rid(r)
	_views.clear()
	for r in _owned:
		if r.is_valid():
			rd.free_rid(r)
	_owned.clear()
	for p: RID in _pipeline_cache.values():
		if p.is_valid():
			rd.free_rid(p)
	_pipeline_cache.clear()
	for s: RID in _shader_cache.values():
		if s.is_valid():
			rd.free_rid(s)
	_shader_cache.clear()
