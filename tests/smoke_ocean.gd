extends Node3D
## Smoke test: builds an ocean + camera, runs some frames, prints wave queries and saves a
## screenshot to user://smoke_ocean.png.

var frames := 0
var ocean: TidewaterOcean
var cam: Camera3D

func _ready() -> void:
	var env := WorldEnvironment.new()
	env.environment = Environment.new()
	env.environment.background_mode = Environment.BG_COLOR
	env.environment.background_color = Color(0.5, 0.65, 0.85)
	env.environment.tonemap_mode = Environment.TONE_MAPPER_ACES
	env.environment.tonemap_exposure = 0.55
	add_child(env)
	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-35, 30, 0)
	sun.light_energy = 3.0
	add_child(sun)
	ocean = TidewaterOcean.new()
	add_child(ocean)
	cam = Camera3D.new()
	cam.position = Vector3(0, 6, 0)
	cam.rotation_degrees = Vector3(-8, 0, 0)
	cam.far = 20000
	add_child(cam)
	cam.make_current()

func _process(_delta: float) -> void:
	frames += 1
	if frames % 30 == 0:
		print("frame ", frames, " ready=", ocean.is_ready(), " h(0)=", ocean.get_wave_height(Vector3.ZERO), " fps=", Engine.get_frames_per_second())
	if frames == 150:
		var img := get_viewport().get_texture().get_image()
		img.save_png("user://smoke_ocean.png")
		print("saved ", ProjectSettings.globalize_path("user://smoke_ocean.png"))
		get_tree().quit()
