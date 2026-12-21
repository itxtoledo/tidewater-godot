@tool
@icon("res://addons/tidewater/icons/seabed.svg")
class_name TidewaterSeabed
extends Resource
## A heightmap of the sea floor around your islands and coasts, for shallow-water effects.
##
## With a seabed, [TidewaterOcean] knows the water depth everywhere inside [member world_size]:
## the long waves feel the bottom and flatten in the shallows (each cascade fades at its own depth,
## as in Tidewater), a foam band runs along the shoreline and the water sheet is hidden under dry
## land. Outside the rectangle the sea is deep.
## [br][br]
## The heights are world-space Y values in metres in the red channel of [member height_texture]
## (use a float format such as [constant Image.FORMAT_RF] or [constant Image.FORMAT_RH]). Build one
## with [method create_from_function], [method create_from_image], or bake it from the colliders of
## a scene with [method bake_from_colliders].

## Heightmap: world height (m) in the red channel.
@export var height_texture: Texture2D:
	set(v):
		height_texture = v
		_image = null
		emit_changed()

## World X / Z of the heightmap's first texel corner.
@export var world_origin := Vector2(-512.0, -512.0):
	set(v):
		world_origin = v
		emit_changed()

## World size (m) covered by the heightmap along X and Z.
@export var world_size := Vector2(1024.0, 1024.0):
	set(v):
		world_size = v
		emit_changed()


var _image: Image


## Rectangle for the shader: x0, z0, 1 / size x, 1 / size z.
func get_rect_uniform() -> Vector4:
	return Vector4(world_origin.x, world_origin.y, 1.0 / maxf(world_size.x, 1e-3), 1.0 / maxf(world_size.y, 1e-3))


## Builds a seabed from [param height_func] ([code]func(x: float, z: float) -> float[/code], world
## height in metres) sampled on a [param resolution]² grid over the given rectangle.
static func create_from_function(height_func: Callable, origin: Vector2, size: Vector2, resolution := 256) -> TidewaterSeabed:
	var img := Image.create_empty(resolution, resolution, false, Image.FORMAT_RF)
	for j in resolution:
		for i in resolution:
			var x := origin.x + (i + 0.5) / resolution * size.x
			var z := origin.y + (j + 0.5) / resolution * size.y
			img.set_pixel(i, j, Color(height_func.call(x, z), 0.0, 0.0))
	return create_from_image(img, origin, size)


## Wraps a float [param image] (heights in metres, red channel).
static func create_from_image(image: Image, origin: Vector2, size: Vector2) -> TidewaterSeabed:
	var s := TidewaterSeabed.new()
	s.height_texture = ImageTexture.create_from_image(image)
	s.world_origin = origin
	s.world_size = size
	return s


## Bakes a seabed by casting rays straight down against the physics colliders of [param world]
## (static bodies of your terrain, rocks, piers...). Rays start at [param ceiling] and points
## without a hit get [param floor_height]. Run it from a tool script or the editor dock.
static func bake_from_colliders(world: World3D, origin: Vector2, size: Vector2, resolution := 256, ceiling := 200.0, floor_height := -200.0, collision_mask := 0xFFFFFFFF) -> TidewaterSeabed:
	var space := world.direct_space_state
	var img := Image.create_empty(resolution, resolution, false, Image.FORMAT_RF)
	var query := PhysicsRayQueryParameters3D.new()
	query.collision_mask = collision_mask
	query.collide_with_areas = false
	for j in resolution:
		for i in resolution:
			var x := origin.x + (i + 0.5) / resolution * size.x
			var z := origin.y + (j + 0.5) / resolution * size.y
			query.from = Vector3(x, ceiling, z)
			query.to = Vector3(x, floor_height, z)
			var hit := space.intersect_ray(query)
			img.set_pixel(i, j, Color(hit.position.y if hit else floor_height, 0.0, 0.0))
	return create_from_image(img, origin, size)


## Height of the sea floor at world [param xz] (CPU, nearest texel), or [param fallback] outside.
func get_height_at(xz: Vector2, fallback := -500.0) -> float:
	if height_texture == null:
		return fallback
	var uv := (xz - world_origin) / world_size
	if uv.x < 0.0 or uv.y < 0.0 or uv.x >= 1.0 or uv.y >= 1.0:
		return fallback
	if _image == null:
		_image = height_texture.get_image()
		if _image == null:
			return fallback
		if _image.is_compressed():
			_image.decompress()
	var img := _image
	return img.get_pixel(int(uv.x * img.get_width()), int(uv.y * img.get_height())).r
