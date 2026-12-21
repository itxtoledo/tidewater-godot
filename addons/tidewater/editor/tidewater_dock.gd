@tool
extends EditorDock
## The Tidewater dock: quick setup, sea state presets, time of day, clouds and debug views for
## the ocean and sky of the edited scene. Every change goes through the editor's undo history.

var undo_redo: EditorUndoRedoManager

var _status: Label
var _time: HSlider
var _time_label: Label
var _coverage: HSlider
var _clarity: HSlider
var _debug: OptionButton
var _refreshing := false


func _init() -> void:
	title = "Tidewater"
	layout_key = "tidewater"
	default_slot = DOCK_SLOT_RIGHT_BL
	available_layouts = DOCK_LAYOUT_VERTICAL | DOCK_LAYOUT_FLOATING
	dock_icon = load("res://addons/tidewater/icons/ocean.svg") as Texture2D
	custom_minimum_size = Vector2(220, 0)
	var scroll := ScrollContainer.new()
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	add_child(scroll)
	var box := VBoxContainer.new()
	box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.add_child(box)

	_status = Label.new()
	_status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	box.add_child(_status)
	var add := Button.new()
	add.text = "Add Ocean + Sky to Scene"
	add.tooltip_text = "Adds a TidewaterOcean and a TidewaterSky (with its own light and environment) to the edited scene."
	add.pressed.connect(_add_ocean_and_sky)
	box.add_child(add)

	box.add_child(_header("Sea State"))
	var grid := GridContainer.new()
	grid.columns = 2
	box.add_child(grid)
	for state in TidewaterWaveSpectrum.SeaState.keys():
		var b := Button.new()
		b.text = String(state).capitalize()
		b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		b.pressed.connect(_apply_sea_state.bind(TidewaterWaveSpectrum.SeaState[state]))
		grid.add_child(b)
	box.add_child(_caption("Water clarity"))
	_clarity = _slider(0.2, 3.0, 0.01, 1.0)
	_clarity.value_changed.connect(_on_clarity)
	box.add_child(_clarity)

	box.add_child(_header("Sky"))
	_time_label = _caption("Time of day")
	box.add_child(_time_label)
	_time = _slider(0.0, 24.0, 0.05, 15.0)
	_time.value_changed.connect(_on_time)
	box.add_child(_time)
	box.add_child(_caption("Cloud coverage"))
	_coverage = _slider(0.0, 1.0, 0.01, 0.45)
	_coverage.value_changed.connect(_on_coverage)
	box.add_child(_coverage)

	box.add_child(_header("Debug"))
	_debug = OptionButton.new()
	for k in TidewaterOcean.DebugView.keys():
		_debug.add_item(String(k).capitalize())
	_debug.item_selected.connect(_on_debug)
	box.add_child(_debug)

	var credit := Label.new()
	credit.text = "Port of Tidewater by Dan Greenheck (MIT)."
	credit.modulate = Color(1, 1, 1, 0.55)
	credit.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	box.add_child(credit)


func _ready() -> void:
	var t := Timer.new()
	t.wait_time = 0.5
	t.autostart = true
	t.timeout.connect(_refresh)
	add_child(t)


func _header(text: String) -> Label:
	var l := Label.new()
	l.text = text
	l.theme_type_variation = &"HeaderSmall"
	return l


func _caption(text: String) -> Label:
	var l := Label.new()
	l.text = text
	return l


func _slider(lo: float, hi: float, step: float, value: float) -> HSlider:
	var s := HSlider.new()
	s.min_value = lo
	s.max_value = hi
	s.step = step
	s.value = value
	s.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	return s


# ----------------------------------------------------------------------------- scene lookup

func _scene_root() -> Node:
	return EditorInterface.get_edited_scene_root()


func _find(script_class: Variant) -> Node:
	var root := _scene_root()
	if root == null:
		return null
	for n in EditorInterface.get_selection().get_selected_nodes():
		if is_instance_of(n, script_class):
			return n
	var stack: Array[Node] = [root]
	while stack:
		var n: Node = stack.pop_back()
		if is_instance_of(n, script_class):
			return n
		stack.append_array(n.get_children())
	return null


