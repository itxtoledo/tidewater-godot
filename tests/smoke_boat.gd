extends Node3D
## Smoke test: a driven boat with buoyancy + wake, floating crates; screenshots to user://.

var frames := 0
var boat: RigidBody3D
var cam: Camera3D
var crates: Array[RigidBody3D] = []
var debug_uv := false

func _ready() -> void:
	var ocean := TidewaterOcean.new()
	ocean.spectrum = TidewaterWaveSpectrum.new()
	ocean.spectrum.apply_sea_state(TidewaterWaveSpectrum.SeaState.BREEZY)
	add_child(ocean)
	var sky := TidewaterSky.new()
	sky.time_of_day = 16.0
	add_child(sky)
	boat = _make_body(Vector3(2.0, 1.0, 5.0), 900.0, Color(0.75, 0.2, 0.15))
	boat.position = Vector3(0, 0.5, 0)
	var wake := TidewaterWake.new()
	wake.position = Vector3(0, -0.35, 2.4)
	wake.bow_distance = 4.8
	boat.add_child(wake)
	for i in 5:
		var c := _make_body(Vector3(0.8, 0.8, 0.8), 120.0, Color(0.55, 0.4, 0.25))
		c.position = Vector3(-6 + i * 3.0, 2.0 + i, -12)
		crates.append(c)
	cam = Camera3D.new()
	cam.far = 30000
	add_child(cam)
	cam.make_current()

func _make_body(size: Vector3, mass: float, color: Color) -> RigidBody3D:
	var b := RigidBody3D.new()
	b.mass = mass
	var cs := CollisionShape3D.new()
	var shape := BoxShape3D.new()
	shape.size = size
	cs.shape = shape
	b.add_child(cs)
	var mi := MeshInstance3D.new()
	var bm := BoxMesh.new()
	bm.size = size
	mi.mesh = bm
	var m := StandardMaterial3D.new()
	m.albedo_color = color
	mi.material_override = m
	b.add_child(mi)
	var buoy := TidewaterBuoyancy.new()
	b.add_child(buoy)
	add_child(b)
	buoy.generate_probes()
	return b

func _physics_process(_delta: float) -> void:
	if frames > 30:
		boat.apply_central_force(-boat.global_basis.z * 9000.0)
		boat.apply_torque(Vector3.UP * 900.0)

func _process(_delta: float) -> void:
	frames += 1
	var target := boat.global_position
	cam.global_position = target + Vector3(9, 6, 14)
	cam.look_at(target, Vector3.UP)
	if frames % 60 == 0:
		print("frame ", frames, " boat y=", snappedf(boat.global_position.y, 0.01), " v=", snappedf(boat.linear_velocity.length(), 0.1), " crate0 y=", snappedf(crates[0].global_position.y, 0.01))
	if frames == 300:
		var trails := boat.find_children("*", "TidewaterWake", false, false)[0].get_children(true).filter(func(n: Node) -> bool: return n is Trail3D)
		print("wake trails: ", trails.size(), " length ", snappedf((trails[0] as Trail3D).get_current_length(), 0.1), " m")
	if frames == 400 or frames == 600:
		var img := get_viewport().get_texture().get_image()
		var path := "user://smoke_boat_%d.png" % frames
		img.save_png(path)
		print("saved ", ProjectSettings.globalize_path(path))
	if frames == 600:
		get_tree().quit()
