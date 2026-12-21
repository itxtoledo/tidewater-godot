@tool
extends EditorNode3DGizmoPlugin
## Draws the probes of [TidewaterBuoyancy] (a cross and the probe's water column) and lets you
## drag them in the viewport.

var undo_redo: EditorUndoRedoManager


func _init() -> void:
	create_material("probe", Color(0.3, 0.8, 1.0), false, true)
	create_material("column", Color(1.0, 0.8, 0.25, 0.8), false, true)
	create_handle_material("handles")


func _get_gizmo_name() -> String:
	return "TidewaterBuoyancy"


func _has_gizmo(node: Node3D) -> bool:
	return node is TidewaterBuoyancy


func _redraw(gizmo: EditorNode3DGizmo) -> void:
	gizmo.clear()
	var b := gizmo.get_node_3d() as TidewaterBuoyancy
	var cross := PackedVector3Array()
	var column := PackedVector3Array()
	var r := 0.12
	for p in b.probes:
		for axis in [Vector3.RIGHT, Vector3.UP, Vector3.BACK]:
			cross.append(p - axis * r)
			cross.append(p + axis * r)
		column.append(p - Vector3.UP * b.probe_height * 0.5)
		column.append(p + Vector3.UP * b.probe_height * 0.5)
	if not cross.is_empty():
		gizmo.add_lines(cross, get_material("probe", gizmo))
		gizmo.add_lines(column, get_material("column", gizmo))
		gizmo.add_handles(b.probes, get_material("handles", gizmo), PackedInt32Array())


func _get_handle_name(_gizmo: EditorNode3DGizmo, id: int, _secondary: bool) -> String:
	return "Probe %d" % id


func _get_handle_value(gizmo: EditorNode3DGizmo, id: int, _secondary: bool) -> Variant:
	var b := gizmo.get_node_3d() as TidewaterBuoyancy
	return b.probes[id]


func _set_handle(gizmo: EditorNode3DGizmo, id: int, _secondary: bool, camera: Camera3D, screen_pos: Vector2) -> void:
	var b := gizmo.get_node_3d() as TidewaterBuoyancy
	var xf := b.global_transform
	var world := xf * b.probes[id]
	# move in the plane through the probe facing the camera
	var plane := Plane(-camera.global_basis.z, world)
	var hit: Variant = plane.intersects_ray(camera.project_ray_origin(screen_pos), camera.project_ray_normal(screen_pos))
	if hit == null:
		return
	var probes := b.probes
	probes[id] = xf.affine_inverse() * (hit as Vector3)
	b.probes = probes


func _commit_handle(gizmo: EditorNode3DGizmo, id: int, _secondary: bool, restore: Variant, cancel: bool) -> void:
	var b := gizmo.get_node_3d() as TidewaterBuoyancy
	var restored := b.probes.duplicate()
	restored[id] = restore
	if cancel:
		b.probes = restored
		return
	undo_redo.create_action("Move Buoyancy Probe")
	undo_redo.add_do_property(b, &"probes", b.probes.duplicate())
	undo_redo.add_undo_property(b, &"probes", restored)
	undo_redo.commit_action()
