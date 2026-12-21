@tool
@icon("res://addons/tidewater/icons/ocean.svg")
class_name TidewaterOcean
extends Node3D
## An infinite, physically based FFT ocean (port of Tidewater's WebGPU ocean).
##
## Four FFT cascades of 256 × 256 waves are simulated every frame on the GPU with compute
## shaders: a two-system JONSWAP / TMA spectrum (wind sea + swell) with directional spreading,
## Jacobian-based whitecaps with persistent foam, and full mip chains. The surface is an infinite
## CDLOD quadtree mesh around the camera, shaded with exact dielectric Fresnel, sky and
## screen-space reflections, refraction along the Snell path, absorption and scattering in the
## water body, crest translucency and a procedural foam pattern.
## [br][br]
## The node's global Y position is the mean sea level. Add a [TidewaterSky] to the scene for the
## matching atmosphere, clouds and sun; the ocean works without one but then reflects a default sky.
## [br][br]
## [b]Wave queries[/b] run on the CPU from a coarse copy of the displacement that is read back
## asynchronously every frame (1-2 frames of latency), so they are cheap and synchronous:
## [codeblock]
## var ocean := TidewaterOcean.get_active()
## var h := ocean.get_wave_height(global_position)
## if global_position.y < h:
##     print("splash!")
## [/codeblock]
## [note]Needs the Forward+ or Mobile renderer (compute shaders). The Compatibility renderer is not
## supported.[/note]

## Emitted after the initial spectrum was rebuilt on the GPU (sea state change).
signal spectrum_rebuilt

## Debug visualizations of the water shader.
enum DebugView {
	OFF, ## Normal shading.
	BACK_FACES, ## Faces seen from below in red.
	NORMALS, ## Shading normal.
	FOAM, ## Foam amount.
	PATH_LENGTH, ## Red: refracted path length in the water, green: screen-space reflection weight.
	LAGRANGIAN_GRID, ## Undisplaced position and wave height.
	REFRACTED_SCENE, ## What is seen through the surface.
}

const OceanSimulation := preload("res://addons/tidewater/ocean/ocean_simulation.gd")
const OceanSurfaceLOD := preload("res://addons/tidewater/ocean/ocean_surface_lod.gd")
const TidewaterGlobals := preload("res://addons/tidewater/core/tidewater_globals.gd")
const WATER_SHADER := preload("res://addons/tidewater/shaders/water.gdshader")

static var _instances: Array[TidewaterOcean] = []

## Sea state: wave systems, choppiness, cascades and whitecaps.
@export var spectrum: TidewaterWaveSpectrum:
	set(v):
		if spectrum and spectrum.changed.is_connected(_on_spectrum_changed):
			spectrum.changed.disconnect(_on_spectrum_changed)
		spectrum = v
		if spectrum and not spectrum.changed.is_connected(_on_spectrum_changed):
			spectrum.changed.connect(_on_spectrum_changed)
		_needs_spectrum = true

## Water optics and foam look.
@export var appearance: TidewaterWaterAppearance:
	set(v):
		appearance = v
		_needs_material = true

## Optional sea floor heightmap for shallow-water effects (wave attenuation, shore foam).
@export var seabed: TidewaterSeabed:
	set(v):
		if seabed and seabed.changed.is_connected(_on_material_changed):
			seabed.changed.disconnect(_on_material_changed)
		seabed = v
		if seabed and not seabed.changed.is_connected(_on_material_changed):
			seabed.changed.connect(_on_material_changed)
		_needs_material = true

@export_group("Simulation")
## Speed of the wave animation (0 freezes the sea).
@export_range(0.0, 4.0, 0.01) var time_scale := 1.0
## Multiplier of the wave displacement (keeps the spectrum, scales the result).
@export_range(0.0, 3.0, 0.01) var amplitude := 1.0
## Simulation time (s). Set it to synchronize several clients in multiplayer.
@export var ocean_time := 0.0
## Simulates in the editor viewport too.
@export var animate_in_editor := true

@export_group("Surface Mesh")
## Quads per side of each LOD tile. Higher is smoother and slower (vertex bound).
@export_enum("16:16", "32:32", "48:48", "64:64") var grid_resolution := 32:
	set(v):
		grid_resolution = v
		_needs_mesh = true
## Size (m) of the finest LOD tiles.
@export_range(1.0, 64.0, 0.5, "suffix:m") var leaf_size := 8.0:
	set(v):
		leaf_size = v
		_needs_mesh = true
