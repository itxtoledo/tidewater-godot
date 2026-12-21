extends Camera3D
## Example camera: orbits [member target] (drag with the right mouse button, wheel to zoom), or
## flies freely when [member free_fly] is on (right mouse button to look, W A S D to move,
## Q / E down / up, Shift faster). Dive under the water to see the underwater effects.

@export var target: Node3D
@export var free_fly := false
@export var distance := 14.0
@export var yaw := 0.6
@export var pitch := -0.25
@export var fly_speed := 12.0

var _look := false


func _ready() -> void:
	if free_fly:
		_sync_angles_from_basis()


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventMouseButton:
		var mb := event as InputEventMouseButton
		if mb.button_index == MOUSE_BUTTON_RIGHT:
			_look = mb.pressed
			Input.mouse_mode = Input.MOUSE_MODE_CAPTURED if _look else Input.MOUSE_MODE_VISIBLE
		elif mb.pressed and mb.button_index == MOUSE_BUTTON_WHEEL_UP:
			if free_fly:
				fly_speed = minf(fly_speed * 1.2, 400.0)
			else:
				distance = maxf(distance * 0.9, 3.0)
		elif mb.pressed and mb.button_index == MOUSE_BUTTON_WHEEL_DOWN:
			if free_fly:
				fly_speed = maxf(fly_speed / 1.2, 1.0)
			else:
				distance = minf(distance * 1.1, 400.0)
	elif event is InputEventMouseMotion and _look:
		var mm := event as InputEventMouseMotion
		yaw -= mm.relative.x * 0.004
		pitch = clampf(pitch - mm.relative.y * 0.004, -1.5, 1.5)


func set_free_fly(on: bool) -> void:
	free_fly = on
	if on:
		_sync_angles_from_basis()


func _sync_angles_from_basis() -> void:
	var e := global_basis.get_euler(EULER_ORDER_YXZ)
	pitch = e.x
	yaw = e.y


func _process(delta: float) -> void:
	if free_fly or target == null:
		var dir := Vector3.ZERO
		if Input.is_physical_key_pressed(KEY_W):
			dir.z -= 1
		if Input.is_physical_key_pressed(KEY_S):
			dir.z += 1
		if Input.is_physical_key_pressed(KEY_A):
			dir.x -= 1
		if Input.is_physical_key_pressed(KEY_D):
			dir.x += 1
		if Input.is_physical_key_pressed(KEY_Q):
			dir.y -= 1
		if Input.is_physical_key_pressed(KEY_E):
			dir.y += 1
		var speed := fly_speed * (4.0 if Input.is_physical_key_pressed(KEY_SHIFT) else 1.0)
		global_basis = Basis.from_euler(Vector3(pitch, yaw, 0), EULER_ORDER_YXZ)
		global_position += global_basis * dir.normalized() * speed * delta
		return
	var focus := target.global_position + Vector3.UP * 1.5
	var offset := Basis.from_euler(Vector3(pitch, yaw, 0), EULER_ORDER_YXZ) * Vector3(0, 0, distance)
	var want := focus + offset
	# stay above the waves in orbit mode
	var ocean := TidewaterOcean.get_active()
	if ocean and ocean.is_ready():
		want.y = maxf(want.y, ocean.get_wave_height(want) + 1.0)
	global_position = global_position.lerp(want, 1.0 - exp(-delta * 8.0))
	look_at(focus, Vector3.UP)
