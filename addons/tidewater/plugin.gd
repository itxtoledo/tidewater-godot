@tool
extends EditorPlugin
## Tidewater editor integration: registers the global shader uniforms, adds the Tidewater dock
## (sea state, time of day, clouds, debug views) and the buoyancy probe gizmo.

const TidewaterGlobals := preload("res://addons/tidewater/core/tidewater_globals.gd")
const TidewaterDock := preload("res://addons/tidewater/editor/tidewater_dock.gd")
const BuoyancyGizmo := preload("res://addons/tidewater/editor/buoyancy_gizmo.gd")

var _dock: EditorDock
var _gizmo: EditorNode3DGizmoPlugin


func _enable_plugin() -> void:
	_register_globals()


func _enter_tree() -> void:
	_register_globals()
	_dock = TidewaterDock.new()
	_dock.undo_redo = get_undo_redo()
	add_dock(_dock)
	_gizmo = BuoyancyGizmo.new()
	_gizmo.undo_redo = get_undo_redo()
	add_node_3d_gizmo_plugin(_gizmo)


func _exit_tree() -> void:
	if _dock:
		remove_dock(_dock)
		_dock.queue_free()
		_dock = null
	if _gizmo:
		remove_node_3d_gizmo_plugin(_gizmo)
		_gizmo = null


func _disable_plugin() -> void:
	# The tw_* globals stay in the project settings: materials that use them would stop compiling.
	# Remove them from Project Settings > Shader Globals if you no longer use Tidewater.
	pass


func _register_globals() -> void:
	if TidewaterGlobals.register_project_settings():
		ProjectSettings.save()
		print_rich("[color=#7fc4fc]Tidewater:[/color] registered the [code]tw_*[/code] global shader uniforms in the project settings.")
