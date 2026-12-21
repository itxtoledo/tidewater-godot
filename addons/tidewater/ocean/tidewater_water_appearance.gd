@tool
@icon("res://addons/tidewater/icons/water_appearance.svg")
class_name TidewaterWaterAppearance
extends Resource
## Optical properties and look of the sea surface and the water body.
##
## The water body is a participating medium: light is absorbed ([member absorption]) and scattered
## ([member scattering]) per metre, separately for red, green and blue. The defaults are clear
## tropical water: red is absorbed within a few metres, blue travels furthest, and the little
## scattering gives the turquoise glow over sand.
## [br][br]
## [b]Clarity[/b] ([method set_clarity]) scales both around the tropical defaults, like the original
## Tidewater settings panel.

## Absorption coefficient per metre (r, g, b).
@export var absorption := Vector3(0.42, 0.075, 0.035):
	set(v):
		absorption = v
		emit_changed()

## Scattering coefficient per metre (r, g, b).
@export var scattering := Vector3(0.012, 0.018, 0.024):
	set(v):
		scattering = v
		emit_changed()

## Fraction of the scattered light sent back toward the viewer (backscatter ratio).
@export_range(0.0, 0.2, 0.001) var backscatter := 0.035:
	set(v):
		backscatter = v
		emit_changed()

## Strength of the light shining through thin wave crests (subsurface scattering look).
@export_range(0.0, 4.0, 0.01) var subsurface := 1.0:
	set(v):
		subsurface = v
		emit_changed()

## Base surface roughness (GGX alpha). The unresolved wave slopes are added on top (Cox-Munk).
@export_range(0.0, 0.3, 0.001) var roughness := 0.035:
	set(v):
		roughness = v
		emit_changed()

## Multiplier of the reflected sky and scene.
@export_range(0.0, 2.0, 0.01) var reflection_strength := 1.0:
	set(v):
		reflection_strength = v
		emit_changed()

## Screen-space reflections of objects (boats, piers, islands) on the water.
@export var screen_space_reflections := true:
	set(v):
		screen_space_reflections = v
		emit_changed()

@export_group("Foam")
## Multiplier of the foam brightness.
@export_range(0.0, 2.0, 0.01) var foam_intensity := 1.0:
	set(v):
		foam_intensity = v
		emit_changed()
## Multiplier of the foam coverage (whitecaps, wake, shore foam).
@export_range(0.0, 3.0, 0.01) var foam_coverage := 1.0:
	set(v):
		foam_coverage = v
		emit_changed()
## Repeats of the foam pattern per metre.
@export_range(0.01, 1.0, 0.001) var foam_scale := 0.09:
	set(v):
		foam_scale = v
		emit_changed()

@export_group("Sea Detail")
## Gusts ("cat's paws"): drifting patches of rougher, darker water.
@export_range(0.0, 2.0, 0.01) var gust_amount := 1.0:
	set(v):
		gust_amount = v
		emit_changed()
## Slicks: long calm, mirror-like bands along the wind (in light to moderate wind).
@export_range(0.0, 2.0, 0.01) var slick_amount := 1.0:
	set(v):
		slick_amount = v
		emit_changed()
## Windrows: thin foam lines along the wind in fresh wind (Langmuir circulation).
@export_range(0.0, 2.0, 0.01) var windrow_amount := 0.3:
	set(v):
		windrow_amount = v
		emit_changed()

@export_group("Shallow Water")
## Width (m) of the foam band where the waves meet the shore (needs a [TidewaterSeabed]).
@export_range(0.0, 10.0, 0.01, "suffix:m") var shore_foam_width := 2.5:
	set(v):
		shore_foam_width = v
		emit_changed()


## Scales absorption and scattering around the tropical defaults, like Tidewater's "Clarity"
## slider: 1 is the default, lower is murkier, higher is clearer.
func set_clarity(clarity: float) -> void:
	var k := 1.0 / maxf(0.2, clarity)
	absorption = Vector3(0.42, 0.075, 0.035) * (0.6 + 0.4 * k)
	scattering = Vector3(0.012, 0.018, 0.024) * (k * k)
