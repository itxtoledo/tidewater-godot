@tool
extends RefCounted
## GPU side of [TidewaterOcean]: the FFT cascades, the foam pattern and the sea detail noise.
##
## All [RenderingDevice] work runs on the render thread through
## [method RenderingServer.call_on_render_thread]. The results are exposed to materials as
## [Texture2DArrayRD] / [Texture2DRD] resources, and a coarse copy of the displacement is read
## back asynchronously every frame for CPU wave queries ([method sample_displacement]).

const TidewaterRD := preload("res://addons/tidewater/core/tidewater_rd.gd")

const N := 256
const CASCADES := 4
const MIPS := 9
const FOAM_SIZE := 1024
const DETAIL_SIZE := 256
## Mip level and resolution of the CPU readback (64 x 64 per cascade)
const READBACK_LEVEL := 2
const READBACK_RES := N >> READBACK_LEVEL
const FILE := "ocean_fft.glsl"
const CAUSTICS := "caustics.glsl"
const CAUSTICS_RES := 512

## Displacement (Dx, Dy, Dz, foam) per cascade layer, mipmapped.
var displacement := Texture2DArrayRD.new()
## Derivatives (dDy/dx, dDy/dz, dDx/dx, dDz/dz) per cascade layer, mipmapped.
var derivatives := Texture2DArrayRD.new()
## Tileable foam pattern (density, bubbles, mottle, streaks).
var foam_pattern := Texture2DRD.new()
## Tileable 4-channel smooth noise for gusts, slicks and windrows.
var detail_noise := Texture2DRD.new()
## Refraction caustics (r: shallow, g: deep focal depth), mean 1, tiling over one cascade.
var caustics := Texture2DRD.new()
## RD id of the displacement array (for compositor effects).
var displacement_rd := RID()

## Latest CPU copy of the coarse displacement (xyzw per texel, cascades one after the other).
var readback := PackedFloat32Array()
## Ocean time the readback was computed at.
var readback_time := 0.0
## Cascade sizes matching [member readback].
var readback_sizes := PackedFloat32Array([733.0, 157.0, 33.3, 7.1])
var ready := false

var _r: TidewaterRD
var _params_ubo: RID
var _h0: RID
var _wave: RID
var _spectrum: RID
var _tmp: RID
var _foam: RID
var _mip_src: RID
var _mip_mid: RID
var _pack_buf: RID
var _disp_tex: RID
var _deriv_tex: RID
var _caustics_ubo: RID
var _caustics_accum: RID
var _caustics_tex: RID
var _sets := {}
var _readback_pending := false
var _readback_mutex := Mutex.new()
var _pending_time := 0.0
var _pending_sizes := PackedFloat32Array()
var _alive := true


func setup() -> void:
	RenderingServer.call_on_render_thread(_rt_setup)


func release() -> void:
	_alive = false
	ready = false
	displacement.texture_rd_rid = RID()
	derivatives.texture_rd_rid = RID()
	foam_pattern.texture_rd_rid = RID()
	detail_noise.texture_rd_rid = RID()
	caustics.texture_rd_rid = RID()
	displacement_rd = RID()
	RenderingServer.call_on_render_thread(_rt_free)


## Queues this frame's simulation step. [param params] is the packed OceanParams block,
## [param rebuild_spectrum] regenerates the initial spectrum (after a parameter change),
## [param caustics_params] (48 bytes, empty to skip) drives the caustics photons.
func step(params: PackedByteArray, rebuild_spectrum: bool, time: float, sizes: PackedFloat32Array,
		caustics_params := PackedByteArray()) -> void:
	if not _alive:
		return
	RenderingServer.call_on_render_thread(_rt_step.bind(params, rebuild_spectrum, time, sizes, caustics_params))


# ---------------------------------------------------------------------------- render thread

