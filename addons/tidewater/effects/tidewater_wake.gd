@tool
@icon("res://addons/tidewater/icons/wake.svg")
class_name TidewaterWake
extends Node3D
## Foam wake and bow spray for a moving boat (uses Godot 4.8's [Trail3D]).
##
## Add it as a child of the boat, at the waterline. Two foam trails start at the stern corners
## ([member stern_width] apart) and a third, wider one in the middle (the turbulent propeller
## wash). The ribbons are draped on the animated sea in their shader and textured with the
## ocean's foam pattern. A small spray of droplets is emitted at the bow above
## [member spray_speed].
## [br][br]
## [note]Tidewater simulates the Kelvin wake waves with a linear wave solver. This port draws the
## foam only; the ripples of the wake are not simulated yet.[/note]

const FOAM_SHADER := preload("res://addons/tidewater/shaders/wake_foam.gdshader")

## Distance between the two stern trails (m).
@export_range(0.1, 50.0, 0.01, "suffix:m") var stern_width := 1.6:
	set(v):
		stern_width = v
		_layout()
## Position of the bow, along -Z from this node (m).
@export_range(0.0, 100.0, 0.01, "suffix:m") var bow_distance := 4.0:
	set(v):
		bow_distance = v
		_layout()
## How long the foam stays (s).
@export_range(0.5, 60.0, 0.1, "suffix:s") var foam_lifetime := 10.0
## Width of the side trails at full speed (m); they spread as they age.
@export_range(0.05, 20.0, 0.01, "suffix:m") var trail_width := 1.2
## Speed (m/s) at which the wake reaches its full intensity.
@export_range(0.1, 50.0, 0.1, "suffix:m/s") var full_speed := 6.0
## Speed (m/s) under which no foam is laid.
@export_range(0.0, 10.0, 0.01, "suffix:m/s") var min_speed := 0.6
## Bow spray above this speed (m/s). 0 disables it.
@export_range(0.0, 50.0, 0.1, "suffix:m/s") var spray_speed := 3.0
## Ocean whose foam pattern is used. Empty: [method TidewaterOcean.get_active].
@export var ocean: TidewaterOcean

var _trails: Array[Trail3D] = []
var _material: ShaderMaterial
var _spray: GPUParticles3D
var _last_pos := Vector3.ZERO
var _speed := 0.0


func _ready() -> void:
	_material = ShaderMaterial.new()
	_material.shader = FOAM_SHADER
	var widths := [1.0, 1.6, 1.0]
	for i in 3:
		var t := Trail3D.new()
		t.material_mode = LineBase3D.MATERIAL_MODE_CUSTOM
		t.material = _material
		t.mesh_alignment = LineBase3D.MESH_ALIGNMENT_LOCAL
		t.tiling_mode = LineBase3D.TILING_MODE_STRETCH
		t.limit_mode = Trail3D.LIMIT_MODE_LIFETIME
		t.lifetime = foam_lifetime
		t.min_section_length = 0.5
		t.width = trail_width * widths[i]
		var curve := Curve.new()
		curve.add_point(Vector2(0.0, 0.5))
		curve.add_point(Vector2(0.25, 1.1))
		curve.add_point(Vector2(1.0, 2.4))
		curve.max_value = 3.0
		t.width_curve = curve
		t.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		t.top_level = true
		t.emitting = false
		add_child(t, false, Node.INTERNAL_MODE_FRONT)
		_trails.append(t)
	_spray = _make_spray()
	add_child(_spray, false, Node.INTERNAL_MODE_FRONT)
	_layout()
	_last_pos = global_position


func _layout() -> void:
	if _trails.size() == 3 and is_inside_tree():
		_place_trails()
	if _spray:
		_spray.position = Vector3(0, 0.2, -bow_distance)


