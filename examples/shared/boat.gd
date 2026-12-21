extends RigidBody3D
## A small motor boat for the examples: a procedural hull, buoyancy, wake, and simple
## throttle / rudder controls (W S / A D or the arrow keys) when [member controlled].

## Driven by the keyboard.
@export var controlled := false
## Drives in a wide circle on its own (for screenshots and attract mode). Ignored when [member controlled].
@export var autopilot := false
## Forward thrust at full throttle (N).
@export var thrust := 14000.0
## Turning torque at full rudder (N·m), scaled by speed.
@export var rudder_torque := 5200.0
## Hull length (m).
@export var length := 6.0
## Hull beam (m).
@export var beam := 2.3
## Hull colour.
@export var hull_color := Color(0.85, 0.22, 0.16)

var throttle := 0.0
var rudder := 0.0


func _ready() -> void:
	mass = 1100.0
	center_of_mass_mode = RigidBody3D.CENTER_OF_MASS_MODE_CUSTOM
	center_of_mass = Vector3(0, -0.45, 0.3)
	angular_damp = 0.5
	var hull := MeshInstance3D.new()
	hull.mesh = _make_hull()
	var lit := ShaderMaterial.new()
	lit.shader = load("res://examples/shared/tidewater_lit.gdshader")
	lit.set_shader_parameter(&"albedo", Vector3(hull_color.r, hull_color.g, hull_color.b))
	lit.set_shader_parameter(&"roughness", 0.5)
	lit.set_shader_parameter(&"variation", 0.05)
	lit.set_shader_parameter(&"triplanar", false)
	hull.material_override = lit
	add_child(hull)
	var cabin := MeshInstance3D.new()
	var box := BoxMesh.new()
	box.size = Vector3(beam * 0.6, 0.9, length * 0.28)
	cabin.mesh = box
	cabin.position = Vector3(0, 0.75, 0.6)
	var white := lit.duplicate()
	white.set_shader_parameter(&"albedo", Vector3(0.92, 0.92, 0.9))
	cabin.material_override = white
	add_child(cabin)
	var cs := CollisionShape3D.new()
	var shape := BoxShape3D.new()
	shape.size = Vector3(beam, 1.1, length)
	cs.shape = shape
	cs.position = Vector3(0, -0.15, 0)
	add_child(cs)
	var buoy := TidewaterBuoyancy.new()
	add_child(buoy)
	var pts := PackedVector3Array()
	for z in [-0.4, -0.15, 0.15, 0.4]:
		for x in [-0.36, 0.36]:
			var w := 1.0 - absf(z + 0.4) * 0.9 if z < -0.3 else 1.0
			pts.append(Vector3(x * beam * w, -0.5, z * length))
	buoy.probes = pts
	buoy.volume = 7.0
	buoy.probe_height = 1.0
	buoy.linear_drag = 1.0
	var wake := TidewaterWake.new()
	wake.position = Vector3(0, -0.45, length * 0.48)
	wake.stern_width = beam * 0.8
	wake.bow_distance = length * 0.95
	add_child(wake)


func _physics_process(delta: float) -> void:
	if controlled:
		var fwd := Input.get_axis(&"ui_down", &"ui_up")
		if Input.is_physical_key_pressed(KEY_W):
			fwd = 1.0
		elif Input.is_physical_key_pressed(KEY_S):
			fwd = -0.5
		var turn := Input.get_axis(&"ui_right", &"ui_left")
		if Input.is_physical_key_pressed(KEY_A):
			turn = 1.0
		elif Input.is_physical_key_pressed(KEY_D):
			turn = -1.0
		throttle = move_toward(throttle, fwd, delta * 1.5)
		rudder = move_toward(rudder, turn, delta * 3.0)
	elif autopilot:
		throttle = move_toward(throttle, 0.85, delta)
		rudder = 0.18
	# the propeller only pushes while it is in the water
	var ocean := TidewaterOcean.get_active()
	var prop := global_transform * Vector3(0, -0.6, length * 0.45)
	var wet := ocean == null or ocean.is_underwater(prop)
	if wet and absf(throttle) > 0.01:
		apply_force(-global_basis.z * thrust * throttle, prop - global_position)
	var speed := linear_velocity.dot(-global_basis.z)
	if absf(rudder) > 0.01:
		apply_torque(global_basis.y * rudder * rudder_torque * clampf(absf(speed) / 3.0, 0.2, 1.5) * signf(speed + 0.01))
	# keel: resist sideways drift
	var side := linear_velocity.dot(global_basis.x)
	apply_central_force(-global_basis.x * side * mass * 0.8)


func _make_hull() -> ArrayMesh:
	# a simple planing hull: deck outline with a pointed bow, a V bottom and a flat transom
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var sections := 12
	var deck_y := 0.35
	var keel_y := -0.75
	var rings: Array[PackedVector3Array] = []
	for i in sections + 1:
		var t := float(i) / sections # 0 = bow, 1 = stern
		var z := (t - 0.5) * length
		var w := beam * 0.5 * (1.0 - pow(1.0 - minf(t * 1.6, 1.0), 2.2)) # pointed bow
		var keel := lerpf(keel_y + 0.45, keel_y, smoothstep(0.0, 0.35, t))
		var ring := PackedVector3Array([
			Vector3(-w, deck_y + (1.0 - t) * 0.25, z),
			Vector3(-w * 0.85, keel * 0.35, z),
			Vector3(0.0, keel, z),
			Vector3(w * 0.85, keel * 0.35, z),
			Vector3(w, deck_y + (1.0 - t) * 0.25, z),
		])
		rings.append(ring)
	for i in sections:
		var a := rings[i]
		var b := rings[i + 1]
		for k in 4:
			_quad(st, a[k], a[k + 1], b[k + 1], b[k])
	# deck
	for i in sections:
		var a := rings[i]
		var b := rings[i + 1]
		_quad(st, a[4], a[0], b[0], b[4])
	# transom
	var s := rings[sections]
	for k in range(1, 4):
		st.add_vertex(s[0])
		st.add_vertex(s[k + 1])
		st.add_vertex(s[k])
	st.generate_normals()
	return st.commit()


func _quad(st: SurfaceTool, a: Vector3, b: Vector3, c: Vector3, d: Vector3) -> void:
	# clockwise front faces (Godot)
	st.add_vertex(a)
	st.add_vertex(c)
	st.add_vertex(b)
	st.add_vertex(a)
	st.add_vertex(d)
	st.add_vertex(c)