func _rt_setup() -> void:
	_r = TidewaterRD.new()
	if _r.rd == null:
		push_warning("Tidewater: the ocean needs the Forward+ or Mobile renderer (RenderingDevice).")
		return
	var total := N * N * CASCADES
	_params_ubo = _r.uniform_buffer(240)
	_h0 = _r.storage_buffer(total * 8)
	_wave = _r.storage_buffer(total * 16)
	_spectrum = _r.storage_buffer(total * 16)
	_tmp = _r.storage_buffer(total * 32)
	_foam = _r.storage_buffer(total * 4)
	_mip_src = _r.storage_buffer(total * 32)
	_mip_mid = _r.storage_buffer(64 * CASCADES * 32)
	_pack_buf = _r.storage_buffer(READBACK_RES * READBACK_RES * CASCADES * 16)

	var fmt := RenderingDevice.DATA_FORMAT_R16G16B16A16_SFLOAT
	_disp_tex = _r.texture(N, N, fmt, MIPS, CASCADES)
	_deriv_tex = _r.texture(N, N, fmt, MIPS, CASCADES)

	var rd := _r.rd
	var U := TidewaterRD
	# spectrum
	var sh := _r.shader(FILE, &"init")
	_sets.init = _r.uniform_set([U.u_ubo(0, _params_ubo), U.u_storage(1, _h0), U.u_storage(2, _wave)], sh)
	sh = _r.shader(FILE, &"conjugate")
	_sets.conjugate = _r.uniform_set([U.u_storage(0, _h0), U.u_storage(1, _spectrum), U.u_storage(2, _foam)], sh)
	# FFT
	sh = _r.shader(FILE, &"rows")
	_sets.rows = _r.uniform_set([U.u_ubo(0, _params_ubo), U.u_storage(1, _spectrum), U.u_storage(2, _wave), U.u_storage(3, _tmp)], sh)
	sh = _r.shader(FILE, &"columns")
	_sets.columns = _r.uniform_set([
		U.u_ubo(0, _params_ubo), U.u_storage(1, _tmp), U.u_storage(2, _foam), U.u_storage(3, _mip_src),
		U.u_image(4, _r.mip_view(_disp_tex, 0, CASCADES)), U.u_image(5, _r.mip_view(_deriv_tex, 0, CASCADES)),
	], sh)
	# mips
	var sh_a := _r.shader(FILE, &"mips_a")
	var sh_b := _r.shader(FILE, &"mips_b")
	_sets.mips_a = []
	_sets.mips_b = []
	for tex: RID in [_disp_tex, _deriv_tex]:
		var ua: Array[RDUniform] = [U.u_storage(0, _mip_src), U.u_storage(1, _mip_mid)]
		for l in range(1, 6):
			ua.append(U.u_image(l + 1, _r.mip_view(tex, l, CASCADES)))
		_sets.mips_a.append(_r.uniform_set(ua, sh_a))
		var ub: Array[RDUniform] = [U.u_storage(0, _mip_mid)]
		for l in range(6, 9):
			ub.append(U.u_image(l - 5, _r.mip_view(tex, l, CASCADES)))
		_sets.mips_b.append(_r.uniform_set(ub, sh_b))
	# readback pack
	var nearest := RDSamplerState.new()
	var smp := rd.sampler_create(nearest)
	_r._owned.append(smp)
	_sets.pack = _r.uniform_set([U.u_texture(0, smp, _disp_tex), U.u_storage(1, _pack_buf)], _r.shader(FILE, &"pack"))

	# caustics photons
	_caustics_ubo = _r.uniform_buffer(48)
	_caustics_accum = _r.storage_buffer(CAUSTICS_RES * CAUSTICS_RES * 2 * 4)
	_caustics_tex = _r.texture(CAUSTICS_RES, CAUSTICS_RES, RenderingDevice.DATA_FORMAT_R16G16_SFLOAT)
	rd.texture_clear(_caustics_tex, Color(1, 1, 0, 0), 0, 1, 0, 1)
	var linear := _r.sampler(true, true)
	_sets.caustics_splat = _r.uniform_set([U.u_ubo(0, _caustics_ubo), U.u_storage(1, _caustics_accum),
		U.u_texture(2, linear, _disp_tex), U.u_texture(3, linear, _deriv_tex)], _r.shader(CAUSTICS, &"splat"))
	_sets.caustics_resolve = _r.uniform_set([U.u_ubo(0, _caustics_ubo), U.u_storage(1, _caustics_accum),
		U.u_image(2, _caustics_tex)], _r.shader(CAUSTICS, &"resolve"))

	var foam_tex := _make_foam_texture()
	var detail_tex := _make_detail_texture()
	_publish.call_deferred(_disp_tex, _deriv_tex, foam_tex, detail_tex, _caustics_tex)