## Number of LOD levels: the sea extends to [code]leaf_size · 2^levels · range_factor[/code].
@export_range(4, 14) var lod_levels := 12:
	set(v):
		lod_levels = v
		_needs_mesh = true
## Distance (in tile sizes) over which each LOD level is kept before the next coarser one.
@export_range(1.5, 6.0, 0.1) var lod_range_factor := 2.5:
	set(v):
		lod_range_factor = v
		_needs_mesh = true
## Camera used for the LOD and the underwater state. Empty: the viewport's current camera.
@export var camera: Camera3D

@export_group("Underwater")
## Adds a [TidewaterUnderwaterEffect] to the current camera (when its [Compositor] has none):
## fog, absorption and the waterline when the camera dives.
@export var underwater_effect := true
## Refraction caustics on surfaces under the water (materials using the Tidewater include).
@export var caustics := true
## Brightness of the caustics.
@export_range(0.0, 4.0, 0.01) var caustics_strength := 1.0
## Depth (m) at which the shallow caustics pattern is in focus.
@export_range(0.2, 20.0, 0.1, "suffix:m") var caustics_shallow_depth := 2.5
## Depth (m) at which the deep caustics pattern is in focus.
@export_range(1.0, 60.0, 0.1, "suffix:m") var caustics_deep_depth := 9.0

@export_group("Debug")
## Debug visualization of the water shader.
@export var debug_view := DebugView.OFF:
	set(v):
		debug_view = v
		_needs_material = true

## Rebuilds the GPU resources (after editing the compute shaders).
@export_tool_button("Restart Simulation", "Reload") var restart_action := restart

var _sim: OceanSimulation
var _lod: OceanSurfaceLOD
var _mesh_instance: MultiMeshInstance3D
var _material: ShaderMaterial
var _needs_spectrum := true
var _needs_material := true
var _needs_mesh := true
var _detail_offset := Vector2.ZERO
var _camera_water_height := 0.0
var _started := false
var _effect_camera: Camera3D


# ------------------------------------------------------------------------------- public API

## The first ocean in the scene tree (most scenes have one), or [code]null[/code].
static func get_active() -> TidewaterOcean:
	for o in _instances:
		if is_instance_valid(o) and o.is_inside_tree():
			return o
	return null


## Mean sea level (the node's global Y).
func get_sea_level() -> float:
	return global_position.y if is_inside_tree() else position.y


## Wave displacement (x, y, z) of the water particle whose rest position is [param rest_xz].
func get_displacement_at_rest(rest_xz: Vector2) -> Vector3:
	if _sim == null:
		return Vector3.ZERO
	return _sim.sample_displacement(rest_xz) * amplitude * _attenuation_at(rest_xz)


## Height of the water surface at the world position [param world_pos] (only X and Z are used).
## Solves the horizontal (choppy) displacement so the height is taken where the surface really is.
func get_wave_height(world_pos: Vector3) -> float:
	var xz := Vector2(world_pos.x, world_pos.z)
	var x0 := xz
	for i in 4:
		var d := get_displacement_at_rest(x0)
		x0 = xz - Vector2(d.x, d.z)
	return get_sea_level() + get_displacement_at_rest(x0).y


## Surface normal at [param world_pos] from central differences of [method get_wave_height].
func get_surface_normal(world_pos: Vector3, epsilon := 0.35) -> Vector3:
	var hx0 := get_wave_height(world_pos - Vector3(epsilon, 0, 0))
	var hx1 := get_wave_height(world_pos + Vector3(epsilon, 0, 0))
	var hz0 := get_wave_height(world_pos - Vector3(0, 0, epsilon))
	var hz1 := get_wave_height(world_pos + Vector3(0, 0, epsilon))
	return Vector3(hx0 - hx1, 2.0 * epsilon, hz0 - hz1).normalized()


## Depth of [param world_pos] below the water surface (negative above it).
func get_depth_below_surface(world_pos: Vector3) -> float:
	return get_wave_height(world_pos) - world_pos.y


## [code]true[/code] if [param world_pos] is under the water surface.
func is_underwater(world_pos: Vector3) -> bool:
	return get_depth_below_surface(world_pos) > 0.0


## [code]true[/code] once the GPU simulation runs and the first wave readback arrived.
func is_ready() -> bool:
	return _sim != null and _sim.ready and _sim.has_readback()


