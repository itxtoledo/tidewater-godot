@tool
@icon("res://addons/tidewater/icons/wave_spectrum.svg")
class_name TidewaterWaveSpectrum
extends Resource
## The sea state of a [TidewaterOcean]: two wave systems, choppiness, depth, cascades and whitecaps.
##
## The ocean is the sum of four FFT [i]cascades[/i] (tiles of 256 × 256 waves), each covering one
## band of wavelengths, so swells hundreds of metres long and ripples of a few centimetres are
## simulated together without visible repetition (the tile sizes are deliberately non-integer
## ratios of each other).
## [br][br]
## [b]Presets:[/b] [method apply_sea_state] sets the same four conditions as the original
## Tidewater settings panel (Calm, Breezy, Choppy, Storm).
## [codeblock]
## var spectrum := TidewaterWaveSpectrum.new()
## spectrum.apply_sea_state(TidewaterWaveSpectrum.SeaState.CHOPPY)
## $TidewaterOcean.spectrum = spectrum
## [/codeblock]

## Sea state presets.
enum SeaState {
	CALM, ## 3.5 m/s wind over a short fetch, low swell, rare whitecaps.
	BREEZY, ## 7 m/s trade wind, moderate swell (the Tidewater default).
	CHOPPY, ## 12 m/s, steep chop and frequent whitecaps.
	STORM, ## 20 m/s gale over a long fetch, heavy swell, foam everywhere.
}

## Gravity used by the dispersion relation (m/s²).
const GRAVITY := 9.81
## Default tile sizes (m) of the four cascades. Non-integer ratios avoid visible repetition.
const DEFAULT_CASCADES := [733.0, 157.0, 33.3, 7.1]

## The local wind sea.
@export var local_waves: TidewaterWaveSystem:
	set(v):
		_swap_child(local_waves, v)
		local_waves = v
		emit_changed()

## The swell from distant weather.
@export var swell: TidewaterWaveSystem:
	set(v):
		_swap_child(swell, v)
		swell = v
		emit_changed()

## Horizontal displacement (lambda): sharper crests and wider troughs. Above ~1.3 the surface
## starts to fold over itself.
@export_range(0.0, 1.6, 0.01) var choppiness := 0.9:
	set(v):
		choppiness = v
		emit_changed()

## Water depth used by the dispersion relation and the TMA correction (m). Deep water by default.
@export_range(1.0, 1000.0, 0.1, "suffix:m", "exp") var depth := 500.0:
	set(v):
		depth = v
		emit_changed()

## Random seed of the wave phases.
@export var seed := 1337:
	set(v):
		seed = v
		emit_changed()

## Tile size (m) of each of the four cascades, from the longest to the shortest waves.
@export var cascade_sizes := PackedFloat32Array(DEFAULT_CASCADES):
	set(v):
		cascade_sizes = v
		emit_changed()

@export_group("Whitecaps")
## Foam starts where a cascade compresses the surface below this Jacobian. Higher: more whitecaps.
@export_range(0.0, 1.2, 0.001) var foam_bias := 0.58:
	set(v):
		foam_bias = v
		emit_changed()
## How fast fresh foam saturates once the surface is compressed.
@export_range(0.0, 10.0, 0.01) var foam_gain := 3.0:
	set(v):
		foam_gain = v
		emit_changed()
## Decay rate of persistent foam (1/s). Lower: foam patches trail longer behind breaking crests.
@export_range(0.0, 2.0, 0.001) var foam_decay := 0.35:
	set(v):
		foam_decay = v
		emit_changed()
## Foam added per second where the surface breaks.
@export_range(0.0, 10.0, 0.01) var foam_add := 2.5:
	set(v):
		foam_add = v
		emit_changed()


func _init() -> void:
	if local_waves == null:
		local_waves = TidewaterWaveSystem.create(1.0, 7.0, 25.0, 120.0, 0.85, 0.05)
	if swell == null:
		var s := TidewaterWaveSystem.create(0.48, 6.0, 5.0, 1200.0, 1.0, 0.9, 0.1)
		swell = s


func _swap_child(old: TidewaterWaveSystem, new: TidewaterWaveSystem) -> void:
	if old and old.changed.is_connected(emit_changed):
		old.changed.disconnect(emit_changed)
	if new and not new.changed.is_connected(emit_changed):
		new.changed.connect(emit_changed)


## Direction of the local wind as a unit vector on the XZ plane.
func get_wind_vector() -> Vector2:
	var a := deg_to_rad(local_waves.wind_direction if local_waves else 0.0)
	return Vector2(cos(a), sin(a))


## Applies one of the four Tidewater sea states. [param wind_direction] (degrees) is kept for
## both systems' relative layout; [param whitecaps] (0..1) overrides the preset's whitecap amount
## when given.
func apply_sea_state(state: SeaState, wind_direction := 25.0, whitecaps := -1.0) -> void:
	# wind (m/s), fetch (km), chop, swell scale, whitecaps
	var presets := {
		SeaState.CALM: [3.5, 40.0, 0.75, 0.28, 0.2],
		SeaState.BREEZY: [7.0, 120.0, 0.9, 0.48, 0.5],
		SeaState.CHOPPY: [12.0, 300.0, 1.05, 0.68, 0.75],
		SeaState.STORM: [20.0, 900.0, 1.2, 1.0, 1.0],
	}
	var p: Array = presets[state]
	local_waves.wind_speed = p[0]
	local_waves.wind_direction = wind_direction
	local_waves.fetch = p[1]
	choppiness = p[2]
	swell.scale = p[3]
	swell.wind_direction = wind_direction - 20.0
	set_whitecaps(p[4] if whitecaps < 0.0 else whitecaps)


## Sets the whitecap amount (0..1) the way Tidewater's settings panel does: foam starts at less
## compression (more of it in fresh wind) and lasts longer.
func set_whitecaps(amount: float) -> void:
	var wind := local_waves.wind_speed if local_waves else 7.0
	foam_bias = 0.5 + 0.16 * amount + 0.01 * clampf(wind - 7.0, -5.0, 12.0)
	foam_decay = 0.6 - 0.35 * amount


## Returns the low / high wavenumber cut of cascade [param c] so the cascades do not overlap.
func get_cascade_cuts(c: int) -> Vector2:
	var count := cascade_sizes.size()
	var low := 0.0001 if c == 0 else (TAU / cascade_sizes[c]) * 6.0
	var high := 9999.0 if c == count - 1 else (TAU / cascade_sizes[c + 1]) * 6.0
	return Vector2(low, high)


## Significant wave height estimate (m) of the local wind sea (Pierson-Moskowitz fit), useful for
## gameplay (e.g. sea state UI).
func get_significant_wave_height() -> float:
	var u := local_waves.wind_speed if local_waves else 7.0
	return 0.0248 * u * u * sqrt(local_waves.scale if local_waves else 1.0)