func _ocean() -> TidewaterOcean:
	return _find(TidewaterOcean) as TidewaterOcean


func _sky() -> TidewaterSky:
	return _find(TidewaterSky) as TidewaterSky


func _refresh() -> void:
	if not is_visible_in_tree():
		return
	var ocean := _ocean()
	var sky := _sky()
	var parts: PackedStringArray = []
	parts.append("Ocean: %s" % (ocean.name if ocean else "none"))
	parts.append("Sky: %s" % (sky.name if sky else "none"))
	_status.text = "\n".join(parts)
	_refreshing = true
	if sky:
		_time.value = sky.time_of_day
		_coverage.value = sky.clouds_coverage
	if ocean:
		_debug.selected = ocean.debug_view
	_time_label.text = "Time of day: %02d:%02d" % [int(_time.value), int(fmod(_time.value, 1.0) * 60.0)]
	_refreshing = false


# ----------------------------------------------------------------------------- actions

func _add_ocean_and_sky() -> void:
	var root := _scene_root()
	if root == null:
		push_warning("Tidewater: open a 3D scene first.")
		return
	var ocean := TidewaterOcean.new()
	ocean.name = "TidewaterOcean"
	var sky := TidewaterSky.new()
	sky.name = "TidewaterSky"
	undo_redo.create_action("Add Tidewater Ocean and Sky")
	for n: Node in [ocean, sky]:
		undo_redo.add_do_method(root, &"add_child", n, true)
		undo_redo.add_do_method(n, &"set_owner", root)
		undo_redo.add_do_reference(n)
		undo_redo.add_undo_method(root, &"remove_child", n)
	undo_redo.commit_action()


func _apply_sea_state(state: int) -> void:
	var ocean := _ocean()
	if ocean == null:
		push_warning("Tidewater: no TidewaterOcean in the edited scene.")
		return
	var old := ocean.spectrum
	var new_spectrum: TidewaterWaveSpectrum = old.duplicate(true) if old else TidewaterWaveSpectrum.new()
	new_spectrum.apply_sea_state(state)
	undo_redo.create_action("Tidewater: %s Sea" % String(TidewaterWaveSpectrum.SeaState.keys()[state]).capitalize())
	undo_redo.add_do_property(ocean, &"spectrum", new_spectrum)
	undo_redo.add_undo_property(ocean, &"spectrum", old)
	undo_redo.commit_action()


func _on_clarity(v: float) -> void:
	if _refreshing:
		return
	var ocean := _ocean()
	if ocean == null or ocean.appearance == null:
		return
	var a := ocean.appearance
	undo_redo.create_action("Tidewater: Water Clarity", UndoRedo.MERGE_ENDS)
	undo_redo.add_do_method(a, &"set_clarity", v)
	undo_redo.add_undo_property(a, &"absorption", a.absorption)
	undo_redo.add_undo_property(a, &"scattering", a.scattering)
	undo_redo.commit_action()


func _on_time(v: float) -> void:
	if _refreshing:
		return
	var sky := _sky()
	if sky == null:
		return
	undo_redo.create_action("Tidewater: Time of Day", UndoRedo.MERGE_ENDS)
	undo_redo.add_do_property(sky, &"time_of_day", v)
	undo_redo.add_undo_property(sky, &"time_of_day", sky.time_of_day)
	undo_redo.commit_action()


func _on_coverage(v: float) -> void:
	if _refreshing:
		return
	var sky := _sky()
	if sky == null:
		return
	undo_redo.create_action("Tidewater: Cloud Coverage", UndoRedo.MERGE_ENDS)
	undo_redo.add_do_property(sky, &"clouds_coverage", v)
	undo_redo.add_undo_property(sky, &"clouds_coverage", sky.clouds_coverage)
	undo_redo.commit_action()


func _on_debug(i: int) -> void:
	if _refreshing:
		return
	var ocean := _ocean()
	if ocean == null:
		return
	undo_redo.create_action("Tidewater: Debug View")
	undo_redo.add_do_property(ocean, &"debug_view", i)
	undo_redo.add_undo_property(ocean, &"debug_view", ocean.debug_view)
	undo_redo.commit_action()
