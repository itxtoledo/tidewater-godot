@tool
extends MeshInstance3D
## Procedural island used by the example: a heightfield mesh with collision, and the matching
## [TidewaterSeabed] given to the ocean (shallow water attenuation and shore foam).

## Side of the square terrain (m).
@export_range(100.0, 4000.0, 10.0, "suffix:m") var size := 1400.0:
	set(v):
		size = v
		_queue_build()
## Quads per side.
@export_range(16, 512) var resolution := 256:
	set(v):
		resolution = v
		_queue_build()
## Height of the highest peak (m).
@export_range(1.0, 200.0, 0.5, "suffix:m") var peak_height := 42.0:
	set(v):
		peak_height = v
		_queue_build()
## Radius of the island at sea level (m).
@export_range(10.0, 1000.0, 1.0, "suffix:m") var island_radius := 230.0:
	set(v):
		island_radius = v
		_queue_build()
## Depth of the open sea floor (m).
@export_range(1.0, 200.0, 0.5, "suffix:m") var sea_floor_depth := 38.0:
	set(v):
		sea_floor_depth = v
		_queue_build()
@export var noise_seed := 7:
	set(v):
		noise_seed = v
		_queue_build()
## The ocean that receives the seabed.
@export var ocean: TidewaterOcean:
	set(v):
		ocean = v
		_queue_build()

var _noise := FastNoiseLite.new()
var _build_queued := false
var _body: StaticBody3D


func _ready() -> void:
	_build()


func _queue_build() -> void:
	if not is_inside_tree() or _build_queued:
		return
	_build_queued = true
	_build.call_deferred()


## Terrain height (m, sea level 0) at world xz.
func height_at(x: float, z: float) -> float:
	# a volcanic island with a secondary ridge, a sandy shelf and a drop off to the sea floor
	var r := Vector2(x, z).length() + _noise.get_noise_2d(x * 0.6, z * 0.6) * 60.0
	var detail := _noise.get_noise_2d(x * 2.5, z * 2.5) * 0.5 + 0.5
	var island := 1.0 - smoothstep(0.0, island_radius * 1.3, r)
	var ridge := 1.0 - smoothstep(0.0, island_radius * 0.6, Vector2(x - island_radius * 0.35, z + island_radius * 0.25).length())
	var land := pow(island, 1.6) * peak_height * (0.75 + 0.35 * detail) + ridge * peak_height * 0.35
	var sea_floor := lerpf(-2.5, -sea_floor_depth, smoothstep(island_radius * 1.15, island_radius * 1.9, r)) + detail * 1.5
	return lerpf(land, sea_floor, smoothstep(island_radius * 0.85, island_radius * 1.15, r))


func _build() -> void:
	_build_queued = false
	_noise.seed = noise_seed
	_noise.frequency = 0.004
	_noise.fractal_octaves = 4
	var n := resolution + 1
	var step := size / resolution
	var half := size * 0.5
	var heights := PackedFloat32Array()
	heights.resize(n * n)
	for j in n:
		for i in n:
			heights[j * n + i] = height_at(-half + i * step, -half + j * step)

	var verts := PackedVector3Array()
	var normals := PackedVector3Array()
	var uvs := PackedVector2Array()
	verts.resize(n * n)
	normals.resize(n * n)
	uvs.resize(n * n)
	for j in n:
		for i in n:
			var k := j * n + i
			var h := heights[k]
			verts[k] = Vector3(-half + i * step, h, -half + j * step)
			var hl := heights[j * n + maxi(i - 1, 0)]
			var hr := heights[j * n + mini(i + 1, n - 1)]
			var hd := heights[maxi(j - 1, 0) * n + i]
			var hu := heights[mini(j + 1, n - 1) * n + i]
			normals[k] = Vector3(hl - hr, 2.0 * step, hd - hu).normalized()
			uvs[k] = Vector2(float(i) / resolution, float(j) / resolution)
	var indices := PackedInt32Array()
	indices.resize(resolution * resolution * 6)
	var t := 0
	for j in resolution:
		for i in resolution:
			var a := j * n + i
			var b := a + 1
			var c := a + n
			var d := c + 1
			# clockwise front faces (Godot)
			indices[t] = a; indices[t + 1] = b; indices[t + 2] = c
			indices[t + 3] = b; indices[t + 4] = d; indices[t + 5] = c
			t += 6
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_NORMAL] = normals
	arrays[Mesh.ARRAY_TEX_UV] = uvs
	arrays[Mesh.ARRAY_INDEX] = indices
	var m := ArrayMesh.new()
	m.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	mesh = m

	# collision (heightmap, one sample per vertex)
	if _body == null:
		_body = StaticBody3D.new()
		_body.name = "Collision"
		add_child(_body, false, Node.INTERNAL_MODE_BACK)
		var cs := CollisionShape3D.new()
		cs.shape = HeightMapShape3D.new()
		_body.add_child(cs)
	var shape := (_body.get_child(0) as CollisionShape3D).shape as HeightMapShape3D
	shape.map_width = n
	shape.map_depth = n
	shape.map_data = heights
	_body.scale = Vector3(step, 1.0, step)

	# the seabed for the ocean (lower resolution is enough)
	if ocean:
		ocean.seabed = TidewaterSeabed.create_from_function(height_at, Vector2(-half, -half), Vector2(size, size), 256)
