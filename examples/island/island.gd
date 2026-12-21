extends Node3D
## The island example: an FFT ocean around a procedural island, a sky with clouds and a day
## cycle, a boat to drive, floating crates and a buoy, and a settings panel.

@onready var ocean: TidewaterOcean = $TidewaterOcean
@onready var sky: TidewaterSky = $TidewaterSky
@onready var boat: RigidBody3D = $Boat
@onready var camera: Camera3D = $Camera  # example_camera.gd
@onready var ui: Control = $UI/Panel


func _ready() -> void:
	_spawn_crates()


func _spawn_crates() -> void:
	var lit := load("res://examples/shared/tidewater_lit.gdshader") as Shader
	for i in 7:
		var b := RigidBody3D.new()
		var size := Vector3.ONE * randf_range(0.6, 1.1)
		b.mass = size.x * size.y * size.z * 380.0
		var cs := CollisionShape3D.new()
		var box := BoxShape3D.new()
		box.size = size
		cs.shape = box
		b.add_child(cs)
		var mi := MeshInstance3D.new()
		var bm := BoxMesh.new()
		bm.size = size
		mi.mesh = bm
		var m := ShaderMaterial.new()
		m.shader = lit
		m.set_shader_parameter(&"albedo", Vector3(0.6, 0.45, 0.28))
		m.set_shader_parameter(&"variation", 0.5)
		mi.material_override = m
		b.add_child(mi)
		var buoy := TidewaterBuoyancy.new()
		b.add_child(buoy)
		var a := TAU * i / 7.0
		b.position = Vector3(cos(a) * 18.0 + 30.0, 1.0, sin(a) * 18.0 + 330.0)
		b.rotation = Vector3(randf(), randf(), randf())
		add_child(b)
		buoy.generate_probes()


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and not event.echo:
		match event.physical_keycode:
			KEY_F:
				var free: bool = not camera.get(&"free_fly")
				camera.call(&"set_free_fly", free)
				boat.set(&"controlled", not free)
			KEY_T:
				sky.day_speed = 0.0 if sky.day_speed > 0.0 else 0.05
			KEY_TAB:
				ui.call(&"toggle")