## The trails are top level: they follow the stern corners but keep a level orientation (only
## the heading of the boat counts), so the ribbons stay flat when the boat rolls and pitches.
func _place_trails() -> void:
	var xf := global_transform
	var fwd := xf.basis.z
	fwd.y = 0.0
	if fwd.length_squared() < 1e-6:
		fwd = Vector3.BACK
	var flat := Basis.looking_at(-fwd.normalized(), Vector3.UP)
	var offsets := [Vector3(-stern_width * 0.5, 0, 0), Vector3(0, 0, 0.2), Vector3(stern_width * 0.5, 0, 0)]
	for i in _trails.size():
		_trails[i].global_transform = Transform3D(flat, xf * offsets[i])


func _make_spray() -> GPUParticles3D:
	var p := GPUParticles3D.new()
	p.amount = 160
	p.lifetime = 1.2
	p.emitting = false
	p.local_coords = false
	var pm := ParticleProcessMaterial.new()
	pm.direction = Vector3(0, 1, 0.3)
	pm.spread = 55.0
	pm.initial_velocity_min = 1.5
	pm.initial_velocity_max = 4.0
	pm.gravity = Vector3(0, -9.8, 0)
	pm.scale_min = 0.5
	pm.scale_max = 1.2
	var size_curve := Curve.new()
	size_curve.add_point(Vector2(0.0, 0.4))
	size_curve.add_point(Vector2(1.0, 1.0))
	var size_tex := CurveTexture.new()
	size_tex.curve = size_curve
	pm.scale_curve = size_tex
	pm.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_BOX
	pm.emission_box_extents = Vector3(0.6, 0.05, 0.2)
	var fade := Gradient.new()
	fade.set_color(0, Color(1, 1, 1, 0.9))
	fade.set_color(1, Color(1, 1, 1, 0.0))
	var ramp := GradientTexture1D.new()
	ramp.gradient = fade
	pm.color_ramp = ramp
	p.process_material = pm
	var quad := QuadMesh.new()
	quad.size = Vector2(0.18, 0.18)
	var dot := GradientTexture2D.new()
	dot.fill = GradientTexture2D.FILL_RADIAL
	dot.fill_from = Vector2(0.5, 0.5)
	dot.fill_to = Vector2(1.0, 0.5)
	dot.width = 32
	dot.height = 32
	var g := Gradient.new()
	g.set_color(0, Color(1, 1, 1, 1))
	g.set_color(1, Color(1, 1, 1, 0))
	dot.gradient = g
	var m := StandardMaterial3D.new()
	m.albedo_texture = dot
	m.billboard_mode = BaseMaterial3D.BILLBOARD_PARTICLES
	m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	m.vertex_color_use_as_albedo = true
	m.albedo_color = Color(0.95, 0.97, 1.0)
	m.roughness = 1.0
	quad.material = m
	p.draw_pass_1 = quad
	return p


func _get_ocean() -> TidewaterOcean:
	if ocean and ocean.is_inside_tree():
		return ocean
	return TidewaterOcean.get_active()


func _physics_process(delta: float) -> void:
	if Engine.is_editor_hint() or _trails.is_empty():
		return
	var pos := global_position
	var v := (pos - _last_pos) / maxf(delta, 1e-4)
	_last_pos = pos
	v.y = 0.0
	# smoothed horizontal speed
	_speed = lerpf(_speed, v.length(), 1.0 - exp(-delta * 4.0))
	var o := _get_ocean()
	if o:
		var foam := o.get_foam_texture()
		if foam and _material.get_shader_parameter(&"foam_pattern") != foam:
			_material.set_shader_parameter(&"foam_pattern", foam)
	var k := clampf((_speed - min_speed) / maxf(full_speed - min_speed, 0.01), 0.0, 1.0)
	_material.set_shader_parameter(&"intensity", sqrt(k))
	_place_trails()
	var emit := _speed > min_speed
	for t in _trails:
		t.emitting = emit
		t.lifetime = foam_lifetime
	_spray.emitting = spray_speed > 0.0 and _speed > spray_speed
	_spray.amount_ratio = clampf((_speed - spray_speed) / maxf(full_speed, 0.1), 0.1, 1.0)