func _publish(disp: RID, deriv: RID, foam_tex: RID, detail_tex: RID, caustics_tex: RID) -> void:
	if not _alive:
		return
	displacement.texture_rd_rid = disp
	derivatives.texture_rd_rid = deriv
	foam_pattern.texture_rd_rid = foam_tex
	detail_noise.texture_rd_rid = detail_tex
	caustics.texture_rd_rid = caustics_tex
	displacement_rd = disp
	ready = true


func _rt_step(params: PackedByteArray, rebuild_spectrum: bool, time: float, sizes: PackedFloat32Array,
		caustics_params: PackedByteArray) -> void:
	if _r == null or _r.rd == null or not _params_ubo.is_valid():
		return
	var rd := _r.rd
	rd.buffer_update(_params_ubo, 0, params.size(), params)
	var groups16 := Vector3i(N / 16, N / 16, CASCADES)
	if rebuild_spectrum:
		_r.dispatch(_r.pipeline(FILE, &"init"), _sets.init, groups16)
		_r.dispatch(_r.pipeline(FILE, &"conjugate"), _sets.conjugate, groups16)
	_r.dispatch(_r.pipeline(FILE, &"rows"), _sets.rows, Vector3i(N, CASCADES, 1))
	_r.dispatch(_r.pipeline(FILE, &"columns"), _sets.columns, Vector3i(N, CASCADES, 1))
	for t in 2:
		var push := TidewaterRD.push_u32([t])
		_r.dispatch(_r.pipeline(FILE, &"mips_a"), _sets.mips_a[t], Vector3i(N / 32, N / 32, CASCADES), push)
		_r.dispatch(_r.pipeline(FILE, &"mips_b"), _sets.mips_b[t], Vector3i(1, 1, CASCADES), push)

	if not caustics_params.is_empty():
		rd.buffer_update(_caustics_ubo, 0, caustics_params.size(), caustics_params)
		rd.buffer_clear(_caustics_accum, 0, CAUSTICS_RES * CAUSTICS_RES * 2 * 4)
		var g := Vector3i(CAUSTICS_RES / 16, CAUSTICS_RES / 16, 1)
		_r.dispatch(_r.pipeline(CAUSTICS, &"splat"), _sets.caustics_splat, g)
		_r.dispatch(_r.pipeline(CAUSTICS, &"resolve"), _sets.caustics_resolve, g)

	if not _readback_pending:
		_readback_pending = true
		_pending_time = time
		_pending_sizes = sizes
		var push := TidewaterRD.push_u32([READBACK_RES, READBACK_LEVEL])
		_r.dispatch(_r.pipeline(FILE, &"pack"), _sets.pack, Vector3i(READBACK_RES / 8, READBACK_RES / 8, CASCADES), push)
		rd.buffer_get_data_async(_pack_buf, _rt_on_readback, 0, READBACK_RES * READBACK_RES * CASCADES * 16)


func _rt_on_readback(data: PackedByteArray) -> void:
	var floats := data.to_float32_array()
	_readback_mutex.lock()
	readback = floats
	readback_time = _pending_time
	readback_sizes = _pending_sizes
	_readback_mutex.unlock()
	_readback_pending = false


func _rt_free() -> void:
	if _r:
		_r.free_all()
		_r = null


# ------------------------------------------------------------------ one-off procedural textures

func _make_foam_texture() -> RID:
	var mips := int(log(FOAM_SIZE) / log(2.0)) + 1
	var tex := _r.texture(FOAM_SIZE, FOAM_SIZE, RenderingDevice.DATA_FORMAT_R16G16B16A16_SFLOAT, mips)
	var U := TidewaterRD
	var s := _r.uniform_set([U.u_image(0, _r.mip_view(tex, 0))], _r.shader("textures.glsl", &"foam"))
	_r.dispatch(_r.pipeline("textures.glsl", &"foam"), s, Vector3i(FOAM_SIZE / 8, FOAM_SIZE / 8, 1), TidewaterRD.push_u32([FOAM_SIZE]))
	_downsample_chain(tex, FOAM_SIZE, mips)
	return tex


