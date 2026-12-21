@tool
@icon("res://addons/tidewater/icons/buoyancy.svg")
class_name TidewaterBuoyancy
extends Node3D
## Makes the parent [RigidBody3D] float on the [TidewaterOcean] waves.
##
## The body is sampled at a few [member probes] (points in this node's local space, usually spread
## over the bottom of the hull). Each probe carries an equal share of the [member volume]; its
## submerged fraction over [member probe_height] gives an Archimedes force, and the water drags the
## probe's velocity (from [method RigidBody3D.get_velocity_at_position]) toward the motion of the
## water particles, so floating objects drift with the waves instead of sliding on them.
## [br][br]
## Wave heights come from [method TidewaterOcean.get_wave_height] (CPU, no GPU stall), so any
## number of floating bodies is cheap.
## [codeblock]
## # RigidBody3D (mass 400 kg)
## #   CollisionShape3D
## #   TidewaterBuoyancy (volume 1.2 m³, probes at the hull corners)
## [/codeblock]
## [tip]Use [b]Generate Probes[/b] in the inspector to place probes from the parent's collision
## shapes. With more probes the motion is smoother; 4 to 8 are enough for a small boat.[/tip]

## Emitted when the body touches the water.
signal entered_water
## Emitted when the body leaves the water entirely.
signal exited_water

## Probe positions in this node's local space.
@export var probes := PackedVector3Array([
	Vector3(-0.5, -0.25, -0.5), Vector3(0.5, -0.25, -0.5), Vector3(-0.5, -0.25, 0.5), Vector3(0.5, -0.25, 0.5),
]):
	set(v):
		probes = v
		update_gizmos()
## Volume of water displaced when the whole body is under water (m³). A body floats if its mass
## is below [code]volume × water_density[/code].
@export_range(0.001, 1000.0, 0.001, "or_greater", "suffix:m³") var volume := 0.5
## Vertical extent of the water column represented by each probe (m): the probe is fully
## submerged when the water is [code]probe_height / 2[/code] above it.
@export_range(0.01, 10.0, 0.01, "suffix:m") var probe_height := 0.5
## Density of sea water (kg/m³).
@export_range(1.0, 2000.0, 1.0, "suffix:kg/m³") var water_density := 1025.0
## Drag of the water along the relative velocity (per second, scaled by the submerged fraction).
@export_range(0.0, 20.0, 0.01) var linear_drag := 1.5
## Extra damping of the rotation in the water (per second).
@export_range(0.0, 20.0, 0.01) var angular_drag := 1.2
## How much the body follows the orbital motion of the water (0: still water drag).
@export_range(0.0, 1.0, 0.01) var follow_waves := 1.0
## Ocean to float on. Empty: [method TidewaterOcean.get_active].
@export var ocean: TidewaterOcean
## Draw the probes in the running game (debug).
@export var debug_draw := false

@export_tool_button("Generate Probes", "Add") var generate_action := generate_probes

## Fraction (0..1) of the probes' volume currently under water.
var submerged_fraction := 0.0

var _body: RigidBody3D
var _was_wet := false
var _prev_disp := {}
var _debug_mesh: MeshInstance3D


func _ready() -> void:
	_body = get_parent() as RigidBody3D
	if Engine.is_editor_hint():
		set_physics_process(false)


func _notification(what: int) -> void:
	if what == NOTIFICATION_PARENTED:
		_body = get_parent() as RigidBody3D
		update_configuration_warnings()


