extends Control
## Settings panel of the island example (sea state, wind, time of day, clouds, water clarity,
## debug views) and the key help.

@export var ocean: TidewaterOcean
@export var sky: TidewaterSky

var _fps: Label
var _time_slider: HSlider
var _time_label: Label
var _panel: PanelContainer


func _ready() -> void:
	set_anchors_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	_panel = PanelContainer.new()
	_panel.position = Vector2(16, 16)
	_panel.custom_minimum_size = Vector2(290, 0)
	var style := StyleBoxFlat.new()
	style.bg_color = Color(0.05, 0.08, 0.12, 0.72)
	style.set_corner_radius_all(8)
	style.set_content_margin_all(12)
	_panel.add_theme_stylebox_override(&"panel", style)
	add_child(_panel)
	var box := VBoxContainer.new()
	box.add_theme_constant_override(&"separation", 6)
	_panel.add_child(box)

	var title := Label.new()
	title.text = "Tidewater for Godot"
	title.add_theme_font_size_override(&"font_size", 20)
	box.add_child(title)
	_fps = Label.new()
	_fps.modulate = Color(1, 1, 1, 0.7)
	box.add_child(_fps)

	box.add_child(_label("Sea state"))
	var states := HBoxContainer.new()
	box.add_child(states)
	for s in TidewaterWaveSpectrum.SeaState.keys():
		var b := Button.new()
		b.text = String(s).capitalize()
		b.focus_mode = Control.FOCUS_NONE
		b.pressed.connect(func() -> void: ocean.spectrum.apply_sea_state(TidewaterWaveSpectrum.SeaState[s], ocean.spectrum.local_waves.wind_direction))
		states.add_child(b)

	box.add_child(_label("Wind direction"))
	box.add_child(_slider(-180.0, 180.0, 1.0, ocean.spectrum.local_waves.wind_direction, func(v: float) -> void:
		ocean.spectrum.local_waves.wind_direction = v
		ocean.spectrum.swell.wind_direction = v - 20.0))

	_time_label = _label("Time of day")
	box.add_child(_time_label)
	_time_slider = _slider(0.0, 24.0, 0.01, sky.time_of_day, func(v: float) -> void: sky.time_of_day = v)
	box.add_child(_time_slider)
	var run := CheckBox.new()
	run.text = "Run the clock (T)"
	run.focus_mode = Control.FOCUS_NONE
	run.button_pressed = sky.day_speed > 0.0
	run.toggled.connect(func(on: bool) -> void: sky.day_speed = 0.05 if on else 0.0)
	box.add_child(run)

	box.add_child(_label("Cloud coverage"))
	box.add_child(_slider(0.0, 1.0, 0.01, sky.clouds_coverage, func(v: float) -> void: sky.clouds_coverage = v))
	box.add_child(_label("Water clarity"))
	box.add_child(_slider(0.2, 3.0, 0.01, 1.0, func(v: float) -> void: ocean.appearance.set_clarity(v)))

	box.add_child(_label("Debug view"))
	var dbg := OptionButton.new()
	dbg.focus_mode = Control.FOCUS_NONE
	for k in TidewaterOcean.DebugView.keys():
		dbg.add_item(String(k).capitalize())
	dbg.item_selected.connect(func(i: int) -> void: ocean.debug_view = i as TidewaterOcean.DebugView)
	box.add_child(dbg)

	var help := Label.new()
	help.text = "W A S D: drive the boat\nRight mouse: look   Wheel: zoom\nF: free camera (Q / E down / up, dive!)\nT: run the clock   Tab: hide this panel"
	help.modulate = Color(1, 1, 1, 0.75)
	box.add_child(help)


func _label(text: String) -> Label:
	var l := Label.new()
	l.text = text
	return l


func _slider(lo: float, hi: float, step: float, value: float, on_change: Callable) -> HSlider:
	var s := HSlider.new()
	s.min_value = lo
	s.max_value = hi
	s.step = step
	s.value = value
	s.focus_mode = Control.FOCUS_NONE
	s.value_changed.connect(on_change)
	return s


func toggle() -> void:
	_panel.visible = not _panel.visible


func _process(_delta: float) -> void:
	_fps.text = "%d fps   Hs %.1f m" % [Engine.get_frames_per_second(), ocean.spectrum.get_significant_wave_height()]
	if not is_equal_approx(_time_slider.value, sky.time_of_day):
		_time_slider.set_value_no_signal(sky.time_of_day)
	_time_label.text = "Time of day  %02d:%02d" % [int(sky.time_of_day), int(fmod(sky.time_of_day, 1.0) * 60.0)]