func _downsample_chain(tex: RID, size: int, mips: int) -> void:
	var U := TidewaterRD
	var sh := _r.shader("textures.glsl", &"downsample")
	var p := _r.pipeline("textures.glsl", &"downsample")
	for l in range(1, mips):
		var dst := maxi(1, size >> l)
		var s := _r.uniform_set([U.u_image(0, _r.mip_view(tex, l - 1)), U.u_image(1, _r.mip_view(tex, l))], sh)
		_r.dispatch(p, s, Vector3i(maxi(1, ceili(dst / 8.0)), maxi(1, ceili(dst / 8.0)), 1), TidewaterRD.push_u32([dst]))


func _make_detail_texture() -> RID:
	var U := TidewaterRD
	var tex := _r.texture(DETAIL_SIZE, DETAIL_SIZE, RenderingDevice.DATA_FORMAT_R16G16B16A16_SFLOAT)
	var values := _r.storage_buffer(DETAIL_SIZE * DETAIL_SIZE * 16)
	var init := PackedByteArray()
	init.resize(32)
	for c in 4:
		init.encode_u32(c * 4, 0xFFFFFFFF)
		init.encode_u32(16 + c * 4, 0)
	var minmax := _r.storage_buffer(32, init)
	var groups := Vector3i(DETAIL_SIZE / 8, DETAIL_SIZE / 8, 1)
	var push := TidewaterRD.push_u32([DETAIL_SIZE])
	var sv := _r.uniform_set([U.u_storage(0, values), U.u_storage(1, minmax)], _r.shader("textures.glsl", &"detail_values"))
	_r.dispatch(_r.pipeline("textures.glsl", &"detail_values"), sv, groups, push)
	var sn := _r.uniform_set([U.u_storage(0, values), U.u_storage(1, minmax), U.u_image(2, _r.mip_view(tex, 0))], _r.shader("textures.glsl", &"detail_normalize"))
	_r.dispatch(_r.pipeline("textures.glsl", &"detail_normalize"), sn, groups, push)
	return tex


# --------------------------------------------------------------------------------- CPU queries

## Samples the summed displacement of all cascades at the Lagrangian point [param x0] (world XZ),
## from the latest readback (bilinear, coarse level). Returns [code]Vector3.ZERO[/code] before the
## first readback arrived.
func sample_displacement(x0: Vector2) -> Vector3:
	_readback_mutex.lock()
	var data := readback
	var sizes := readback_sizes
	_readback_mutex.unlock()
	if data.size() < READBACK_RES * READBACK_RES * CASCADES * 4:
		return Vector3.ZERO
	var res := READBACK_RES
	var sum := Vector3.ZERO
	for c in CASCADES:
		var L := sizes[c]
		var u := x0.x / L * res - 0.5
		var v := x0.y / L * res - 0.5
		var fx := floorf(u)
		var fy := floorf(v)
		var tx := u - fx
		var ty := v - fy
		var ix0 := posmod(int(fx), res)
		var iy0 := posmod(int(fy), res)
		var ix1 := (ix0 + 1) % res
		var iy1 := (iy0 + 1) % res
		var base := c * res * res
		var i00 := (base + iy0 * res + ix0) * 4
		var i10 := (base + iy0 * res + ix1) * 4
		var i01 := (base + iy1 * res + ix0) * 4
		var i11 := (base + iy1 * res + ix1) * 4
		var w00 := (1.0 - tx) * (1.0 - ty)
		var w10 := tx * (1.0 - ty)
		var w01 := (1.0 - tx) * ty
		var w11 := tx * ty
		sum.x += data[i00] * w00 + data[i10] * w10 + data[i01] * w01 + data[i11] * w11
		sum.y += data[i00 + 1] * w00 + data[i10 + 1] * w10 + data[i01 + 1] * w01 + data[i11 + 1] * w11
		sum.z += data[i00 + 2] * w00 + data[i10 + 2] * w10 + data[i01 + 2] * w01 + data[i11 + 2] * w11
	return sum


## Whether a CPU readback is available.
func has_readback() -> bool:
	return readback.size() > 0
