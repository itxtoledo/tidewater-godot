extends Node3D
## Smoke test: ocean + sky at several times of day; saves screenshots to user://.

var frames := 0
var ocean: TidewaterOcean
var sky: TidewaterSky
var cam: Camera3D
var shots := [[15.0, "afternoon"], [18.05, "sunset"], [7.0, "morning"], [23.0, "night"]]
var shot := 0

func _ready() -> void:
	ocean = TidewaterOcean.new()
	add_child(ocean)
	sky = TidewaterSky.new()
	add_child(sky)
	cam = Camera3D.new()
	cam.position = Vector3(0, 6, 0)
	cam.rotation_degrees = Vector3(4, -60, 0)
	cam.far = 50000
	add_child(cam)
	cam.make_current()
	sky.time_of_day = shots[0][0]

func _process(_delta: float) -> void:
	frames += 1
	if frames % 60 == 0:
		print("frame ", frames, " fps=", Engine.get_frames_per_second(), " sun=", sky.get_sun_direction(), " key=", sky.get_key_light_irradiance(), " amb=", sky.get_sky_irradiance())
	if frames % 90 == 0:
		var img := get_viewport().get_texture().get_image()
		var path := "user://smoke_sky_%s.png" % shots[shot][1]
		img.save_png(path)
		print("saved ", ProjectSettings.globalize_path(path))
		shot += 1
		if shot >= shots.size():
			get_tree().quit()
			return
		sky.time_of_day = shots[shot][0]
		if shots[shot][1] == "sunset":
			cam.rotation_degrees = Vector3(4, -100, 0)