## Places probes at the corners of the bottom half of the parent's collision shapes and
## estimates [member volume] from their bounding box.
func generate_probes() -> void:
	var body := get_parent() as RigidBody3D
	if body == null:
		push_warning("TidewaterBuoyancy: the parent must be a RigidBody3D.")
		return
	var aabb := AABB()
	var first := true
	for c in body.get_children():
		var cs := c as CollisionShape3D
		if cs == null or cs.shape == null:
			continue
		var debug := cs.shape.get_debug_mesh()
		if debug == null:
			continue
		var a := cs.transform * debug.get_aabb()
		aabb = a if first else aabb.merge(a)
		first = false
	if first:
		push_warning("TidewaterBuoyancy: no collision shape found under the parent body.")
		return
	var to_local := transform.affine_inverse()
	var pts := PackedVector3Array()
	var y := aabb.position.y + aabb.size.y * 0.25
	for ix in 3:
		for iz in 3:
			if ix == 1 and iz == 1:
				continue
			var p := Vector3(aabb.position.x + aabb.size.x * (0.1 + 0.4 * ix), y, aabb.position.z + aabb.size.z * (0.1 + 0.4 * iz))
			pts.append(to_local * p)
	probes = pts
	probe_height = maxf(aabb.size.y * 0.5, 0.05)
	volume = maxf(aabb.size.x * aabb.size.y * aabb.size.z * 0.6, 0.001)
	notify_property_list_changed()


func _get_ocean() -> TidewaterOcean:
	if ocean and ocean.is_inside_tree():
		return ocean
	return TidewaterOcean.get_active()


func _physics_process(delta: float) -> void:
	if _body == null or _body.freeze or probes.is_empty():
		return
	var o := _get_ocean()
	if o == null or not o.is_ready():
		return
	var g: float = ProjectSettings.get_setting("physics/3d/default_gravity", 9.8)
	var n := probes.size()
	var v_probe := volume / n
	var origin := _body.global_position
	var total := 0.0
	var xf := global_transform
	for i in n:
		var p := xf * probes[i]
		var h := o.get_wave_height(p)
		var depth := h - p.y
		var frac := clampf(depth / probe_height + 0.5, 0.0, 1.0)
		if frac <= 0.0:
			_prev_disp.erase(i)
			continue
		total += frac
		var force := Vector3.UP * (water_density * g * v_probe * frac)
		# water particle velocity (orbital motion) from the change of the surface displacement
		var water_v := Vector3.ZERO
		if follow_waves > 0.0:
			var disp := o.get_displacement_at_rest(Vector2(p.x, p.z))
			if _prev_disp.has(i):
				water_v = (disp - _prev_disp[i]) / maxf(delta, 1e-4) * follow_waves
				water_v = water_v.limit_length(20.0)
			_prev_disp[i] = disp
		var v := _body.get_velocity_at_position(p)
		var rel := water_v - v
		force += rel * (linear_drag * frac * _body.mass / n)
		# apply_force takes the offset from the body origin, in global axes
		_body.apply_force(force, p - origin)
	submerged_fraction = total / n
	if submerged_fraction > 0.0:
		_body.apply_torque(-_body.angular_velocity * angular_drag * submerged_fraction * _body.mass)
	var wet := submerged_fraction > 0.0
	if wet != _was_wet:
		_was_wet = wet
		if wet:
			entered_water.emit()
		else:
			exited_water.emit()
	if debug_draw:
		_draw_debug()


func _draw_debug() -> void:
	if _debug_mesh == null:
		_debug_mesh = MeshInstance3D.new()
		_debug_mesh.mesh = ImmediateMesh.new()
		var m := StandardMaterial3D.new()
		m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		m.vertex_color_use_as_albedo = true
		m.no_depth_test = true
		_debug_mesh.material_override = m
		add_child(_debug_mesh, false, Node.INTERNAL_MODE_BACK)
	var im := _debug_mesh.mesh as ImmediateMesh
	im.clear_surfaces()
	im.surface_begin(Mesh.PRIMITIVE_LINES)
	for p in probes:
		for axis in [Vector3.RIGHT, Vector3.UP, Vector3.BACK]:
			im.surface_set_color(Color(0.2, 0.8, 1.0))
			im.surface_add_vertex(p - axis * 0.1)
			im.surface_add_vertex(p + axis * 0.1)
		im.surface_set_color(Color(1.0, 0.8, 0.2))
		im.surface_add_vertex(p - Vector3.UP * probe_height * 0.5)
		im.surface_add_vertex(p + Vector3.UP * probe_height * 0.5)
	im.surface_end()


func _get_configuration_warnings() -> PackedStringArray:
	var w := PackedStringArray()
	if not get_parent() is RigidBody3D:
		w.append("TidewaterBuoyancy must be a child of a RigidBody3D.")
	return w
