extends Node
## Runs a scene, applies a few settings and saves screenshots at given frames, then quits.
## Used to make the images of the documentation.
## Usage: godot --path . res://tests/screenshot_driver.tscn -- <scene> <prefix> <frames,...> [key=value ...]
## Keys: cam=x,y,z,yaw,pitch (free camera)  time=<hours>  sea=<CALM|BREEZY|CHOPPY|STORM>
##       autopilot=1  hideui=1  coverage=<0..1>  debug=<ocean debug view>

var frames := 0
var shots: Array[int] = []
var prefix := "shot"
var opts := {}
var scene: Node


func _ready() -> void:
	var args := OS.get_cmdline_user_args()
	var scene_path := args[0] if args.size() > 0 else "res://examples/island/island.tscn"
	prefix = args[1] if args.size() > 1 else "shot"
	if args.size() > 2:
		for f in args[2].split(","):
			shots.append(int(f))
	for i in range(3, args.size()):
		var kv := args[i].split("=")
		opts[kv[0]] = kv[1] if kv.size() > 1 else "1"
	if shots.is_empty():
		shots = [240]
	scene = load(scene_path).instantiate()
	add_child(scene)
	_apply.call_deferred()


func _apply() -> void:
	var ocean := TidewaterOcean.get_active()
	var sky := TidewaterSky.get_active()
	if opts.has("time") and sky:
		sky.time_of_day = float(opts.time)
		sky.day_speed = 0.0
	if opts.has("coverage") and sky:
		sky.clouds_coverage = float(opts.coverage)
	if opts.has("sea") and ocean:
		ocean.spectrum.apply_sea_state(TidewaterWaveSpectrum.SeaState[opts.sea])
	if opts.has("debug") and ocean:
		ocean.debug_view = int(opts.debug) as TidewaterOcean.DebugView
	var boat := scene.get_node_or_null(^"Boat")
	if boat and opts.has("autopilot"):
		boat.set(&"controlled", false)
		boat.set(&"autopilot", true)
	if opts.has("hideui"):
		for c in scene.find_children("*", "CanvasLayer", true, false):
			(c as CanvasLayer).visible = false
	if opts.has("cam"):
		var c: PackedStringArray = opts.cam.split(",")
		var cam := get_viewport().get_camera_3d()
		cam.global_position = Vector3(float(c[0]), float(c[1]), float(c[2]))
		cam.set(&"yaw", float(c[3]))
		cam.set(&"pitch", float(c[4]))
		cam.set(&"free_fly", true)


func _process(_delta: float) -> void:
	frames += 1
	if frames in shots:
		var img := get_viewport().get_texture().get_image()
		var path := "user://%s_%d.png" % [prefix, frames]
		img.save_png(path)
		print("saved %s fps=%d" % [path, Engine.get_frames_per_second()])
		var boat := scene.get_node_or_null(^"Boat") as RigidBody3D
		if boat:
			var wakes := boat.find_children("*", "TidewaterWake", true, false)
			print("  boat speed %.2f m/s  wake speed %.2f  roll %.1f°" % [boat.linear_velocity.length(), wakes[0].get(&"_speed") if wakes else -1.0, rad_to_deg(boat.rotation.z)])
	if frames >= shots.max():
		get_tree().quit()
