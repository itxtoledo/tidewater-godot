extends Node3D
## Smoke test: underwater view of a lit seabed (caustics, fog) and a half-submerged camera.

var frames := 0
var cam: Camera3D
var shots := [
	["underwater", Vector3(0, -3.0, 0), Vector3(-20, 30, 0)],
	["looking_up", Vector3(0, -4.0, 0), Vector3(35, 30, 0)],
	["waterline", Vector3(0, 0.0, 0), Vector3(-5, 30, 0)],
	["above_shallow", Vector3(0, 3.0, 0), Vector3(-35, 30, 0)],
	["debug_worldpos", Vector3(0, 3.0, 0), Vector3(-35, 30, 0)],
	["debug_depth", Vector3(0, 3.0, 0), Vector3(-35, 30, 0)],
]
var shot := 0

func _ready() -> void:
	var ocean := TidewaterOcean.new()
	ocean.spectrum = TidewaterWaveSpectrum.new()
	ocean.spectrum.apply_sea_state(TidewaterWaveSpectrum.SeaState.CALM)
	add_child(ocean)
	var sky := TidewaterSky.new()
	sky.time_of_day = 13.0
	add_child(sky)
	var floor_mesh := MeshInstance3D.new()
	var plane := PlaneMesh.new()
	plane.size = Vector2(400, 400)
	plane.subdivide_width = 40
	plane.subdivide_depth = 40
	floor_mesh.mesh = plane
	floor_mesh.position.y = -7.0
	var mat := ShaderMaterial.new()
	mat.shader = load("res://examples/shared/tidewater_lit.gdshader")
	floor_mesh.material_override = mat
	add_child(floor_mesh)
	for i in 6:
		var b := MeshInstance3D.new()
		b.mesh = BoxMesh.new()
		b.position = Vector3(-6 + i * 3.0, -6.0 + i * 0.9, -10 - i)
		b.material_override = mat
		add_child(b)
	cam = Camera3D.new()
	cam.far = 30000
	add_child(cam)
	cam.make_current()
	_apply_shot()

func _apply_shot() -> void:
	cam.position = shots[shot][1]
	cam.rotation_degrees = shots[shot][2]
	print("compositor: ", cam.compositor, " effects: ", cam.compositor.compositor_effects if cam.compositor else [])
	if shots[shot][0].begins_with("debug") and cam.compositor:
		for e in cam.compositor.compositor_effects:
			e.debug_mode = 1 if shots[shot][0] == "debug_worldpos" else 2

func _process(_delta: float) -> void:
	frames += 1
	if frames % 80 == 0:
		var img := get_viewport().get_texture().get_image()
		var path := "user://smoke_uw_%s.png" % shots[shot][0]
		img.save_png(path)
		print("saved ", ProjectSettings.globalize_path(path), " fps=", Engine.get_frames_per_second())
		shot += 1
		if shot >= shots.size():
			get_tree().quit()
			return
		_apply_shot()