## Water height under the camera (updated every frame, used by the underwater effect).
func get_camera_water_height() -> float:
	return _camera_water_height


## The displacement texture array (Dx, Dy, Dz, foam per cascade), for custom shaders.
func get_displacement_texture() -> TextureLayered:
	return _sim.displacement if _sim else null


## The derivatives texture array (dDy/dx, dDy/dz, dDx/dx, dDz/dz per cascade).
func get_derivatives_texture() -> TextureLayered:
	return _sim.derivatives if _sim else null


## The tiling foam pattern texture (density, bubbles, mottle, streaks), for custom foam.
func get_foam_texture() -> Texture2D:
	return _sim.foam_pattern if _sim else null


## The water [ShaderMaterial] (for advanced tweaks; [member appearance] is applied over it).
func get_water_material() -> ShaderMaterial:
	return _material


## Stops and recreates the GPU simulation.
func restart() -> void:
	_stop()
	_start()


# ------------------------------------------------------------------------------- lifecycle

func _init() -> void:
	if spectrum == null:
		spectrum = TidewaterWaveSpectrum.new()
	if appearance == null:
		appearance = TidewaterWaterAppearance.new()


func _enter_tree() -> void:
	_instances.append(self)
	_start()


func _exit_tree() -> void:
	_instances.erase(self)
	_stop()


func _notification(what: int) -> void:
	if what == NOTIFICATION_VISIBILITY_CHANGED and _mesh_instance:
		_mesh_instance.visible = is_visible_in_tree()


func _start() -> void:
	if _started:
		return
	TidewaterGlobals.ensure_registered()
	if not preload("res://addons/tidewater/core/tidewater_rd.gd").is_supported():
		push_warning("TidewaterOcean: compute shaders are unavailable (Compatibility renderer or headless); the ocean is disabled.")
		return
	_started = true
	_sim = OceanSimulation.new()
	_sim.setup()
	_material = ShaderMaterial.new()
	_material.shader = WATER_SHADER
	_mesh_instance = MultiMeshInstance3D.new()
	_mesh_instance.name = "OceanSurface"
	_mesh_instance.top_level = true
	_mesh_instance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_mesh_instance.gi_mode = GeometryInstance3D.GI_MODE_DISABLED
	_mesh_instance.custom_aabb = AABB(Vector3(-1e6, -1e3, -1e6), Vector3(2e6, 2e3, 2e6))
	_mesh_instance.material_override = _material
	add_child(_mesh_instance, false, Node.INTERNAL_MODE_FRONT)
	_needs_mesh = true
	_needs_material = true
	_needs_spectrum = true


func _stop() -> void:
	if not _started:
		return
	_started = false
	# detach the textures from every material before their GPU memory goes away
	TidewaterGlobals.set_value(&"tw_ocean_displacement", null)
	TidewaterGlobals.set_value(&"tw_ocean_derivatives", null)
	TidewaterGlobals.set_value(&"tw_caustics", null)
	TidewaterUnderwaterEffect.publish({"enabled": false, "displacement": RID()})
	if _material:
		_material.set_shader_parameter(&"foam_pattern", null)
		_material.set_shader_parameter(&"detail_noise", null)
	if _sim:
		_sim.release()
		_sim = null
	if _mesh_instance:
		_mesh_instance.queue_free()
		_mesh_instance = null
	_lod = null
	TidewaterGlobals.set_value(&"tw_ocean_state", Vector4(amplitude, get_sea_level(), 0.0, 1.0))


func _on_spectrum_changed() -> void:
	_needs_spectrum = true


func _on_material_changed() -> void:
	_needs_material = true


# ------------------------------------------------------------------------------- per frame

