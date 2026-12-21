@tool
@icon("res://addons/tidewater/icons/wave_system.svg")
class_name TidewaterWaveSystem
extends Resource
## One wave system of a [TidewaterWaveSpectrum]: a JONSWAP / TMA spectrum with directional spreading.
##
## The ocean sums two of these: the [i]local wind sea[/i] (short, steep waves built by the wind
## blowing now) and a [i]swell[/i] (long, regular waves that travelled in from a distant storm).
## The spectrum follows Horvath 2015, "Empirical directional wave spectra for computer graphics".
## [br][br]
## Changing any property emits [signal Resource.changed]; the ocean then rebuilds the initial
## spectrum on the GPU (a few compute dispatches, cheap enough to drag sliders in real time).

## Multiplier of the whole system's energy (wave height grows with its square root).
@export_range(0.0, 3.0, 0.01) var scale := 1.0:
	set(v):
		scale = v
		emit_changed()

## Wind speed 10 m above the sea. Sets the peak frequency and the energy of the spectrum.
@export_range(0.1, 40.0, 0.1, "suffix:m/s") var wind_speed := 7.0:
	set(v):
		wind_speed = v
		emit_changed()

## Direction the waves travel toward, in degrees (0 = +X, 90 = +Z).
@export_range(-180.0, 180.0, 0.1, "degrees") var wind_direction := 25.0:
	set(v):
		wind_direction = v
		emit_changed()

## Distance over which the wind has blown over open water. Longer fetch: longer, higher waves.
@export_range(1.0, 5000.0, 1.0, "suffix:km", "exp") var fetch := 120.0:
	set(v):
		fetch = v
		emit_changed()

## Blend between a plain [code]cos²[/code] spreading (0) and the frequency-dependent
## Donelan-Banner spreading (1).
@export_range(0.0, 1.0, 0.01) var spread_blend := 0.85:
	set(v):
		spread_blend = v
		emit_changed()

## Narrows the directional spreading of the long waves: 0 for a wind sea, ~1 for a swell whose
## crests run in long parallel lines.
@export_range(0.0, 1.0, 0.01) var swell := 0.05:
	set(v):
		swell = v
		emit_changed()

## JONSWAP peak enhancement factor (gamma). 3.3 is the classic value; 1 gives a Pierson-Moskowitz
## fully developed sea.
@export_range(1.0, 7.0, 0.01) var peak_enhancement := 3.3:
	set(v):
		peak_enhancement = v
		emit_changed()

## Damps the shortest waves of this system ([code]exp(-(fade · k)²)[/code]). Raise it for a swell
## so it only contributes long waves.
@export_range(0.0, 1.0, 0.001) var short_waves_fade := 0.01:
	set(v):
		short_waves_fade = v
		emit_changed()


## Creates a wave system with the given parameters.
static func create(p_scale: float, p_wind_speed: float, p_wind_direction: float, p_fetch: float, p_spread_blend: float, p_swell: float, p_short_waves_fade := 0.01) -> TidewaterWaveSystem:
	var s := TidewaterWaveSystem.new()
	s.scale = p_scale
	s.wind_speed = p_wind_speed
	s.wind_direction = p_wind_direction
	s.fetch = p_fetch
	s.spread_blend = p_spread_blend
	s.swell = p_swell
	s.short_waves_fade = p_short_waves_fade
	return s


## Packs the system for the spectrum kernel: [code][scale, angle, spread, swell][/code] and
## [code][alpha, peak omega, gamma, short waves fade][/code].
func pack(gravity: float) -> Array[Vector4]:
	var fetch_m := maxf(1.0, fetch) * 1000.0
	var u := maxf(0.1, wind_speed)
	var alpha := 0.076 * pow(gravity * fetch_m / (u * u), -0.22)
	var peak_omega := 22.0 * pow(u * fetch_m / (gravity * gravity), -0.33)
	return [
		Vector4(scale, deg_to_rad(wind_direction), spread_blend, swell),
		Vector4(alpha, peak_omega, peak_enhancement, short_waves_fade),
	]