func _process(delta: float) -> void:
	if not _started or _sim == null:
		return
	var editor := Engine.is_editor_hint()
	if not editor or animate_in_editor:
		ocean_time += delta * time_scale
	if _needs_mesh:
		_rebuild_mesh()
	if _needs_material:
		_apply_material()

	var sizes := spectrum.cascade_sizes if spectrum and spectrum.cascade_sizes.size() >= 4 else PackedFloat32Array(TidewaterWaveSpectrum.DEFAULT_CASCADES)
	# key light and sky (defaults when there is no TidewaterSky)
	var sky := TidewaterSky.get_active()
	var key_dir := sky.get_key_light_direction() if sky else Vector3(0.3, 0.6, -0.7).normalized()
	var key_irr := sky.get_key_light_irradiance() if sky else Vector3(8.0, 7.6, 7.0)
	var sky_irr := sky.get_sky_irradiance() if sky else Vector3(0.6, 0.75, 1.0)
	var caustics_params := PackedByteArray()
	if caustics and caustics_strength > 0.0:
		var l := -key_dir
		caustics_params = PackedFloat32Array([
			l.x, l.y, l.z, 0.0,
			sizes[2], caustics_shallow_depth, maxf(caustics_deep_depth, caustics_shallow_depth + 0.5), 2.0,
			amplitude, 1.0, 0.0, 0.0,
		]).to_byte_array()
	_sim.step(_pack_params(delta * time_scale, sizes), _needs_spectrum, ocean_time, sizes, caustics_params)
	if _needs_spectrum:
		_needs_spectrum = false
		spectrum_rebuilt.emit.call_deferred()

	# gust patterns travel with the wind at roughly its speed near the surface
	var wind := spectrum.get_wind_vector() if spectrum else Vector2(1, 0)
	var wind_speed := spectrum.local_waves.wind_speed if spectrum and spectrum.local_waves else 7.0
	_detail_offset += wind * wind_speed * 0.7 * delta * time_scale

	var cam := _get_camera()
	var cam_pos := cam.global_position if cam else Vector3(0, 10, 0)
	var frustum: Array[Plane] = []
	if cam and not editor:
		frustum.assign(cam.get_frustum())
	var sea := get_sea_level()
	_lod.update(cam_pos, frustum, sea)
	_material.set_shader_parameter(&"lod_camera_position", cam_pos)
	_material.set_shader_parameter(&"detail_offset", _detail_offset)
	_camera_water_height = get_wave_height(cam_pos) if _sim.has_readback() else sea

	TidewaterGlobals.set_value(&"tw_sea_level", sea)
	TidewaterGlobals.set_value(&"tw_wind", Vector4(wind.x, wind.y, wind_speed, ocean_time))
	TidewaterGlobals.set_value(&"tw_ocean_cascades", Vector4(sizes[0], sizes[1], sizes[2], sizes[3]))
	var caustics_on := caustics and caustics_strength > 0.0 and _sim.ready
	TidewaterGlobals.set_value(&"tw_ocean_state", Vector4(amplitude, _camera_water_height, 1.0 if _sim.ready else 0.0,
			caustics_strength if caustics_on else 0.0))
	TidewaterGlobals.set_value(&"tw_caustics_params", Vector4(sizes[2], caustics_shallow_depth,
			maxf(caustics_deep_depth, caustics_shallow_depth + 0.5), 0.0))

	# underwater effect state
	var a := appearance if appearance else TidewaterWaterAppearance.new()
	TidewaterUnderwaterEffect.publish({
		"enabled": _sim.ready,
		"displacement": _sim.displacement_rd,
		"absorption": a.absorption,
		"scattering": a.scattering,
		"sea_level": sea,
		"camera_water_height": _camera_water_height,
		"amplitude": amplitude,
		"cascades": Vector4(sizes[0], sizes[1], sizes[2], sizes[3]),
		"sun_dir": key_dir,
		"sun_color": key_irr,
		"sky_irradiance": sky_irr,
	})
	if underwater_effect and not editor and cam and cam != _effect_camera:
		_install_effect(cam)


## Adds a [TidewaterUnderwaterEffect] to [param cam]'s compositor if it has none.
func _install_effect(cam: Camera3D) -> void:
	_effect_camera = cam
	if cam.compositor == null:
		cam.compositor = Compositor.new()
	for e in cam.compositor.compositor_effects:
		if e is TidewaterUnderwaterEffect:
			return
	var effects := cam.compositor.compositor_effects
	effects.append(TidewaterUnderwaterEffect.new())
	cam.compositor.compositor_effects = effects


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


func _rebuild_mesh() -> void:
	_needs_mesh = false
	_lod = OceanSurfaceLOD.new()
	_lod.configure(grid_resolution, leaf_size, lod_levels, lod_range_factor)
	_mesh_instance.multimesh = _lod.multimesh
	var morph := PackedVector4Array()
	morph.resize(16)
	for l in _lod.morph.size():
		morph[l] = _lod.morph[l]
	_material.set_shader_parameter(&"cdlod_morph", morph)


func _apply_material() -> void:
	_needs_material = false
	var a := appearance if appearance else TidewaterWaterAppearance.new()
	var m := _material
	m.set_shader_parameter(&"amplitude", amplitude)
	m.set_shader_parameter(&"backscatter", a.backscatter)
	m.set_shader_parameter(&"subsurface", a.subsurface)
	m.set_shader_parameter(&"water_roughness", a.roughness)
	m.set_shader_parameter(&"reflection_strength", a.reflection_strength)
	m.set_shader_parameter(&"screen_space_reflections", a.screen_space_reflections)
	m.set_shader_parameter(&"foam_intensity", a.foam_intensity)
	m.set_shader_parameter(&"foam_coverage", a.foam_coverage)
	m.set_shader_parameter(&"foam_scale", a.foam_scale)
	m.set_shader_parameter(&"gust_amount", a.gust_amount)
	m.set_shader_parameter(&"slick_amount", a.slick_amount)
	m.set_shader_parameter(&"windrow_amount", a.windrow_amount)
	m.set_shader_parameter(&"shore_foam_width", a.shore_foam_width)
	m.set_shader_parameter(&"debug_view", int(debug_view))
	m.set_shader_parameter(&"foam_pattern", _sim.foam_pattern)
	m.set_shader_parameter(&"detail_noise", _sim.detail_noise)
	m.set_shader_parameter(&"foam_bias", spectrum.foam_bias if spectrum else 0.58)
	var has_seabed := seabed != null and seabed.height_texture != null
	m.set_shader_parameter(&"use_seabed", has_seabed)
	if has_seabed:
		m.set_shader_parameter(&"seabed_height", seabed.height_texture)
		m.set_shader_parameter(&"seabed_rect", seabed.get_rect_uniform())
	TidewaterGlobals.set_value(&"tw_water_absorption", a.absorption)
	TidewaterGlobals.set_value(&"tw_water_scattering", a.scattering)
	TidewaterGlobals.set_value(&"tw_ocean_displacement", _sim.displacement)
	TidewaterGlobals.set_value(&"tw_ocean_derivatives", _sim.derivatives)
	TidewaterGlobals.set_value(&"tw_caustics", _sim.caustics)
	if not a.changed.is_connected(_on_material_changed):
		a.changed.connect(_on_material_changed)


func _set(property: StringName, _value: Variant) -> bool:
	if property == &"amplitude":
		_needs_material = true
	return false


## Shallow water attenuation of the CPU displacement (matches the long cascades in the shader).
func _attenuation_at(xz: Vector2) -> float:
	if seabed == null:
		return 1.0
	var depth := get_sea_level() - seabed.get_height_at(xz, -500.0)
	return clampf(smoothstep(0.0, 12.0, depth), 0.0, 1.0)


func _pack_params(dt: float, sizes: PackedFloat32Array) -> PackedByteArray:
	var s := spectrum if spectrum else TidewaterWaveSpectrum.new()
	var f := PackedFloat32Array()
	f.resize(60)
	for c in 4:
		f[c * 4] = sizes[c]
		var cuts := s.get_cascade_cuts(c)
		f[16 + c * 4] = cuts.x
		f[16 + c * 4 + 1] = cuts.y
	var systems := [s.local_waves, s.swell]
	for i in 2:
		var packed: Array[Vector4] = systems[i].pack(TidewaterWaveSpectrum.GRAVITY)
		var a := packed[0]
		var b := packed[1]
		var oa := 32 + i * 4
		var ob := 40 + i * 4
		f[oa] = a.x; f[oa + 1] = a.y; f[oa + 2] = a.z; f[oa + 3] = a.w
		f[ob] = b.x; f[ob + 1] = b.y; f[ob + 2] = b.z; f[ob + 3] = b.w
	f[48] = s.choppiness
	f[49] = s.foam_bias
	f[50] = s.foam_gain
	f[51] = s.foam_decay
	f[52] = s.foam_add
	f[53] = fmod(ocean_time, 100000.0)
	f[54] = s.depth
	f[55] = float(s.seed)
	f[56] = maxf(dt, 0.0)
	return f.to_byte_array()


func _get_configuration_warnings() -> PackedStringArray:
	var w := PackedStringArray()
	if not preload("res://addons/tidewater/core/tidewater_rd.gd").is_supported():
		w.append("Compute shaders are unavailable: switch the project to the Forward+ or Mobile renderer.")
	return w
